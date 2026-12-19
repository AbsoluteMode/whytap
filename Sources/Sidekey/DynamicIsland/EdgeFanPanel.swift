import AppKit
import Combine
import SwiftUI

struct EdgeFanStatus: Equatable {
    let permitsHover: Bool
    let recording: Bool
    let dimmed: Bool
    var voice: VoiceOrbMode? = nil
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
    private var dragging = false
    private var suppressUntilExit = false
    private var pendingOpen: Task<Void, Never>?
    var onAction: (EdgeFanTarget) -> Void = { _ in }
    var onLayoutChange: () -> Void = {}
    var currentAnchor: EdgeAnchor { model.layout.anchor }
    var isExpanded: Bool { model.expanded }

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
        slots = HoverLayoutStore.shared.$slots.sink { [weak self] tools in
            guard let self else { return }
            self.collapse()
            self.model.layout = EdgeFanLayout(anchor: self.model.layout.anchor, slots: tools,
                                              recording: self.model.status.recording, in: self.workArea)
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func present(anchor: EdgeAnchor, visible: CGRect, status: EdgeFanStatus) {
        if self.anchor != anchor || workArea != visible || model.status.recording != status.recording {
            collapse()
            self.anchor = anchor
            workArea = visible
            model.layout = EdgeFanLayout(anchor: anchor, slots: HoverLayoutStore.shared.slots,
                                         recording: status.recording, in: visible)
            setFrame(anchor.fanFrame(in: visible), display: false)
            suppressUntilExit = false
        }
        if status.voice != model.status.voice || (!status.permitsHover && model.expanded) {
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
        guard isVisible, model.status.voice == nil, model.layout.targets.contains(target) else { return }
        if case .tool(let tool) = target, (!model.expanded || tool.isComingSoon) { return }
        collapse()
        onAction(target)
    }

    private func hit(_ cursor: NSPoint) -> EdgeFanTarget? {
        model.layout.target(at: convertPoint(fromScreen: cursor), open: model.expanded)
    }

    private func move(to next: EdgeAnchor) {
        model.layout = EdgeFanLayout(anchor: next, slots: HoverLayoutStore.shared.slots,
                                     recording: model.status.recording, in: workArea)
        setFrame(next.fanFrame(in: workArea), display: true)
        onLayoutChange()
    }

    /// The island's two existing mouse monitors drive this too. Hold the
    /// fan across gaps, but let the underlying app receive every gap click.
    func route(_ cursor: NSPoint) -> Bool {
        guard isVisible, model.status.voice == nil else { return false }
        if start != nil { return true }
        if model.expanded && !EdgeFanLayout.retainsFan(at: cursor, frame: frame,
            notification: IslandNotificationPanel.shared.adjacentFrame) { collapse() }
        let target = hit(cursor)
        if target == nil { suppressUntilExit = false }
        if target != model.hovered { model.hovered = target }
        let ignore = target == nil
        if ignoresMouseEvents != ignore { ignoresMouseEvents = ignore }
        if target == .orb && !model.expanded && model.status.permitsHover && !suppressUntilExit
            && NSEvent.pressedMouseButtons == 0 {
            if pendingOpen == nil {
                pendingOpen = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
                    guard let self else { return }
                    self.pendingOpen = nil
                    guard self.isVisible, self.start == nil, self.model.status.permitsHover,
                          self.hit(NSEvent.mouseLocation) == .orb, NSEvent.pressedMouseButtons == 0 else { return }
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
        case .leftMouseDown:
            guard let target = hit(cursor) else { return }
            start = cursor
            model.pressed = target
        case .leftMouseDragged:
            guard let start, anchor != nil else { return }
            if model.pressed == .orb, dragging || hypot(cursor.x - start.x, cursor.y - start.y) >= 5 {
                dragging = true
                model.expanded = false
                move(to: EdgeAnchor.nearest(to: cursor, in: workArea))
            } else if model.pressed != .orb, hit(cursor) != model.pressed {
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

    private var slide: AnyTransition {
        let side = model.layout.anchor.side
        let x: CGFloat = side.horizontal ? 0 : (side == .left ? -34 : 34)
        let y: CGFloat = side.horizontal ? (side == .top ? -34 : 34) : 0
        return reduceMotion ? .identity : .opacity.combined(with: .offset(x: x, y: y))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.expanded {
                ForEach(model.layout.tools, id: \.self) { tool in
                    control(.tool(tool)).transition(slide)
                }
            }
            if let voice = model.status.voice {
                EdgeVoiceActivity(flow: flow, mode: voice, layout: model.layout)
                    .transition(slide)
            } else {
                control(.orb)
            }
        }
        .frame(width: model.layout.size.width, height: model.layout.size.height, alignment: .topLeading)
        .clipped()
        .onReceive(meeting.$meetingRecordingDuration.removeDuplicates()) { duration = $0 }
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: model.expanded)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.status.voice != nil)
        .background(IslandHoverMenuDismissObserver(enabled: model.expanded, consumesEscapeElsewhere: false,
                                                    ignores: { $0.window is IslandNotificationPanel },
                                                    onDismiss: model.dismiss))
    }

    private func control(_ target: EdgeFanTarget) -> some View {
        let rect = model.layout.rect(target, open: model.expanded)
        let center = target == .orb
        let side = model.layout.anchor.side
        let iconFirst = side != .right
        let tool: HoverTool? = { if case .tool(let value) = target { return value }; return nil }()
        let info = tool.map(HoverToolRegistry.info)
        let stopping = tool == .meetingRecord && model.status.recording
        let title = stopping ? "Stop " + IslandMeetingRecordingSlot.formattedElapsed(duration) : info?.title
        let disabled = tool?.isComingSoon == true
        let highlighted = !disabled && model.hovered == target
        let down = !disabled && model.pressed == target
        return Button {
            model.activate(target)
        } label: {
            ZStack {
                if center {
                    VoiceOrbView(mode: .idle, levels: [], isDarkBackground: true)
                        .frame(width: VoiceOrbView.canvasSize, height: VoiceOrbView.canvasSize)
                        .scaleEffect((rect.width - 11) / VoiceOrbView.orbSize)
                        .frame(width: rect.width, height: rect.height)
                        .allowsHitTesting(false)
                    if model.expanded {
                        Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .semibold))
                    }
                    if model.status.recording && !model.expanded {
                        let offset = rect.width / 2 - 5
                        Capsule().fill(.red)
                            .frame(width: side.horizontal ? 23 : 4, height: side.horizontal ? 4 : 23)
                            .offset(x: side.horizontal ? 0 : (iconFirst ? offset : -offset),
                                    y: side.horizontal ? (side == .top ? offset : -offset) : 0)
                    }
                } else if let info {
                    HStack(spacing: 9) {
                        if !iconFirst { Spacer(minLength: 0); Text(title ?? "").monospacedDigit() }
                        Image(systemName: stopping ? "stop.fill" : info.sfSymbol)
                            .foregroundStyle(stopping ? Color.red : .white)
                            .frame(width: 19)
                        if iconFirst { Text(title ?? "").monospacedDigit(); Spacer(minLength: 0) }
                    }
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.82)
                    .padding(.horizontal, 12)
                }
            }
            .frame(width: rect.width, height: rect.height)
            .foregroundStyle(.white)
            .background {
                IslandHoverBackdropView(backdrop: IslandHoverBackdropPolicy.backdrop(
                    nativeGlassAvailable: IslandHoverGlass.usesNativeLiquidGlass,
                    reduceTransparency: reduceTransparency), cornerRadius: rect.height / 2)
                Capsule().fill(.black.opacity(center ? 0.93 : 0.62))
                Capsule().fill(.white.opacity(down ? 0.30 : highlighted ? 0.17 : 0))
            }
            .clipShape(Capsule(style: .circular))
            .overlay(Capsule(style: .circular).strokeBorder(.white.opacity(highlighted ? 0.6 : 0.24)))
            .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(title ?? (model.status.recording ? "Search tools, meeting recording" : "Search all tools"))
        .opacity(disabled ? 0.45 : (model.status.dimmed && !model.expanded && !highlighted ? 0.54 : 1))
        .scaleEffect(down ? 0.95 : 1)
        .shadow(color: .black.opacity(0.26), radius: 6, y: 3)
        .position(x: rect.midX, y: model.layout.size.height - rect.midY)
    }
}

/// Reuse the normal voice palette, provider and transcript. This surface is
/// passive so the editor can keep receiving clicks and the release gesture.
private struct EdgeVoiceActivity: View {
    @ObservedObject var flow: IslandAgentFlowStore
    let mode: VoiceOrbMode
    let layout: EdgeFanLayout
    @State private var levels: [Float] = []

    var body: some View {
        let side = layout.anchor.side
        let rect = layout.rect(.orb, open: true)
        let width = min(flow.wingFaceWidth + 10, side.horizontal ? 270 : 148)
        let x = rect.midX + (side.horizontal ? 0 : (side == .right ? -8 : 8))
        let y = layout.size.height - rect.midY + (side.horizontal ? (side == .top ? 8 : -8) : 0)
        ZStack(alignment: .topLeading) {
            VoiceOrbView(mode: mode, levels: levels, isDarkBackground: true)
                .scaleEffect(1.34)
                .frame(width: 48, height: 48)
                .background(.black.opacity(0.90), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.28)))
                .position(x: x, y: y)
            if showsLabel {
                IslandAgentWingView(wing: flow.wing, faceWidth: width - 10, activityLabel: flow.activityLabel,
                                    recordingProviderBrand: flow.recordingProviderBrand, height: 36,
                                    onComposingFocusChange: { _ in },
                                    onRecordingTextWidthChange: flow.recordingTextWidthChanged)
                    .frame(width: width - 10, height: 36, alignment: .leading)
                    .clipped()
                    .padding(.trailing, 10)
                    .background(.black.opacity(0.90), in: Capsule())
                    .clipShape(Capsule())
                    .position(x: side.horizontal
                              ? min(layout.size.width - width / 2 - 6, max(width / 2 + 6, x))
                              : x + (side == .right ? -1 : 1) * (width / 2 + 32),
                              y: side.horizontal ? y + (side == .top ? 50 : -50) : y)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .onReceive(AppState.shared.$audioLevels) { levels = $0 }
        .allowsHitTesting(false)
    }

    private var showsLabel: Bool {
        if case .recording(let text) = flow.wing { return !text.isEmpty }
        return flow.wing == .acting && !flow.activityLabel.isEmpty
    }
}
