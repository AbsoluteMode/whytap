import AppKit
import AVFoundation
import Combine
import Foundation
import SwiftUI

/// What the island and the hover tile show about Voice.
@MainActor
final class VoiceCallState: ObservableObject {
    /// "Translate my voice" is on: the call that reads Whytap Microphone now
    /// (or the next one) hears the translation until it hangs up.
    @Published var armed = false
    /// Another app (a call) reads Whytap Microphone now.
    @Published var callIsOn = false
    /// A call reads Whytap Microphone but Whytap may not use the physical
    /// microphone: the call hears silence until the user allows it.
    @Published var microphoneBlocked = false
}

/// What Whytap does while something reads Whytap Microphone.
struct VoiceCallPlan: Equatable {
    /// Pass the physical microphone through unchanged.
    var relay: Bool
    /// Start translating: the user turned it on and a call reads the device.
    var translate: Bool

    /// The relay runs whenever something reads the device and no Voice
    /// session is speaking into it. A Test session plays to the user's
    /// headphones, so for the call it is as if none ran; a call waits for the
    /// Test to end before its own session starts. A session that failed
    /// starts again only when the user turns translation on again.
    static func make(monitor: WhytapMicrophoneMonitor.State, phase: VoicePhase,
                     microphoneAuthorized: Bool, testing: Bool = false,
                     armed: Bool = false, failedWhileArmed: Bool = false) -> VoiceCallPlan {
        let session = testing ? VoicePhase.idle : phase
        return VoiceCallPlan(
            relay: monitor.installed && monitor.anyReading && !session.speaksIntoCall && microphoneAuthorized,
            translate: armed && !failedWhileArmed && !testing && !phase.isActive
                && monitor.installed && monitor.callReading
        )
    }
}

/// What the island's right side shows while Voice translates for a call.
struct VoiceIslandIndicator: Equatable {
    enum Activity: Equatable {
        /// Turned on; no call reads Whytap Microphone yet.
        case waitingForCall
        case connecting
        /// The user is quiet, so the provider connection was let go.
        case released
        /// The call hears the user; the provider is listening.
        case listening
        /// The call is hearing the translation.
        case translating
        case failed
        /// A call reads Whytap Microphone but Whytap may not use the
        /// microphone: the call hears silence, translation or not.
        case microphoneBlocked
    }

    var activity: Activity
    /// The language the call hears, as a short code ("EN").
    var targetCode: String

    /// Nil hides it: translation is off, no session serves a call, and the
    /// call can hear the user.
    static func make(armed: Bool, callIsOn: Bool, phase: VoicePhase, testing: Bool,
                     link: VoiceProviderLink, translationPlaying: Bool,
                     targetCode: String, microphoneBlocked: Bool = false) -> VoiceIslandIndicator? {
        let code = targetCode.uppercased()
        if microphoneBlocked && callIsOn { return VoiceIslandIndicator(activity: .microphoneBlocked, targetCode: code) }
        let session = testing ? VoicePhase.idle : phase
        guard armed || session.isActive else { return nil }
        let activity: Activity
        switch session {
        case .failed:
            activity = .failed
        case .idle:
            // A running Test holds the call's session back.
            activity = callIsOn && !testing ? .connecting : .waitingForCall
        case .connecting, .reconnecting:
            activity = .connecting
        case .finishing:
            activity = translationPlaying ? .translating : .listening
        case .live:
            switch link {
            case .released: activity = .released
            case .connecting: activity = .connecting
            case .connected: activity = translationPlaying ? .translating : .listening
            }
        }
        return VoiceIslandIndicator(activity: activity, targetCode: code)
    }
}

@MainActor
protocol VoiceRelaying: AnyObject {
    func set(running: Bool)
}

extension VoiceRelay: VoiceRelaying {}

/// Whytap Microphone is always usable: without translation it carries the
/// user's own microphone. When the user turns translation on (the hover tile
/// or Settings), the call that reads Whytap Microphone hears the translation;
/// when that call hangs up, translation turns itself off.
// WHY: .project-docs/decisions/2026-12-04-voice-always-on-microphone.md
@MainActor
final class VoiceCallCoordinator {
    let model: VoiceTranslationModel
    private let monitor: WhytapMicrophoneMonitor?
    private let relay: VoiceRelaying
    let callState: VoiceCallState
    private let microphoneStatus: () -> AVAuthorizationStatus
    private let requestMicrophone: () async -> Bool
    private var requestingMicrophone = false
    private let callEndGrace: Duration
    private var state = WhytapMicrophoneMonitor.State()
    private var phase: VoicePhase = .idle
    private var phaseObservation: AnyCancellable?
    private var testingObservation: AnyCancellable?
    private var indicatorObservation: AnyCancellable?
    /// A call read Whytap Microphone while translation was on.
    private var callSeenWhileArmed = false
    /// The session for the call failed: it starts again only on a new toggle.
    private var failedWhileArmed = false
    private var callEndTask: Task<Void, Never>?
    private var indicator: VoiceIslandIndicator?

    /// Another app (a call) reads Whytap Microphone now.
    var callIsOn: Bool { state.installed && state.callReading }
    /// Called when `callIsOn` changes (app-initiated update restarts wait
    /// for the call: quitting would cut the user's voice).
    var callChanged: ((Bool) -> Void)?
    /// Called when what the island shows changes.
    var indicatorChanged: ((VoiceIslandIndicator?) -> Void)?

    init(model: VoiceTranslationModel,
         monitor: WhytapMicrophoneMonitor? = WhytapMicrophoneMonitor(),
         relay: VoiceRelaying? = nil,
         callState: VoiceCallState? = nil,
         microphoneStatus: @escaping () -> AVAuthorizationStatus = { PermissionsHelper.microphoneStatus() },
         requestMicrophone: @escaping () async -> Bool = { await PermissionsHelper.requestMicrophone() },
         callEndGrace: Duration = .seconds(5)) {
        self.model = model
        self.monitor = monitor
        self.relay = relay ?? VoiceRelay()
        self.callState = callState ?? VoiceCallState()
        self.microphoneStatus = microphoneStatus
        self.requestMicrophone = requestMicrophone
        self.callEndGrace = callEndGrace
        phase = model.phase
    }

    func start() {
        phaseObservation = model.$phase.sink { [weak self] phase in self?.phaseChanged(phase) }
        // A Test's end clears `isTesting` after its phase: the call's
        // session may start only then.
        testingObservation = model.$isTesting.dropFirst().sink { [weak self] _ in self?.scheduleStart() }
        // Published values change after `objectWillChange`; read them on the
        // next pass of the run loop.
        indicatorObservation = model.objectWillChange.merge(with: callState.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshIndicator() }
        monitor?.onChange = { [weak self] state in self?.monitorChanged(state) }
        monitor?.start()
    }

    func stop() {
        monitor?.stop()
        phaseObservation = nil
        testingObservation = nil
        indicatorObservation = nil
        callEndTask?.cancel()
        relay.set(running: false)
    }

    /// "Translate my voice" from the hover tile or Settings.
    func setTranslating(_ on: Bool) {
        if on {
            failedWhileArmed = false
            callSeenWhileArmed = callIsOn
            callState.armed = true
            // The call's session starts once the Test has ended.
            if model.isTesting { model.stop() }
        } else {
            callState.armed = false
            callSeenWhileArmed = false
            if phase.isActive && !model.isTesting { model.stop() }
        }
        apply()
        refreshIndicator()
    }

    /// Test seam and the monitor's callback.
    func monitorChanged(_ next: WhytapMicrophoneMonitor.State) {
        let wasOn = callIsOn
        state = next
        if callIsOn != wasOn {
            callState.callIsOn = callIsOn
            callChanged?(callIsOn)
        }
        if callState.armed && next.callReading { callSeenWhileArmed = true }
        if callState.armed && callSeenWhileArmed && !next.anyReading {
            scheduleCallEnd()
        } else {
            callEndTask?.cancel()
            callEndTask = nil
        }
        apply()
        refreshIndicator()
    }

    private func phaseChanged(_ next: VoicePhase) {
        if next == .failed && callState.armed && !model.isTesting { failedWhileArmed = true }
        phase = next
        apply()
    }

    private func plan(microphoneAuthorized: Bool) -> VoiceCallPlan {
        VoiceCallPlan.make(monitor: state, phase: phase, microphoneAuthorized: microphoneAuthorized,
                           testing: model.isTesting, armed: callState.armed, failedWhileArmed: failedWhileArmed)
    }

    private func apply() {
        let status = microphoneStatus()
        let testing = model.isTesting
        let plan = plan(microphoneAuthorized: status == .authorized)
        relay.set(running: plan.relay)
        if callState.armed { scheduleStart() }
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

    /// Starts the call's session if the plan says so. `apply` runs inside
    /// the model's own change notifications, where a start would be
    /// overwritten by the value being stored, so it is checked a moment later.
    private func scheduleStart() {
        Task { [weak self] in
            guard let self, self.plan(microphoneAuthorized: true).translate else { return }
            self.model.start()
        }
    }

    private func refreshIndicator() {
        let next = VoiceIslandIndicator.make(
            armed: callState.armed, callIsOn: callIsOn, phase: model.phase, testing: model.isTesting,
            link: model.link, translationPlaying: model.translationPlaying, targetCode: model.targetCode,
            microphoneBlocked: callState.microphoneBlocked
        )
        guard next != indicator else { return }
        indicator = next
        indicatorChanged?(next)
    }

    /// The call hung up: once it has stayed gone a moment (call apps reopen
    /// the device when switching speakers), stop translating and turn
    /// translation off.
    private func scheduleCallEnd() {
        guard callEndTask == nil else { return }
        let grace = callEndGrace
        callEndTask = Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard let self, !Task.isCancelled else { return }
            self.callEndTask = nil
            guard !self.state.anyReading else { return }
            self.callState.armed = false
            self.callSeenWhileArmed = false
            self.failedWhileArmed = false
            if self.phase.isActive && !self.model.isTesting { self.model.stop() }
            self.apply()
            self.refreshIndicator()
        }
    }
}
