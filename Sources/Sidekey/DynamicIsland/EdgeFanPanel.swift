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
    var showsFullRing: Bool { drawerOpen || closesAnswer || command != nil || voice != nil }

    func symbol(highlighted: Bool) -> String? {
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
    var activate: (EdgeFanTarget) -> Void = { _ in }
    var dismiss: () -> Void = {}
}

/// Kept independent of the much larger island window so the orb can live
/// flush against the selected display without drawing on the next display.
@MainActor
final class EdgeFanPanel: NSPanel {
    private let model = EdgeFanModel()
    private var slots: AnyCancellable?
    private var anchor: EdgeAnchor?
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
    var menuBounds: CGRect { convertToScreen(model.layout.menuBounds) }
    var dragAnchor: EdgeAnchor? { dragging ? currentAnchor : nil }

    init(flow: IslandAgentFlowStore) {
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
        slots = HoverLayoutStore.shared.objectWillChange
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

    private func updateLayout(for anchor: EdgeAnchor, status: EdgeFanStatus) {
        let store = HoverLayoutStore.shared
        let keys = HotkeyPreferences.shared
        let layout = EdgeFanLayout(anchor: anchor, slots: store.slots, recording: status.recording,
                                   in: workArea, selected: store.edgeSelection, mode: status.dropMode,
                                   bindings: keys.configuration.edgeBindings(unavailable: keys.unavailableToolShortcuts))
        guard model.layout != layout || frame != anchor.fanFrame(in: workArea, size: layout.size) else { return }
        if model.expanded, model.layout.tools != layout.tools { collapse() }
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
        start = nil
        rightPressed = false
        dragging = false
        model.pressed = nil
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
        if start != nil || rightPressed { return true }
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
                    self.model.expanded = true
                    self.onLayoutChange()
                    self.orderFrontRegardless()
                    _ = self.route(NSEvent.mouseLocation)
                }
            }
        } else {
            pendingOpen?.cancel()
            pendingOpen = nil
        }
        return model.expanded || target != nil
    }

    override func sendEvent(_ event: NSEvent) {
        let cursor = convertPoint(toScreen: event.locationInWindow)
        switch event.type {
        case .rightMouseDown:
            rightPressed = start == nil && hit(cursor) == .closeAnswer && !model.status.hasRequest
            if rightPressed { model.pressed = .closeAnswer }
        case .rightMouseUp:
            guard rightPressed else { return }
            rightPressed = false
            model.pressed = nil
            if hit(cursor) == .closeAnswer { activate(.orb) }
            _ = route(cursor)
        case .leftMouseDown:
            guard !rightPressed, let target = hit(cursor) else { return }
            start = cursor
            model.pressed = target
        case .leftMouseDragged:
            guard let start, anchor != nil else { return }
            if model.pressed == .orb || model.pressed == .closeAnswer, dragging || hypot(cursor.x - start.x, cursor.y - start.y) >= 5 {
                dragging = true
                model.expanded = false
                move(to: EdgeAnchor.nearest(to: cursor, in: workArea))
            } else if model.pressed != .orb, model.pressed != .closeAnswer, hit(cursor) != model.pressed {
                model.pressed = nil
            }
        case .leftMouseUp:
            guard start != nil else { return }
            let pressed = model.pressed
            start = nil
            model.pressed = nil
            if dragging {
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
        let ring = model.layout.rect(.orb, open: true)
        let button = model.layout.rect(target, open: true)
        let dx = ring.midX - button.midX
        let dy = button.midY - ring.midY
        let amount = min(0.18, 18 / max(1, hypot(dx, dy)))
        return .asymmetric(insertion: .offset(x: dx * amount, y: dy * amount).combined(with: .opacity),
                           removal: .opacity.animation(.easeOut(duration: 0.14)))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.expanded {
                ForEach(model.layout.buttons, id: \.self) { target in
                    control(target).transition(reveal(target))
                }
            }
            if let mode = model.status.voice, mode != .agentTextInputActive, mode != .googleTextInputActive {
                EdgeVoiceActivity(flow: flow, mode: mode, layout: model.layout)
                    .transition(reduceMotion ? .identity : .opacity)
            }
            control(model.status.closesAnswer ? .closeAnswer : .orb)
        }
        .frame(width: model.layout.size.width, height: model.layout.size.height, alignment: .topLeading)
        .clipped()
        .onReceive(meeting.$meetingRecordingDuration.removeDuplicates()) { duration = $0 }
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
                             : tool?.edgeTitle(mode: model.status.dropMode)
        let disabled = tool?.isComingSoon == true || (model.status.hasRequest && !closing && !passive)
        let active = model.status.command
        let shortcut = tool.flatMap { model.layout.labels[$0]?.shortcut }
        let highlighted = !disabled && model.hovered == target
        let down = !disabled && model.pressed == target
        let large = highlighted && !center && !reduceMotion
        let rect = passive ? model.layout.input.ring
            : model.layout.rect(target, open: model.expanded || model.status.showsFullRing, magnified: large)
        let showLight = center && !model.expanded && !model.status.showsFullRing
        let size = center ? CGSize(width: EdgeInputLayout.diameter, height: EdgeInputLayout.diameter) : rect.size
        let radius = center ? size.height / 2 : EdgeFanLayout.toolRadius + (large ? 1 : 0)
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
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
                    shape.fill(EdgeControlSurface.tint(opaque: reduceTransparency))
                }
                EdgeControlSurface(radius: radius, highlighted: highlighted, pressed: down)
            }
            .clipShape(shape)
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
        }
        .opacity(disabled ? 0.45 : (!passive && model.status.dimmed && !model.expanded && !highlighted ? 0.54 : 1))
        .scaleEffect(center && !reduceMotion && down ? 0.96 : 1)
        .shadow(color: .black.opacity(showLight ? 0 : highlighted ? 0.30 : 0.22),
                radius: highlighted ? 7 : 5, y: 2)
        .position(x: rect.midX, y: model.layout.size.height - rect.midY)
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: highlighted)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: down)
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
