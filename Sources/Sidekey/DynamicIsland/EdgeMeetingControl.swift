import AppKit
import SwiftUI

/// The active control and the transient mode/keyboard feedback have separate
/// windows. A mode change must never turn a gap in the popup into a Stop hit.
struct EdgeReadoutPlacement {
    let meeting: CGRect?
    let reserved: EdgePopupLayout
    let transient: EdgeFeedback

    init(_ feedback: EdgeFeedback, layout: EdgePopupLayout, area: CGRect) {
        var layout = layout
        if feedback.elapsed != nil {
            let frame = layout.place(EdgeRecordingReadout.size, in: area, kind: .status)
            meeting = frame
            layout.occupied.append(frame)
        } else {
            meeting = nil
        }
        var transient = feedback
        transient.elapsed = nil
        transient.paused = false
        self.transient = transient
        // Reserve Stop first so an incoming notification cannot move it mid-click.
        reserved = layout
    }

    func status(in area: CGRect, avoiding notification: CGRect?) -> CGRect? {
        guard let size = transient.size else { return nil }
        // Align only this receipt with its own check. A notification, timer
        // or other control always keeps its existing place.
        if let mark = reserved.actionCheck, transient.actionDetail != nil, !transient.actionCompleted,
           transient.mode == nil, transient.keyboard == nil, !transient.smartOnly {
            let x = mark.midX <= area.midX ? mark.maxX + EdgeInputLayout.gap
                : mark.minX - EdgeInputLayout.gap - size.width
            let frame = CGRect(x: x, y: mark.midY - size.height / 2, width: size.width, height: size.height)
            let occupied = reserved.obstacles(in: area) + [notification].compactMap { $0 }
            if area.insetBy(dx: 10, dy: 3).contains(frame),
               !occupied.contains(where: { $0.insetBy(dx: -8, dy: -8).intersects(frame) }) {
                return frame
            }
        }
        return reserved.place(size, in: area, avoiding: notification, kind: .status)
    }
}

@MainActor
final class EdgeMeetingControlState: ObservableObject {
    @Published var elapsed = ""
    @Published var paused = false
    @Published var hovered = false
    @Published var pressed = false
    @Published var enabled = false
    var stop: () -> Void = {}
}

struct EdgeRecordingReadout: View {
    static let size = CGSize(width: 90, height: 32)
    static let button = CGRect(x: 5, y: 3, width: 28, height: 26)
    @ObservedObject var state: EdgeMeetingControlState
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let over = state.hovered && state.enabled
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        HStack(spacing: 4) {
            Button(action: state.stop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 1, green: 0.36, blue: 0.35))
                    .scaleEffect(state.pressed && !reduced ? 0.84 : 1)
                    .frame(width: Self.button.width, height: Self.button.height)
                    .background(shape.fill(.white.opacity(state.pressed ? 0.20 : over ? 0.14 : 0.065)))
                    .overlay(shape.strokeBorder(.white.opacity(focused ? 0.90 : over ? 0.34 : 0.10),
                                                lineWidth: focused ? 1.5 : 0.75))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focused)
            .focusEffectDisabled()
            .disabled(!state.enabled)
            .onHover { state.hovered = $0 }
            .animation(reduced ? nil : .easeOut(duration: 0.12), value: over)
            .animation(reduced ? nil : .easeOut(duration: 0.07), value: state.pressed)
            .accessibilityLabel("Stop meeting recording")
            .help("Stop recording")
            Text(state.elapsed)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .foregroundStyle(state.paused ? Color.yellow : Color.white)
                .frame(width: 48)
                .allowsHitTesting(false)
                .accessibilityLabel((state.paused ? "Meeting paused " : "Recording meeting ") + state.elapsed)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background { EdgePanelSurface(radius: 13) }
    }
}

/// A nonactivating panel with one control. The timer never takes part in
/// hit testing. Only a press and release on the same button can end a take.
@MainActor
final class EdgeMeetingControlPanel: NSPanel {
    let state = EdgeMeetingControlState()
    private let stop: () -> Void
    private var pressFrame: CGRect?

    init(protected: Bool, stop: @escaping () -> Void) {
        self.stop = stop
        super.init(contentRect: CGRect(origin: .zero, size: EdgeRecordingReadout.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        level = .screenSaver
        sharingType = protected ? .none : .readOnly
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        animationBehavior = .none
        state.stop = { [weak self] in self?.stopOnce() }
        let host = NSHostingView(rootView: EdgeRecordingReadout(state: state))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: EdgeRecordingReadout.size)
        contentView = host
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func present(elapsed: String, paused: Bool, at target: CGRect) {
        if state.elapsed != elapsed { state.elapsed = elapsed }
        if state.paused != paused { state.paused = paused }
        if frame != target {
            state.hovered = false
            cancelPress()
            setFrame(target, display: true)
        }
        if !isVisible {
            state.enabled = true
            orderFrontRegardless()
        }
    }

    func dismiss() {
        state.hovered = false
        cancelPress()
        state.enabled = false
        orderOut(nil)
    }

    private func cancelPress() {
        pressFrame = nil
        if state.pressed { state.pressed = false }
    }

    private func stopOnce() {
        guard state.enabled, isVisible else { return }
        cancelPress()
        state.enabled = false
        stop()
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            cancelPress()
            guard isVisible, state.enabled, EdgeRecordingReadout.button.contains(event.locationInWindow) else { return }
            pressFrame = frame
            state.pressed = true
        case .leftMouseDragged:
            state.pressed = pressFrame == frame && EdgeRecordingReadout.button.contains(event.locationInWindow)
        case .leftMouseUp:
            let shouldStop = pressFrame == frame && EdgeRecordingReadout.button.contains(event.locationInWindow)
            cancelPress()
            if shouldStop { stopOnce() }
        default:
            super.sendEvent(event)
        }
    }
}
