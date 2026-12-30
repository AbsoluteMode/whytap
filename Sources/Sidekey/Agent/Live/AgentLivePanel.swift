import AppKit
import SwiftUI

/// This panel never makes itself key on presentation. The user's active
/// window remains the target, also in a full screen Space.
// WHY: .project-docs/decisions/2026-12-26-agent-live.md
@MainActor
final class AgentLivePanel: NSPanel {
    private let pointer = IslandHoverHitBridge()
    static let contentSize = NSSize(width: 364, height: 62)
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

    var body: some View {
        LiveStrip(phase: session.phase, partial: session.partial, level: session.level,
                  muted: session.muted, onMute: session.toggleMute, onStop: session.stop, onRetry: session.start)
    }
}

struct LiveStrip: View {
    let phase: AgentLiveSession.Phase
    let partial: String
    let level: Double
    let muted: Bool
    let onMute: () -> Void
    let onStop: () -> Void
    let onRetry: () -> Void

    private var error: Bool { if case .problem = phase { return true }; return false }
    private var detail: String { partial.isEmpty ? phase.label : partial }

    var body: some View {
        HStack(spacing: 8) {
            if error {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    .frame(width: 26)
            } else {
                LiveControl(title: muted ? "Turn microphone on" : "Mute microphone", action: onMute) {
                    Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(muted ? Color.orange : Color.white)
                        .frame(width: 36, height: 36)
                }
                .disabled(phase == .connecting)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(error ? "Live paused" : "Live")
                        .font(.system(size: 13, weight: .semibold))
                    if !muted && !error {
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
                LiveControl(title: "Try again", action: onRetry) {
                    Image(systemName: "arrow.clockwise").frame(width: 36, height: 36)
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
    let action: () -> Void
    var body: some View {
        LiveControl(title: "Start live conversation", tint: .mint, action: action) {
            HStack(spacing: 4) {
                Image(systemName: "waveform").font(.system(size: 11, weight: .semibold))
                Text("Live").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Color.mint)
            .frame(width: 54, height: 22)
        }
        .colorScheme(.dark)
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
        let hot = enabled && hovered
        let down = enabled && (nativePressed || configuration.isPressed)
        let idle = tint == .red ? 0.72 : 0.12
        configuration.label
            .background(tint.opacity(down ? 0.48 : hot ? min(idle + 0.19, 1) : idle), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(enabled && focused ? 0.95 : hot ? 0.55 : 0),
                                             lineWidth: focused ? 2 : 1))
            .contentShape(Capsule())
            .opacity(enabled ? (down ? 0.77 : 1) : 0.38)
            .onHover { hovered = enabled && $0 }
    }
}
