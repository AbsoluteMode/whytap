import AppKit
import Combine
import SwiftUI

struct EdgeFanStatus: Equatable {
    let permitsHover: Bool
    let recording: Bool
    let dimmed: Bool
    var voice: VoiceOrbMode? = nil
    var closesAnswer = false
    var hasRequest = false
    var drawerOpen = false
    var command: HoverTool?
    var dropMode: TranscriptionMode = .fast
    var editHint: EdgeEditHint?
    var showsFullRing: Bool { drawerOpen || closesAnswer || command != nil || voice != nil }

    var closesTranslation: Bool { command == .translate || command == .subtitles }

    func symbol(highlighted: Bool) -> String? {
        if highlighted && closesTranslation && voice == nil { return "xmark" }
        guard voice == nil else { return nil }
        if (drawerOpen || closesAnswer) && highlighted { return "xmark" }
        if closesAnswer { return "text.bubble" }
        return command?.edgeSymbol(mode: dropMode)
    }
}

@MainActor
final class EdgeFanModel: ObservableObject {
    @Published var layout = EdgeFanLayout(anchor: EdgeAnchor(side: .right, fraction: 0.47), slots: [])
    @Published var status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false)
    @Published var expanded = false
    @Published var hovered: EdgeFanTarget?
    @Published var pressed: EdgeFanTarget?
    var scrollDirection: CGFloat = 0
    var exchanged: HoverTool?
    @Published var lift: EdgeToolDrag?
    var activate: (EdgeFanTarget) -> Void = { _ in }
    var customize: (EdgeToolAction) -> Void = { _ in }
    var scroll: (Int) -> Void = { _ in }
    var swap: (HoverTool, HoverTool) -> Void = { _, _ in }
    var dismiss: () -> Void = {}

    var visibleButtons: [EdgeFanTarget] {
        guard let lift, !layout.tools.contains(lift.source) else { return layout.buttons }
        return layout.buttons + [.tool(lift.source)]
    }

    func displayLayout(for target: EdgeFanTarget) -> EdgeFanLayout {
        if let lift, target == .tool(lift.source) { return lift.pickup }
        return layout
    }

    var editLegend: (hint: EdgeEditHint, frame: CGRect)? {
        guard !expanded, !status.showsFullRing, !status.hasRequest, !status.recording,
              let hint = status.editHint else { return nil }
        return (hint, layout.editFrame(for: hint.size))
    }
}

/// Kept independent of the much larger island window so the orb can live
/// flush against the selected display without drawing on the next display.
@MainActor
final class EdgeFanPanel: NSPanel {
    private let model = EdgeFanModel()
    private var slots: AnyCancellable?
    private let store: HoverLayoutStore
    private var wheel = EdgeFanScroll()
    private var pendingLift: Task<Void, Never>?
    private var liftDeadline: TimeInterval = 0
    private var trackingMenu = false
    private var anchor: EdgeAnchor?
    var showMenu: (NSMenu, NSEvent, NSView) -> Void = { NSMenu.popUpContextMenu($0, with: $1, for: $2) }
    private var workArea = CGRect.zero
    private var start: CGPoint?
    private var rightPressed = false
    private var dragging = false
    private var suppressUntilExit = false
    private var pendingOpen: Task<Void, Never>?
    var onAction: (EdgeFanTarget) -> Void = { _ in }
    var onLayoutChange: () -> Void = {}
    var currentAnchor: EdgeAnchor { model.layout.anchor }
    var isExpanded: Bool { model.expanded }
    var currentLayout: EdgeFanLayout { model.layout }
    var menuBounds: CGRect { convertToScreen(model.layout.menuBounds) }
    var editHintBounds: CGRect? { model.editLegend.map { convertToScreen($0.frame) } }
    var dragAnchor: EdgeAnchor? { dragging ? currentAnchor : nil }

    init(flow: IslandAgentFlowStore, store: HoverLayoutStore? = nil) {
        self.store = store ?? .shared
        let rect = CGRect(origin: .zero, size: model.layout.size)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        isFloatingPanel = true
        level = .screenSaver
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = true
        appearance = NSAppearance(named: .darkAqua)
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .stationary,
                              .ignoresCycle, .fullScreenAuxiliary]
        let view = NSHostingView(rootView: EdgeFanView(model: model, flow: flow))
        view.sizingOptions = []
        view.frame = rect
        contentView = view
        model.activate = { [weak self] in self?.activate($0) }
        model.dismiss = { [weak self] in self?.collapse() }
        model.customize = { [weak self] in self?.customize($0) }
        model.scroll = { [weak self] in self?.scroll(by: $0) }
        model.swap = { [weak self] in self?.swap($0, $1) }
        slots = self.store.objectWillChange
            .merge(with: HotkeyPreferences.shared.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.anchor != nil else { return }
                self.updateLayout(for: self.currentAnchor, status: self.model.status)
            }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    private func updateLayout(for anchor: EdgeAnchor, status: EdgeFanStatus, offset: Int? = nil,
                              exchanged: HoverTool? = nil) {
        let keys = HotkeyPreferences.shared
        let layout = EdgeFanLayout(anchor: anchor, slots: store.slots, recording: status.recording,
                                   in: workArea, selected: store.edgeSelection, mode: status.dropMode,
                                   bindings: keys.configuration.edgeBindings(unavailable: keys.unavailableToolShortcuts),
                                   offset: offset ?? (model.expanded ? model.layout.window.offset : 0))
        guard model.layout != layout || frame != anchor.fanFrame(in: workArea, size: layout.size) else { return }
        if model.expanded, model.layout.window.selection != layout.window.selection {
            cancelToolPress()
            model.hovered = nil
        }
        model.exchanged = exchanged
        model.layout = layout
        let nextFrame = anchor.fanFrame(in: workArea, size: layout.size)
        if frame != nextFrame { setFrame(nextFrame, display: dragging) }
        if model.expanded { onLayoutChange() }
    }

    func present(anchor: EdgeAnchor, visible: CGRect, status: EdgeFanStatus) {
        if self.anchor != anchor || workArea != visible || model.status.recording != status.recording {
            collapse()
            self.anchor = anchor
            workArea = visible
            updateLayout(for: anchor, status: status)
            suppressUntilExit = false
        } else if model.status.dropMode != status.dropMode {
            updateLayout(for: anchor, status: status)
        }
        if status.voice != model.status.voice || status.closesAnswer != model.status.closesAnswer
            || status.drawerOpen != model.status.drawerOpen || status.hasRequest != model.status.hasRequest
            || (!status.permitsHover && model.expanded) {
            collapse()
        }
        if model.status != status { model.status = status }
        if !isVisible { orderFrontRegardless() }
        _ = route(NSEvent.mouseLocation)
    }

    func hideFan() {
        collapse()
        if isVisible { orderOut(nil) }
    }

    private func collapse() {
        pendingOpen?.cancel()
        pendingOpen = nil
        if dragging, let anchor { move(to: anchor) }
        cancelToolPress()
        wheel = EdgeFanScroll()
        rightPressed = false
        dragging = false
        model.hovered = nil
        let changed = model.expanded
        model.expanded = false
        suppressUntilExit = true
        ignoresMouseEvents = true
        if changed { onLayoutChange() }
    }

    private func activate(_ target: EdgeFanTarget) {
        guard isVisible, model.status.voice == nil, !model.status.hasRequest || target == .closeAnswer else { return }
        guard target == .closeAnswer ? model.status.closesAnswer : model.layout.targets.contains(target) else { return }
        if target == .add && !model.expanded { return }
        if case .tool(let tool) = target, (!model.expanded || tool.isComingSoon) { return }
        collapse()
        onAction(target)
    }

    private func hit(_ cursor: NSPoint) -> EdgeFanTarget? {
        let hovered = model.expanded && model.hovered != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? model.hovered : nil
        return model.layout.target(at: convertPoint(fromScreen: cursor), open: model.expanded,
                            closesAnswer: model.status.closesAnswer, drawerOpen: model.status.drawerOpen,
                            fullRing: model.status.showsFullRing,
                            magnified: hovered)
    }

    private func move(to next: EdgeAnchor) {
        updateLayout(for: next, status: model.status)
        onLayoutChange()
    }

    /// The island's two existing mouse monitors drive this too. Hold the
    /// fan across gaps, but let the underlying app receive every gap click.
    func route(_ cursor: NSPoint) -> Bool {
        guard isVisible, model.status.voice == nil,
              !model.status.hasRequest || model.status.closesAnswer else {
            if !ignoresMouseEvents { ignoresMouseEvents = true }
            return false
        }
        if start != nil || rightPressed || trackingMenu { return true }
        if model.expanded && !EdgeFanLayout.retainsFan(at: cursor, frame: menuBounds,
            notification: IslandNotificationPanel.shared.adjacentFrame) { collapse() }
        let target = hit(cursor)
        if target == nil { suppressUntilExit = false }
        if target != model.hovered { model.hovered = target }
        let ignore = target == nil
        if ignoresMouseEvents != ignore { ignoresMouseEvents = ignore }
        if (target == .orb || target == .closeAnswer) && !model.expanded && model.status.permitsHover && !suppressUntilExit
            && NSEvent.pressedMouseButtons == 0 {
            if pendingOpen == nil {
                pendingOpen = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
                    guard let self else { return }
                    self.pendingOpen = nil
                    guard self.isVisible, self.start == nil, self.model.status.permitsHover,
                          self.hit(NSEvent.mouseLocation) == target, NSEvent.pressedMouseButtons == 0 else { return }
                    self.openFan(at: NSEvent.mouseLocation)
                }
            }
        } else {
            pendingOpen?.cancel()
            pendingOpen = nil
        }
        return model.expanded || target != nil
    }

    func openFan(at point: NSPoint) {
        guard isVisible, !model.expanded, model.status.permitsHover else { return }
        if model.layout.window.offset != 0 {
            updateLayout(for: currentAnchor, status: model.status, offset: 0)
        }
        model.scrollDirection = 0
        model.expanded = true
        onLayoutChange()
        orderFrontRegardless()
        _ = route(point)
    }

    private func scroll(by steps: Int) {
        guard model.expanded, start == nil || model.lift != nil, !trackingMenu, steps != 0 else { return }
        let window = model.layout.window
        let offset = max(0, min(window.maxOffset, window.offset + steps))
        guard offset != window.offset else { return }
        model.scrollDirection = steps > 0 ? 1 : -1
        model.hovered = nil
        updateLayout(for: currentAnchor, status: model.status, offset: offset)
        if var lift = model.lift {
            lift.move(to: lift.cursor, in: model.layout)
            model.lift = lift
        }
    }

    private func customize(_ action: EdgeToolAction) {
        guard isVisible, model.expanded, !model.status.hasRequest, model.status.voice == nil else { return }
        switch action {
        case .hotkey(let tool):
            guard !tool.isComingSoon, model.layout.tools.contains(tool) else { return }
            collapse()
            onAction(.hotkey(tool))
        case .remove(let tool):
            guard model.layout.tools.contains(tool), store.removeEdgeTool(tool) else { return }
            updateLayout(for: currentAnchor, status: model.status)
        }
    }

    private func openMenu(for event: NSEvent, at cursor: CGPoint) -> Bool {
        guard model.expanded, start == nil, case .tool(let tool) = hit(cursor), let contentView else { return false }
        var chosen: EdgeToolAction?
        let menu = EdgeToolAction.menu(for: tool, removable: store.edgeTools.contains(tool)) { chosen = $0 }
        trackingMenu = true
        model.pressed = .tool(tool)
        showMenu(menu, event, contentView)
        model.pressed = nil
        trackingMenu = false
        // AppKit still owns the keyboard inside the NSMenu action.
        if let chosen { customize(chosen) }
        _ = route(NSEvent.mouseLocation)
        return true
    }

    private func prepareLift(of target: EdgeFanTarget, timestamp: TimeInterval) {
        guard case .tool(let tool) = target,
              model.layout.window.canMove(tool),
              model.layout.tools.contains(where: { $0 != tool && model.layout.window.canMove($0) }) else { return }
        pendingLift?.cancel()
        liftDeadline = timestamp + 0.26
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(260))
        pendingLift = Task { @MainActor [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.beginLiftIfDue(at: .infinity)
        }
    }

    /// Holding still lifts the card, but a deliberate drag need not wait for
    /// the timer. Use event timestamps even when the main thread is busy.
    private func beginLiftIfDue(at timestamp: TimeInterval, cursor: CGPoint? = nil) {
        guard pendingLift != nil, model.expanded, let start,
              case .tool(let tool) = model.pressed else { return }
        if timestamp < liftDeadline {
            guard let cursor, hypot(cursor.x - start.x, cursor.y - start.y) >= 5 else { return }
        }
        pendingLift?.cancel()
        pendingLift = nil
        let point = convertPoint(fromScreen: start)
        model.lift = EdgeToolDrag(source: tool, start: point, cursor: point, pickup: model.layout)
        model.pressed = nil
    }

    private func cancelToolPress() {
        pendingLift?.cancel()
        pendingLift = nil
        start = nil
        model.pressed = nil
        model.lift = nil
    }

    private func swap(_ a: HoverTool, _ b: HoverTool) {
        let window = model.layout.window
        guard model.expanded, window.canMove(a), window.canMove(b),
              window.selection == store.edgeTools, store.swapEdgeTools(a, b) else { return }
        updateLayout(for: currentAnchor, status: model.status, exchanged: b)
    }

    override func sendEvent(_ event: NSEvent) {
        let cursor = convertPoint(toScreen: event.locationInWindow)
        switch event.type {
        case .scrollWheel:
            if start != nil && (model.lift == nil || !event.momentumPhase.isEmpty) { return }
            guard model.expanded, model.layout.window.maxOffset > 0, !trackingMenu else {
                super.sendEvent(event)
                return
            }
            let count = wheel.steps(x: event.scrollingDeltaX, y: event.scrollingDeltaY,
                                    precise: event.hasPreciseScrollingDeltas, mirrored: model.layout.mirrored,
                                    began: event.phase.contains(.began), timestamp: event.timestamp)
            scroll(by: count)
            if count != 0 { _ = route(cursor) }
        case .rightMouseDown:
            if openMenu(for: event, at: cursor) { return }
            rightPressed = start == nil && hit(cursor) == .closeAnswer && !model.status.hasRequest
            if rightPressed { model.pressed = .closeAnswer }
        case .rightMouseUp:
            guard rightPressed else { return }
            rightPressed = false
            model.pressed = nil
            if hit(cursor) == .closeAnswer { activate(.orb) }
            _ = route(cursor)
        case .leftMouseDown:
            if event.modifierFlags.contains(.control), openMenu(for: event, at: cursor) { return }
            guard !rightPressed, let target = hit(cursor) else { return }
            start = cursor
            model.pressed = target
            prepareLift(of: target, timestamp: event.timestamp)
        case .leftMouseDragged:
            guard let start, anchor != nil else { return }
            beginLiftIfDue(at: event.timestamp, cursor: cursor)
            if var lift = model.lift {
                lift.move(to: event.locationInWindow, in: model.layout)
                model.lift = lift
                return
            }
            if pendingLift != nil { return }
            if model.pressed == .orb || model.pressed == .closeAnswer, dragging || hypot(cursor.x - start.x, cursor.y - start.y) >= 5 {
                dragging = true
                model.expanded = false
                move(to: EdgeAnchor.nearest(to: cursor, in: workArea))
            } else if model.pressed != .orb, model.pressed != .closeAnswer, hit(cursor) != model.pressed {
                model.pressed = nil
            }
        case .leftMouseUp:
            guard start != nil else { return }
            beginLiftIfDue(at: event.timestamp, cursor: cursor)
            let pressed = model.pressed
            let lift = model.lift
            cancelToolPress()
            if var drag = lift {
                drag.move(to: event.locationInWindow, in: model.layout)
                if let destination = drag.destination { swap(drag.source, destination) }
            } else if dragging {
                dragging = false
                let placement = EdgeAnchor.nearest(to: cursor, in: workArea)
                if placement != currentAnchor { move(to: placement) }
                EdgeFanPreferences.shared.set(placement.side, fraction: placement.fraction)
                suppressUntilExit = true
            } else if let pressed, pressed == hit(cursor) {
                activate(pressed)
            }
            _ = route(cursor)
        default: super.sendEvent(event)
        }
    }
}

struct EdgeFanView: View {
    @ObservedObject var model: EdgeFanModel
    let flow: IslandAgentFlowStore
    var meeting: AppState = .shared
    @State private var duration: TimeInterval = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private func reveal(_ target: EdgeFanTarget) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        // Fade the outgoing label before its neighbour reaches it. This
        // applies to the first wheel step too, before a direction is known.
        let removal = AnyTransition.opacity.animation(.easeIn(duration: model.layout.window.maxOffset > 0 ? 0.04 : 0.12))
        if model.scrollDirection != 0 {
            let distance = 10 * model.scrollDirection
            let dx: CGFloat = model.layout.anchor.side.horizontal ? (model.layout.mirrored ? -distance : distance) : 0
            let insertion = AnyTransition.offset(x: dx, y: dx == 0 ? distance : 0)
                .combined(with: .opacity).animation(.easeOut(duration: 0.09).delay(0.14))
            return .asymmetric(insertion: insertion, removal: removal)
        }
        let ring = model.layout.rect(.orb, open: true)
        let button = model.layout.rect(target, open: true)
        let dx = ring.midX - button.midX
        let dy = button.midY - ring.midY
        let amount = min(0.18, 18 / max(1, hypot(dx, dy)))
        return .asymmetric(insertion: .offset(x: dx * amount, y: dy * amount).combined(with: .opacity),
                           removal: removal)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.expanded {
                if let lift = model.lift, model.layout.tools.contains(lift.source) {
                    let slot = model.layout.rect(.tool(lift.source), open: true)
                    let shape = RoundedRectangle(cornerRadius: EdgeFanLayout.toolRadius, style: .continuous)
                    shape.fill(.white.opacity(0.055))
                        .overlay { shape.strokeBorder(.white.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
                        .frame(width: slot.width, height: slot.height)
                        .position(x: slot.midX, y: model.layout.size.height - slot.midY)
                        .transition(reduceMotion ? .identity : .opacity)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
                ForEach(model.visibleButtons, id: \.self) { target in
                    control(target)
                        .id(model.displayLayout(for: target).motionGroup[target])
                        .transition(reveal(target))
                }
            }
            if let mode = model.status.voice, mode != .agentTextInputActive, mode != .googleTextInputActive {
                EdgeVoiceActivity(flow: flow, mode: mode, layout: model.layout)
                    .transition(reduceMotion ? .identity : .opacity)
            }
            if let legend = model.editLegend {
                let side = model.layout.anchor.side
                EdgeEditLegend(hint: legend.hint, frame: legend.frame,
                               lightFrame: model.layout.rect(.orb, open: false))
                    .position(x: legend.frame.midX, y: model.layout.size.height - legend.frame.midY)
                    .transition(EdgeEditLegend.transition(from: side, reduced: reduceMotion))
            }
            control(model.status.closesAnswer ? .closeAnswer : .orb)
        }
        .frame(width: model.layout.size.width, height: model.layout.size.height, alignment: .topLeading)
        .clipped()
        .onReceive(meeting.$meetingRecordingDuration.removeDuplicates()) { duration = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.19), value: model.layout.window.offset)
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: model.expanded)
        .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: model.status.voice != nil)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: model.status.showsFullRing)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: model.status.command)
        .background(IslandHoverMenuDismissObserver(enabled: model.expanded, consumesEscapeElsewhere: false,
                                                    ignores: { $0.window is IslandNotificationPanel },
                                                    onDismiss: model.dismiss))
    }

    private func control(_ target: EdgeFanTarget) -> some View {
        let closing = target == .closeAnswer
        let passive = model.status.voice != nil
        let center = target == .orb || closing
        let side = model.layout.anchor.side
        let iconFirst = side != .right
        let tool: HoverTool? = { if case .tool(let value) = target { return value }; return nil }()
        let stopping = tool == .meetingRecord && model.status.recording
        let title = stopping ? "Stop " + IslandMeetingRecordingSlot.formattedElapsed(duration)
                             : center && model.status.closesTranslation
                                ? "Close " + (model.status.command?.edgeTitle(mode: model.status.dropMode) ?? "")
                                : tool?.edgeTitle(mode: model.status.dropMode)
        let disabled = tool?.isComingSoon == true || (model.status.hasRequest && !closing && !passive)
        let active = model.status.command
        let shortcut = tool.flatMap { model.layout.labels[$0]?.shortcut }
        let lifted = tool != nil && model.lift?.source == tool
        let destination = tool != nil && model.lift?.destination == tool
        let highlighted = !disabled && (model.lift == nil ? model.hovered == target : lifted || destination)
        let down = !disabled && model.pressed == target
        let large = highlighted && !destination && !center && !reduceMotion
        let rect = passive ? model.layout.input.ring
            : model.displayLayout(for: target).rect(target, open: model.expanded || model.status.showsFullRing, magnified: large)
        let showLight = center && !model.expanded && !model.status.showsFullRing
        let size = center ? CGSize(width: EdgeInputLayout.diameter, height: EdgeInputLayout.diameter) : rect.size
        let radius = center ? size.height / 2 : EdgeFanLayout.toolRadius + (large ? 1 : 0)
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        let translation = lifted ? model.lift?.translation ?? .zero : .zero
        let returning = tool != nil && model.exchanged == tool
        return Button {
            model.activate(target)
        } label: {
            ZStack {
                if center {
                    EdgeRing(mode: model.status.voice ?? .idle, diameter: size.width, state: meeting)
                        .allowsHitTesting(false)
                    if let glyph = model.status.symbol(highlighted: highlighted) {
                        Image(systemName: glyph)
                            .font(.system(size: 14, weight: .semibold))
                            .contentTransition(.opacity)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: glyph)
                            .accessibilityHidden(true)
                    }
                } else if target == .add {
                    Image(systemName: "plus")
                        .font(.system(size: large ? 16 : 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(highlighted ? 1 : 0.78))
                } else if let tool {
                    HStack(spacing: EdgeShortcutLabel.gap + (large ? 1 : 0)) {
                        if !iconFirst, let shortcut { EdgeShortcutKeys(shortcut: shortcut) }
                        if !iconFirst { Text(title ?? "").monospacedDigit() }
                        Image(systemName: stopping ? "stop.fill" : tool.edgeSymbol(mode: model.status.dropMode))
                            .foregroundStyle(stopping ? Color.red : .white)
                            .frame(width: EdgeShortcutLabel.icon)
                        if iconFirst { Text(title ?? "").monospacedDigit() }
                        if iconFirst, let shortcut { EdgeShortcutKeys(shortcut: shortcut) }
                    }
                    .font(.system(size: EdgeShortcutLabel.fontSize + (large ? 1 : 0), weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.86)
                    .padding(.horizontal, EdgeShortcutLabel.inset - 1)
                }
            }
            .frame(width: size.width, height: size.height)
            .foregroundStyle(.white)
            .background {
                IslandHoverBackdropView(backdrop: IslandHoverBackdropPolicy.backdrop(
                    nativeGlassAvailable: IslandHoverGlass.usesNativeLiquidGlass,
                    reduceTransparency: reduceTransparency), cornerRadius: radius)
                if center {
                    shape.fill(.black.opacity(0.93))
                } else {
                    shape.fill(EdgeControlSurface.tint(opaque: reduceTransparency || lifted))
                }
                EdgeControlSurface(radius: radius, highlighted: highlighted, pressed: down)
            }
            .clipShape(shape)
            .opacity(destination ? 0 : 1)
            .animation(destination || reduceMotion ? nil : .easeOut(duration: 0.11).delay(returning ? 0.12 : 0),
                       value: destination)
            .overlay {
                if lifted {
                    shape.strokeBorder(.white.opacity(0.58), lineWidth: 1)
                }
                if destination {
                    EdgeControlSurface(radius: radius, highlighted: true, focused: true)
                        .transition(.identity)
                }
                if target == .add && model.layout.window.maxOffset > 0 {
                    scrollMark
                }
            }
            .modifier(EdgeLightReveal(horizontal: side.horizontal, recording: model.status.recording,
                                       highlighted: highlighted, pressed: down, opaque: reduceTransparency,
                                       progress: showLight ? 0 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .allowsHitTesting(!passive)
        .accessibilityHidden(passive)
        .accessibilityLabel(target == .add ? "Edit Edge shortcuts"
            : model.status.drawerOpen && center ? "Close " + (active?.edgeTitle(mode: model.status.dropMode) ?? "tools")
            : closing ? "Close answer" : title ?? (model.status.recording ? "Search tools, meeting recording" : "Search all tools"))
        .accessibilityHint(shortcut.map { "Hotkey " + HotkeySettingRow.spokenKeys($0.contents) } ?? "")
        .accessibilityActions {
            if closing { Button("Search all tools") { model.activate(.orb) } }
            if let tool {
                Button("Set Hotkey") { model.customize(.hotkey(tool)) }
                if model.layout.window.selection.contains(tool) {
                    Button("Remove from Edge") { model.customize(.remove(tool)) }
                }
                if model.layout.window.canMove(tool) {
                    let movable = model.layout.tools.filter(model.layout.window.canMove)
                    if let index = movable.firstIndex(of: tool) {
                        if index > 0 {
                            Button(model.layout.singleColumn ? "Move up" : "Move earlier") { model.swap(tool, movable[index - 1]) }
                        }
                        if index + 1 < movable.count {
                            Button(model.layout.singleColumn ? "Move down" : "Move later") { model.swap(tool, movable[index + 1]) }
                        }
                    }
                }
            }
            if target == .add {
                if model.layout.window.offset > 0 { Button("Previous commands") { model.scroll(-1) } }
                if model.layout.window.offset < model.layout.window.maxOffset { Button("Next commands") { model.scroll(1) } }
            }
        }
        .opacity(disabled ? 0.45 : (!passive && model.status.dimmed && !model.expanded && !highlighted ? 0.54 : 1))
        .scaleEffect(reduceMotion ? 1 : lifted ? 1.035 : center && down ? 0.96 : 1)
        .shadow(color: .black.opacity(showLight ? 0 : lifted ? 0.42 : highlighted ? 0.30 : 0.22),
                radius: lifted ? 10 : highlighted ? 7 : 5, y: lifted ? 4 : 2)
        .position(x: rect.midX + translation.width, y: model.layout.size.height - rect.midY + translation.height)
        .zIndex(lifted ? 2 : 0)
        // Give every moving card the same curve, even if the pointer
        // changes its hover state on the same wheel tick. The displaced
        // card returns to the vacancy without crossing other controls.
        .animation(reduceMotion || returning ? nil : .easeInOut(duration: 0.19), value: model.layout.tools)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: lifted)
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: highlighted)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: down)
    }

    /// The small track on + stays out of the hit path and shows the remaining travel.
    private var scrollMark: some View {
        let window = model.layout.window
        let horizontal = model.layout.anchor.side.horizontal
        let length: CGFloat = horizontal ? 22 : 18
        let thumb = max(5, length * CGFloat(window.tools.count) / CGFloat(window.allTools.count))
        let progress = CGFloat(window.offset) / CGFloat(max(1, window.maxOffset))
        let shift = (progress - 0.5) * (length - thumb)
        return Capsule().fill(.white.opacity(0.17))
            .frame(width: horizontal ? length : 2, height: horizontal ? 2 : length)
            .overlay {
                Capsule().fill(.white.opacity(0.78))
                    .frame(width: horizontal ? thumb : 2, height: horizontal ? 2 : thumb)
                    .offset(x: horizontal ? (model.layout.mirrored ? -shift : shift) : 0, y: horizontal ? 0 : shift)
            }
            .offset(x: horizontal ? 0 : 14, y: horizontal ? 11 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The white stroke starts as a solid line. Its inside opens up before
/// the live orb takes over. Keeping the same button lets a new gesture
/// interrupt the animation without moving the trigger or restarting audio.
private struct EdgeLightReveal: ViewModifier, Animatable {
    let horizontal: Bool
    let recording: Bool
    let highlighted: Bool
    let pressed: Bool
    let opaque: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let t = min(1, max(0, progress))
        // Reveal the live ring underneath only once the stroke has almost
        // reached its diameter. Fading both at once makes a dark double rim.
        content.opacity(min(1, max(0, (t - 0.88) / 0.06)))
            .overlay {
                if t < 1 {
                    light(at: t)
                        .compositingGroup()
                        .opacity(min(1, (1 - t) / 0.06))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.identity)
                }
            }
    }

    private func light(at t: CGFloat) -> some View {
        let depth = EdgeFanLayout.lightWidth + (40 - EdgeFanLayout.lightWidth) * t
        let length = EdgeFanLayout.lightLength + (40 - EdgeFanLayout.lightLength) * t
        let width = horizontal ? length : depth
        let height = horizontal ? depth : length
        let rim = 2 + 6 * t
        let colors: [Color] = recording
            ? [Color(red: 1, green: 0.39, blue: 0.32), .red, Color(red: 1, green: 0.25, blue: 0.36)]
            : [Color(red: 0.76, green: 0.88, blue: 1), .white, Color(red: 0.87, green: 0.84, blue: 1)]
        let glow = recording ? Color.red : Color(red: 0.52, green: 0.62, blue: 1)
        let intensity = opaque ? 0.0 : (1 - t) * (highlighted ? 1 : 0.76)
        return ZStack {
            Capsule(style: .circular)
                .fill(Color(white: 0.095).opacity(opaque ? 1 : 0.52 + 0.44 * t))
                .frame(width: width + rim, height: height + rim)
            Capsule(style: .circular)
                .strokeBorder(LinearGradient(colors: colors, startPoint: horizontal ? .leading : .top,
                                             endPoint: horizontal ? .trailing : .bottom),
                              lineWidth: 2 + 1.25 * t)
                .frame(width: width, height: height)
                .shadow(color: glow.opacity(intensity), radius: 3)
                .shadow(color: glow.opacity(intensity), radius: 5.5)
        }
        .opacity(pressed ? 0.72 : 1)
        .brightness(highlighted && !pressed && opaque ? 0.15 * (1 - t) : 0)
        .scaleEffect(highlighted && !pressed && !reduceMotion ? 1 + 0.09 * (1 - t) : 1)
    }
}

/// Keep a single orb alive when a gesture changes state. Audio levels
/// invalidate only its drawing, never the positions of the controls.
private struct EdgeRing: View {
    let mode: VoiceOrbMode
    let diameter: CGFloat
    let state: AppState
    @State private var levels: [Float] = []

    var body: some View {
        VoiceOrbView(mode: mode, levels: mode.isVoiceDriven ? levels : [], isDarkBackground: true)
            .frame(width: VoiceOrbView.canvasSize, height: VoiceOrbView.canvasSize)
            .scaleEffect((diameter - (mode.isActive ? 14 : 11)) / VoiceOrbView.orbSize)
            .frame(width: diameter, height: diameter)
            .onReceive(state.$audioLevels) { if mode.isVoiceDriven { levels = $0 } }
    }
}

/// Grow away from the ring. The ticker scrolls in the actual maximum
/// viewport, and its visible clip always ends before the trailing inset.
private struct EdgeVoiceActivity: View {
    @ObservedObject var flow: IslandAgentFlowStore
    let mode: VoiceOrbMode
    let layout: EdgeFanLayout
    @State private var textWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let drop = mode == .dropVoice || mode == .dropProcessing
        let face = drop ? flow.dropFace : IslandAgentFlowStore.DropFace(
            wing: flow.wing, label: flow.activityLabel, provider: flow.recordingProviderBrand)
        let recording = if case .recording = face.wing { true } else { false }
        let input = layout.input
        let trailing: CGFloat = recording ? EdgeInputLayout.textInset : 0
        let viewport = max(0, input.maximumWidth - trailing)
        let measured = recording
            ? IslandAgentWingView.recordingFaceWidth(textWidth: textWidth + 2,
                providerMarkVisible: face.provider != nil, maximum: viewport)
            : IslandAgentWingView.actingMeasuredContentWidth(label: face.label, providerMarkVisible: face.provider != nil)
        let strip = input.strip(width: measured + trailing)
        if recording || (face.wing == .acting && !face.label.isEmpty) {
            IslandAgentWingView(wing: face.wing, faceWidth: strip.width - trailing, activityLabel: face.label,
                                recordingProviderBrand: face.provider, height: strip.height,
                                onComposingFocusChange: { _ in },
                                recordingViewportWidth: viewport,
                                onRecordingTextWidthChange: { width, text in
                                    guard !text.isEmpty, width.isFinite else { return }
                                    let next = min(viewport, ceil(width))
                                    if next > textWidth { textWidth = next }
                                })
                .frame(width: strip.width - trailing, height: strip.height, alignment: .leading)
                .clipped()
                .padding(.trailing, trailing)
                .background(.black.opacity(0.92), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
                .clipShape(Capsule())
                .position(x: strip.midX, y: layout.size.height - strip.midY)
                .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: recording)
                .onChange(of: recording) { _, isRecording in
                    if !isRecording { textWidth = 0 }
                }
                .allowsHitTesting(false)
        }
    }
}
