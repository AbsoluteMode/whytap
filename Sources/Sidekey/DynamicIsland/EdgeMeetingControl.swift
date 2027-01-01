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
        transient.size.map { reserved.place($0, in: area, avoiding: notification, kind: .status) }
    }
}

@MainActor
final class EdgeMeetingControlState: ObservableObject {
    @Published var side: IslandPosition = .left
    @Published var elapsed = ""
    @Published var paused = false
    @Published var hovered = false
    @Published var pressed = false
    @Published var enabled = false
    var stop: () -> Void = {}
}

struct EdgeRecordingReadout: View {
    static let size = CGSize(width: 90, height: 32)
    // The SwiftUI label and AppKit's first-mouse dispatch must move together.
    static func button(for side: IslandPosition) -> CGRect {
        CGRect(x: side == .left ? 3 : size.width - 31, y: 3, width: 28, height: 26)
    }

    static func timerX(for side: IslandPosition) -> CGFloat {
        side == .left ? size.width - 29.5 : 29.5
    }

    @ObservedObject var state: EdgeMeetingControlState
    let meter: MeetingRecordingMeter
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let over = state.hovered && state.enabled
        let button = Self.button(for: state.side)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ZStack {
            if state.enabled && !state.paused && !reduced {
                EdgeMeetingMeter(meter: meter, side: state.side)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            Button(action: state.stop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 1, green: 0.36, blue: 0.35))
                    .scaleEffect(state.pressed && !reduced ? 0.84 : 1)
                    .frame(width: button.width, height: button.height)
                    .background(shape.fill(.white.opacity(state.pressed ? 0.20 : over ? 0.14 : 0.065)))
                    .background(shape.fill(Color(white: 0.105).opacity(0.8)))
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
            .position(x: button.midX, y: button.midY)
            Text(state.elapsed)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .foregroundStyle(state.paused ? Color.yellow : Color.white)
                .shadow(color: .black.opacity(0.85), radius: 2)
                .frame(width: 48)
                .position(x: Self.timerX(for: state.side), y: Self.size.height / 2)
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

    init(protected: Bool, meter: MeetingRecordingMeter, stop: @escaping () -> Void) {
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
        let host = NSHostingView(rootView: EdgeRecordingReadout(state: state, meter: meter))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: EdgeRecordingReadout.size)
        contentView = host
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func present(elapsed: String, paused: Bool, at target: CGRect, from side: IslandPosition) {
        if state.elapsed != elapsed { state.elapsed = elapsed }
        if state.paused != paused { state.paused = paused }
        if frame != target || state.side != side {
            state.hovered = false
            cancelPress()
            if state.side != side { state.side = side }
            if frame != target { setFrame(target, display: true) }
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
        var inside: Bool { EdgeRecordingReadout.button(for: state.side).contains(event.locationInWindow) }
        switch event.type {
        case .leftMouseDown:
            cancelPress()
            guard isVisible, state.enabled, inside else { return }
            pressFrame = frame
            state.pressed = true
        case .leftMouseDragged:
            state.pressed = pressFrame == frame && inside
        case .leftMouseUp:
            let shouldStop = pressFrame == frame && inside
            cancelPress()
            if shouldStop { stopOnce() }
        default:
            super.sendEvent(event)
        }
    }
}
