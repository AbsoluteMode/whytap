import AppKit
import AVFoundation
import Combine
import Foundation
import SwiftUI

/// What the pill shows besides the session itself.
@MainActor
final class VoiceCallState: ObservableObject {
    /// A call reads Whytap Microphone but Whytap may not use the physical
    /// microphone: the call hears silence until the user allows it.
    @Published var microphoneBlocked = false
}

/// What Whytap does while something reads Whytap Microphone.
struct VoiceCallPlan: Equatable {
    /// Pass the physical microphone through unchanged.
    var relay: Bool
    /// Show the Translate pill under the island.
    var pill: Bool

    /// The relay runs whenever something reads the device and no Voice
    /// session is speaking into it; the pill shows while another app (a
    /// call) reads it, or while a session is on. A Test session plays to
    /// the user's headphones, so for the call it is as if none ran.
    static func make(monitor: WhytapMicrophoneMonitor.State, phase: VoicePhase,
                     microphoneAuthorized: Bool, testing: Bool = false) -> VoiceCallPlan {
        let session = testing ? VoicePhase.idle : phase
        return VoiceCallPlan(
            relay: monitor.installed && monitor.anyReading && !session.speaksIntoCall && microphoneAuthorized,
            pill: monitor.installed && (monitor.callReading || session.isActive)
        )
    }
}

@MainActor
protocol VoiceCallPillPresenting: AnyObject {
    func show()
    func hide()
}

@MainActor
protocol VoiceRelaying: AnyObject {
    func set(running: Bool)
}

extension VoiceRelay: VoiceRelaying {}

/// Whytap Microphone is always usable: without translation it carries the
/// user's own microphone, and a pill under the island turns translation on
/// and off during the call. When the call that a session served stops
/// reading Whytap Microphone, the session stops too.
// WHY: .project-docs/decisions/2026-12-04-voice-always-on-microphone.md
@MainActor
final class VoiceCallCoordinator {
    let model: VoiceTranslationModel
    private let monitor: WhytapMicrophoneMonitor?
    private let relay: VoiceRelaying
    private let pill: VoiceCallPillPresenting
    let callState: VoiceCallState
    private let microphoneStatus: () -> AVAuthorizationStatus
    private let requestMicrophone: () async -> Bool
    private var requestingMicrophone = false
    private let callEndGrace: Duration
    private var state = WhytapMicrophoneMonitor.State()
    private var phase: VoicePhase = .idle
    private var phaseObservation: AnyCancellable?
    /// A call read Whytap Microphone during the current session.
    private var callSeenThisSession = false
    private var callEndTask: Task<Void, Never>?

    /// Another app (a call) reads Whytap Microphone now.
    var callIsOn: Bool { state.installed && state.callReading }
    /// Called when `callIsOn` changes (app-initiated update restarts wait
    /// for the call: quitting would cut the user's voice).
    var callChanged: ((Bool) -> Void)?

    init(model: VoiceTranslationModel,
         monitor: WhytapMicrophoneMonitor? = WhytapMicrophoneMonitor(),
         relay: VoiceRelaying? = nil,
         pill: VoiceCallPillPresenting,
         callState: VoiceCallState? = nil,
         microphoneStatus: @escaping () -> AVAuthorizationStatus = { PermissionsHelper.microphoneStatus() },
         requestMicrophone: @escaping () async -> Bool = { await PermissionsHelper.requestMicrophone() },
         callEndGrace: Duration = .seconds(5)) {
        self.model = model
        self.monitor = monitor
        self.relay = relay ?? VoiceRelay()
        self.pill = pill
        self.callState = callState ?? VoiceCallState()
        self.microphoneStatus = microphoneStatus
        self.requestMicrophone = requestMicrophone
        self.callEndGrace = callEndGrace
        phase = model.phase
    }

    func start() {
        phaseObservation = model.$phase.sink { [weak self] phase in self?.phaseChanged(phase) }
        monitor?.onChange = { [weak self] state in self?.monitorChanged(state) }
        monitor?.start()
    }

    func stop() {
        monitor?.stop()
        phaseObservation = nil
        callEndTask?.cancel()
        relay.set(running: false)
        pill.hide()
    }

    /// Test seam and the monitor's callback.
    func monitorChanged(_ next: WhytapMicrophoneMonitor.State) {
        let wasOn = callIsOn
        state = next
        if callIsOn != wasOn { callChanged?(callIsOn) }
        if phase.isActive && next.callReading && !model.isTesting { callSeenThisSession = true }
        if phase.isActive && callSeenThisSession && !next.anyReading {
            scheduleCallEndStop()
        } else {
            callEndTask?.cancel()
            callEndTask = nil
        }
        apply()
    }

    private func phaseChanged(_ next: VoicePhase) {
        if !phase.isActive && next.isActive { callSeenThisSession = state.callReading && !model.isTesting }
        if !next.isActive {
            callSeenThisSession = false
            callEndTask?.cancel()
            callEndTask = nil
        }
        phase = next
        apply()
    }

    private func apply() {
        let status = microphoneStatus()
        let testing = model.isTesting
        let plan = VoiceCallPlan.make(monitor: state, phase: phase, microphoneAuthorized: status == .authorized,
                                      testing: testing)
        relay.set(running: plan.relay)
        if plan.pill { pill.show() } else { pill.hide() }
        // A call is waiting for the user's voice: ask once, at that moment.
        let wantsRelay = VoiceCallPlan.make(monitor: state, phase: phase, microphoneAuthorized: true,
                                            testing: testing).relay
        if wantsRelay && status == .notDetermined && !requestingMicrophone {
            requestingMicrophone = true
            Task { [weak self] in
                _ = await self?.requestMicrophone()
                self?.requestingMicrophone = false
                self?.apply()
            }
        }
        let blocked = wantsRelay && (status == .denied || status == .restricted)
        if callState.microphoneBlocked != blocked { callState.microphoneBlocked = blocked }
    }

    /// The call hung up: stop translating once it has stayed gone a moment
    /// (call apps reopen the device when switching speakers).
    private func scheduleCallEndStop() {
        guard callEndTask == nil else { return }
        let grace = callEndGrace
        callEndTask = Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard let self, !Task.isCancelled else { return }
            self.callEndTask = nil
            if !self.state.anyReading && self.phase.isActive { self.model.stop() }
        }
    }
}

// MARK: - Pill

/// The Translate pill: a small floating panel just under the island while a
/// call reads Whytap Microphone. It never takes focus from the call.
@MainActor
final class VoiceCallPillController: VoiceCallPillPresenting {
    private let model: VoiceTranslationModel
    private let callState: VoiceCallState
    private let openWindow: () -> Void
    private var panel: NSPanel?

    init(model: VoiceTranslationModel, callState: VoiceCallState, openWindow: @escaping () -> Void) {
        self.model = model
        self.callState = callState
        self.openWindow = openWindow
    }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        place(panel)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 40),
                            styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        let host = NSHostingView(rootView: VoiceCallPillView(model: model, callState: callState, openWindow: openWindow))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        return panel
    }

    /// Centered under the island, on the screen the island lives on.
    // WHY: docs/decisions/2026-07-07-island-display-selection-not-nsscreen-main.md
    private func place(_ panel: NSPanel) {
        let island = IslandFrameLayout.islandFrame(on: IslandScreenResolver.currentDescriptor())
        let size = panel.contentView?.fittingSize ?? panel.frame.size
        let origin = NSPoint(x: island.midX - size.width / 2, y: island.minY - 8 - size.height)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }
}

/// A switch that stays in color when on. The pill never activates Whytap,
/// and AppKit draws a standard switch in an inactive window gray in both
/// states, so on and off looked alike during a call.
struct PillSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                configuration.label
                Capsule()
                    .fill(configuration.isOn ? Color.accentColor : Color.primary.opacity(0.18))
                    .frame(width: 30, height: 18)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).shadow(radius: 0.5).padding(2)
                    }
                    .animation(.easeOut(duration: 0.15), value: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

struct VoiceCallPillView: View {
    @ObservedObject var model: VoiceTranslationModel
    @ObservedObject var callState: VoiceCallState
    let openWindow: () -> Void


    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { model.phase.isActive && !model.isTesting },
                                 set: { $0 ? model.start() : model.stop() })) {
                Text("Translate my voice").font(.callout.weight(.medium))
            }
            .toggleStyle(PillSwitchStyle())
            .disabled(model.phase == .finishing)

            Menu {
                ForEach(VoiceTranslationView.languages, id: \.code) { language in
                    Button(language.displayName) { model.targetCode = language.code }
                }
            } label: {
                Text("→ \(model.targetCode.uppercased())").font(.callout.monospaced())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(model.phase.isActive)
            .help("Language the call hears")

            status
                .font(.callout)
                .lineLimit(1)

            Button(action: openWindow) {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .help("Voice settings")
            .accessibilityLabel("Voice settings")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
        .fixedSize()
    }

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .idle where callState.microphoneBlocked:
            Button("The call hears silence: allow the microphone") { PermissionsHelper.openMicrophoneSettings() }
            .buttonStyle(.borderless)
            .foregroundStyle(.red)
        case .idle:
            Text("The call hears your own voice").foregroundStyle(.secondary)
        case .connecting:
            Text("Connecting…").foregroundStyle(.orange)
        case .live where model.translationPlaying:
            Label("Call hears the translation", systemImage: "speaker.wave.2.fill").foregroundStyle(Color.accentColor)
        case .live:
            Label("Your turn", systemImage: "mic.fill").foregroundStyle(.green)
        case .reconnecting:
            Text("Reconnecting…").foregroundStyle(.orange)
        case .finishing:
            Text("Finishing…").foregroundStyle(.orange)
        case .failed:
            Button("Stopped: see why") { openWindow() }
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
        }
    }
}
