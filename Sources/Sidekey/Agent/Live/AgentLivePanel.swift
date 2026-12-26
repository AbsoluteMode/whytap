import AppKit
import SwiftUI

/// This panel never makes itself key on presentation. The user's active
/// window remains the target, also in a full screen Space.
// WHY: .project-docs/decisions/2026-12-26-agent-live.md
@MainActor
final class AgentLivePanel: NSPanel {
    private let pointer = IslandHoverHitBridge()
    static let contentSize = NSSize(width: 486, height: 62)
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(session: AgentLiveSession) {
        super.init(contentRect: NSRect(origin: .zero, size: Self.contentSize),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        sharingType = .none
        level = .screenSaver
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let surface = FirstClickHostingView(rootView: AgentLiveSurface(session: session)
            .environment(\.islandAnswerHitBridge, pointer)
            .islandHoverHitRegion(bridge: pointer, surface: .agentAnswer))
        surface.sizingOptions = []
        surface.autoresizingMask = [.width, .height]
        contentView = surface
        for name in [IslandScreenResolver.selectionDidChangeNotification, NSApplication.didChangeScreenParametersNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(reposition), name: name, object: nil)
        }
    }

    // While the user works in another app the nonactivating panel may
    // receive the first click only at window level, just like the island.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if pointer.mouseDown(at: event.locationInWindow, in: self, allowed: false, allowsAnswer: true) { return }
        case .leftMouseDragged where pointer.consumesPointerSequence:
            pointer.mouseDragged(at: event.locationInWindow, in: self, allowed: false, allowsAnswer: true)
            return
        case .leftMouseUp where pointer.consumesPointerSequence:
            pointer.mouseUp(at: event.locationInWindow, in: self, allowed: false, allowsAnswer: true)
            return
        default: break
        }
        super.sendEvent(event)
    }

    override func orderOut(_ sender: Any?) {
        pointer.discardSequence()
        super.orderOut(sender)
    }

    func showLive() {
        reposition()
        orderFrontRegardless()
    }

    static func placement(in visible: CGRect) -> CGRect {
        CGRect(x: (visible.midX - contentSize.width / 2).rounded(), y: visible.minY + 20,
               width: contentSize.width, height: contentSize.height)
    }

    @objc private func reposition() {
        setFrame(Self.placement(in: IslandScreenResolver.currentVisibleFrame()), display: true)
    }
}

struct AgentLiveSurface: View {
    @ObservedObject var session: AgentLiveSession
    @ObservedObject private var screen: LiveScreen

    init(session: AgentLiveSession) {
        self.session = session
        self.screen = session.screen
    }

    var body: some View {
        LiveStrip(phase: session.phase, partial: session.partial, level: session.level,
                  muted: session.muted, screen: screen.state, destination: screen.destination,
                  onKeyboard: session.openKeyboard, onScreen: session.toggleScreen,
                  onMute: session.toggleMute, onStop: session.stop, onRetry: session.retry,
                  usingMac: session.usingMac, workingWhileListening: session.workingWhileListening,
                  macStep: session.macStep)
    }
}

struct LiveStrip: View {
    let phase: AgentLiveSession.Phase
    let partial: String
    let level: Double
    let muted: Bool
    let screen: LiveScreen.State
    let destination: String?
    let onKeyboard: () -> Void
    let onScreen: () -> Void
    let onMute: () -> Void
    let onStop: () -> Void
    let onRetry: () -> Void
    var usingMac = false
    var workingWhileListening = false
    var macStep: String?

    private var error: Bool { if case .problem = phase { return true }; return false }
    private var detail: String {
        if !partial.isEmpty { return partial }
        if usingMac, phase == .working, let macStep { return macStep }
        if workingWhileListening { return "Working · Listening…" }
        if phase == .working && !muted { return "Working · Listening" }
        return phase.label
    }
    private var micOff: Bool { muted || phase == .typing }
    private var needsControl: Bool { phase == .problem(LiveFailure.accessibility.message) }
    private var title: String {
        if error { return "Live paused" }
        if let problem = screen.problem { return problem }
        if screen == .sharing, let destination { return "Live · " + destination }
        return "Live"
    }

    private var shareLabel: String {
        switch screen {
        case .starting: return "Starting…"
        case .sharing: return usingMac ? "Using Mac" : "Sharing"
        case .permission: return "Allow screen"
        case .accessibility: return "Accessibility"
        case .off: return usingMac ? "Use Mac" : "Share screen"
        default: return "Retry screen"
        }
    }

    private var shareHint: String {
        if screen == .accessibility { return "Open Accessibility settings or resume after granting access" }
        if usingMac {
            return screen.engaged ? "Stop Mac control and screen sharing" : LiveComposerButton.macHint
        }
        return screen.engaged ? "Stop sharing this display"
            : "Share this display. Frames go to your Agent model with Live requests."
    }

    var body: some View {
        HStack(spacing: 8) {
            if error {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    .frame(width: 26)
            } else {
                LiveControl(title: phase == .typing ? "Microphone paused while typing" : muted ? "Turn microphone on" : "Mute microphone", action: onMute) {
                    Image(systemName: micOff ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(micOff ? Color.orange : Color.white)
                        .frame(width: 36, height: 36)
                }
                .disabled(phase == .connecting || phase == .typing)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(screen.problem == nil ? Color.white : Color.orange)
                        .lineLimit(1)
                    if !micOff && !error && screen.problem == nil {
                        HStack(alignment: .center, spacing: 2) {
                            ForEach(Array([0.45, 0.78, 1.0, 0.67, 0.35].enumerated()), id: \.offset) { _, ratio in
                                Capsule().fill(Color.mint)
                                    .frame(width: 2.5, height: 3 + 11 * ratio * level)
                            }
                        }
                        .frame(height: 14)
                        .accessibilityHidden(true)
                    }
                }
                Text(detail)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.79))
                    .lineLimit(error ? 2 : 1)
                    .truncationMode(partial.isEmpty ? .tail : .head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            if error {
                LiveControl(title: needsControl ? "Open Accessibility settings or retry after granting access" : "Try again",
                            action: onRetry) {
                    Image(systemName: needsControl ? "gearshape" : "arrow.clockwise").frame(width: 36, height: 36)
                }
            } else {
                LiveControl(title: "Type in this conversation", action: onKeyboard) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 36, height: 36)
                }
                .disabled(phase == .typing)
                LiveControl(title: shareHint,
                            tint: screen.engaged ? .mint : .white, action: onScreen) {
                    HStack(spacing: 5) {
                        Image(systemName: usingMac && screen.engaged ? "cursorarrow.click.2" : screen.engaged ? "rectangle.inset.filled" : "display")
                            .font(.system(size: 13, weight: .semibold))
                        Text(shareLabel).font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(screen.engaged ? Color.mint : Color.white)
                    .frame(width: 116, height: 36)
                }
            }
            LiveControl(title: error ? "Close" : "End conversation", tint: error ? .white : .red, action: onStop) {
                HStack(spacing: 6) {
                    Image(systemName: error ? "xmark" : "stop.fill")
                        .font(.system(size: 11, weight: .bold))
                    Text(error ? "Close" : "Stop").font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 12).frame(height: 36)
            }
        }
        .padding(.horizontal, 12)
        .frame(width: AgentLivePanel.contentSize.width, height: AgentLivePanel.contentSize.height)
        .foregroundStyle(.white)
        .background(Color(white: 0.09).opacity(0.97), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
        .colorScheme(.dark)
    }
}

struct LiveComposerButton: View {
    static let macHint = "Use Mac. Listen and share this screen with your Agent model. Actions, including Send, run immediately."
    static let width: CGFloat = 54 + 4 + 78

    let action: () -> Void
    let macAction: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            LiveControl(title: "Live. Start listening with the microphone. Replies appear as text.", action: action) {
                label("Live", symbol: "waveform", width: 54)
            }
            LiveControl(title: Self.macHint, tint: .mint, action: macAction) {
                label("Use Mac", symbol: "cursorarrow.click.2", width: 78).foregroundStyle(Color.mint)
            }
        }
        .foregroundStyle(.white)
        .colorScheme(.dark)
    }

    private func label(_ title: String, symbol: String, width: CGFloat) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(title)
        }
        .font(.system(size: 11, weight: .semibold))
        .frame(width: width, height: 22)
    }
}

private struct LiveControl<Label: View>: View {
    let title: String
    var tint: Color = .white
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @Environment(\.islandAnswerHitBridge) private var bridge
    @Environment(\.isEnabled) private var enabled
    @State private var id = UUID()
    @FocusState private var focused: Bool
    var body: some View {
        let button = Button(action: action, label: label)
            .buttonStyle(LiveControlStyle(tint: tint, focused: focused))
            .focused($focused)
            .accessibilityLabel(title)
            .help(title)
        if let bridge, enabled {
            button.islandHoverHitTarget(bridge: bridge, id: .init(agentControl: id), context: title, action: action)
        } else {
            button
        }
    }
}

private struct LiveControlStyle: ButtonStyle {
    let tint: Color
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(LiveControlFeedback(tint: tint, enabled: enabled, focused: focused, hovered: hovered,
                                          pressed: nativePressed || configuration.isPressed))
            .onHover { hovered = enabled && $0 }
    }
}

/// Keep the text at full contrast while changing the whole hit surface.
struct LiveControlFeedback: ViewModifier {
    let tint: Color
    let enabled: Bool
    let focused: Bool
    let hovered: Bool
    let pressed: Bool

    func body(content: Content) -> some View {
        let hot = enabled && hovered
        let down = enabled && pressed
        let red = tint == .red
        let fill = red ? (down ? 0.46 : hot ? 0.68 : 0.60) : (down ? 0.16 : hot ? 0.22 : 0.12)
        let ring = enabled && focused ? 1.0 : down ? 0.82 : hot ? 0.55 : 0.0
        content
            .background(tint.opacity(fill), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(ring), lineWidth: enabled && focused ? 2 : 1))
            .contentShape(Capsule())
            .opacity(enabled ? 1 : 0.38)
    }
}
