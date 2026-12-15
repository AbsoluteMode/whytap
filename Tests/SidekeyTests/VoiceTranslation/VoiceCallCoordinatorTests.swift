import AppKit
import AVFoundation
import CoreAudio
import SwiftUI
import XCTest
@testable import Sidekey

/// Whytap Microphone always usable: the relay, "Translate my voice" for the
/// call, the island's indicator, and translation ending with the call. No
/// devices, windows or network.
@MainActor
final class VoiceCallCoordinatorTests: XCTestCase {
    typealias State = WhytapMicrophoneMonitor.State
    typealias Activity = VoiceIslandIndicator.Activity

    final class FakeRelay: VoiceRelaying {
        var running = false
        var changes = 0
        func set(running: Bool) {
            if running != self.running { changes += 1 }
            self.running = running
        }
    }

    final class FakeSession: SpeechToSpeechSession, @unchecked Sendable {
        let events: AsyncStream<SpeechToSpeechEvent>
        private let continuation: AsyncStream<SpeechToSpeechEvent>.Continuation
        var inputSampleRate: Int { 16_000 }
        init() { (events, continuation) = AsyncStream.makeStream(of: SpeechToSpeechEvent.self) }
        func emit(_ event: SpeechToSpeechEvent) { continuation.yield(event) }
        func sendAudio(_ pcm: Data) async {}
        func endInput() async { continuation.yield(.closed); continuation.finish() }
        func close() async { continuation.yield(.closed); continuation.finish() }
    }

    final class SilentAudio: VoiceAudioIOing, @unchecked Sendable {
        private(set) var mix: VoiceMixCore?
        var onConfigurationChange: (@Sendable () -> Void)?
        func start(input: AudioDeviceID, output: AudioDeviceID, providerRate: Double,
                   onProviderAudio: (@Sendable (Data) -> Void)?) throws -> VoiceMixCore {
            let mix = VoiceMixCore(sampleRate: 1_000)
            self.mix = mix
            return mix
        }
        func playTranslation(_ pcm: Data, sampleRate: Int) {}
        func stopMicrophone() {}
        func stop() {}
    }

    private var defaults: UserDefaults!
    private var suite = ""
    private var opens = 0
    private var openFails = false
    private var sessions: [FakeSession] = []

    override func setUp() {
        suite = "voice-call-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        opens = 0
        openFails = false
        sessions = []
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeModel() -> VoiceTranslationModel {
        var environment = VoiceEnvironment(
            devices: { (1, 2) },
            checkKey: {},
            microphoneAllowed: { true },
            openSession: { [unowned self] _, _ in
                self.opens += 1
                if self.openFails { throw SpeechTranslationFailure.busy }
                let session = FakeSession()
                self.sessions.append(session)
                return session
            },
            makeAudio: { SilentAudio() }
        )
        environment.playoutLimit = .milliseconds(20)
        environment.playingPoll = .milliseconds(10)
        environment.testOutput = { 3 }
        return VoiceTranslationModel(defaults: defaults, environment: environment)
    }

    private func makeCoordinator(_ model: VoiceTranslationModel, relay: FakeRelay? = nil,
                                 grace: Duration = .milliseconds(30)) -> VoiceCallCoordinator {
        VoiceCallCoordinator(model: model, monitor: nil, relay: relay ?? FakeRelay(),
                             microphoneStatus: { .authorized }, callEndGrace: grace)
    }

    private let call = State(installed: true, anyReading: true, callReading: true)
    private let noCall = State(installed: true, anyReading: false, callReading: false)

    private func waitUntil(_ timeout: TimeInterval = 2, _ condition: () -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out", file: file, line: line); return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: Drawing

    /// The island's Voice slot in each state, the meeting recording with
    /// Voice on, and Voice's Settings screen draw offscreen at a usable size.
    /// With WHYTAP_VOICE_RENDER_DIR set the images are written there for
    /// review (no window is shown).
    func testTheIslandSlotsAndTheSettingsScreenDraw() async throws {
        let output = ProcessInfo.processInfo.environment["WHYTAP_VOICE_RENDER_DIR"]
        func draw<V: View>(_ view: V, _ name: String, minWidth: CGFloat = 60, appearances: [String] = ["dark", "light"],
                           width: CGFloat? = nil) throws {
            for suffix in appearances {
                let appearance: NSAppearance.Name = suffix == "dark" ? .darkAqua : .aqua
                let host = NSHostingView(rootView: view)
                host.appearance = NSAppearance(named: appearance)
                var size = host.fittingSize
                if let width { size.width = width; host.frame = NSRect(origin: .zero, size: size); size = host.fittingSize; size.width = width }
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                XCTAssertGreaterThan(host.bounds.width, minWidth, name)
                XCTAssertGreaterThan(host.bounds.height, 20, name)
                guard let output else { continue }
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png: Data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("\(name)-\(suffix).png"))
            }
        }
        let speech = (0..<12).map { 0.2 + 0.7 * abs(sin(Double($0) * 0.9)) }
        func island<V: View>(_ slot: V) -> some View {
            HStack(spacing: 0) {
                Spacer().frame(width: 120)
                slot.frame(width: IslandFrameLayout.rightSideWidth, height: 32)
            }
            .padding(.horizontal, 10)
            .background(Capsule().fill(.black))
            .padding(10)
        }
        for activity in [Activity.waitingForCall, .connecting, .released, .listening, .translating, .failed] {
            let snapshot = IslandVoiceSnapshot(indicator: VoiceIslandIndicator(activity: activity, targetCode: "EN"),
                                               levels: activity == .listening ? speech : [])
            try draw(island(IslandVoiceTranslationSlotView(snapshot: snapshot)), "island-voice-\(activity)",
                     appearances: ["dark"])
        }
        for voice in [nil, Activity.listening, .translating] {
            let meeting = IslandMeetingRecordingSnapshot(duration: 754, levels: speech, isPaused: false, voice: voice)
            try draw(island(IslandMeetingRecordingSlotView(snapshot: meeting, onStop: {})),
                     "island-meeting-\(voice.map { "\($0)" } ?? "plain")", appearances: ["dark"])
        }
        let hub = VoiceTranslationHub(model: makeModel(), missing: { nil })
        try draw(VoiceFeatureSettings(hub: hub, openKeys: {}).padding(20).frame(width: 620)
                    .background(MacSettingsTheme.bgContent), "settings-voice", minWidth: 400)
    }

    // MARK: Plan

    func testThePlanPassesTheMicrophoneThroughUntilASessionSpeaks() {
        XCTAssertTrue(VoiceCallPlan.make(monitor: call, phase: .idle, microphoneAuthorized: true).relay)
        // Connecting: the call keeps hearing the user until translation is live.
        XCTAssertTrue(VoiceCallPlan.make(monitor: call, phase: .connecting, microphoneAuthorized: true).relay)
        for phase in [VoicePhase.live, .reconnecting, .finishing] {
            XCTAssertFalse(VoiceCallPlan.make(monitor: call, phase: phase, microphoneAuthorized: true).relay, "\(phase)")
        }
        XCTAssertTrue(VoiceCallPlan.make(monitor: call, phase: .failed, microphoneAuthorized: true).relay)
    }

    func testThePlanKeepsTheMicrophoneClosedWithoutAReaderOrPermission() {
        XCTAssertEqual(VoiceCallPlan.make(monitor: noCall, phase: .idle, microphoneAuthorized: true),
                       VoiceCallPlan(relay: false, translate: false))
        XCTAssertFalse(VoiceCallPlan.make(monitor: call, phase: .idle, microphoneAuthorized: false).relay)
        XCTAssertFalse(VoiceCallPlan.make(monitor: State(), phase: .idle, microphoneAuthorized: true).relay)
    }

    func testThePlanTranslatesOnlyACallTheUserTurnedItOnFor() {
        func translate(_ monitor: State, _ phase: VoicePhase = .idle, testing: Bool = false, armed: Bool = true,
                       failed: Bool = false) -> Bool {
            VoiceCallPlan.make(monitor: monitor, phase: phase, microphoneAuthorized: true, testing: testing,
                               armed: armed, failedWhileArmed: failed).translate
        }
        XCTAssertTrue(translate(call))
        XCTAssertFalse(translate(call, armed: false), "off by default")
        XCTAssertFalse(translate(noCall), "waits for a call")
        XCTAssertFalse(translate(State(installed: true, anyReading: true, callReading: false)),
                       "Whytap's own Drop reading the device is not a call")
        XCTAssertFalse(translate(call, testing: true), "the Test ends first")
        XCTAssertFalse(translate(call, .live), "already translating")
        XCTAssertFalse(translate(call, .failed, failed: true), "a failure waits for the user")
    }

    /// A Test plays to the user's headphones: for a call it is as if no
    /// session ran, so the call keeps the relay.
    func testATestLeavesTheCallToTheRelay() {
        XCTAssertTrue(VoiceCallPlan.make(monitor: call, phase: .live, microphoneAuthorized: true, testing: true).relay)
    }

    // MARK: Indicator

    func testTheIndicatorFollowsTheSession() {
        func activity(armed: Bool = true, call: Bool = true, _ phase: VoicePhase, testing: Bool = false,
                      link: VoiceProviderLink = .connected, playing: Bool = false) -> Activity? {
            VoiceIslandIndicator.make(armed: armed, callIsOn: call, phase: phase, testing: testing, link: link,
                                      translationPlaying: playing, targetCode: "en")?.activity
        }
        XCTAssertNil(activity(armed: false, .idle), "off: nothing in the island")
        XCTAssertNil(activity(armed: false, .live, testing: true), "a Test is not shown in the island")
        XCTAssertEqual(activity(call: false, .idle), .waitingForCall)
        XCTAssertEqual(activity(.idle), .connecting)
        XCTAssertEqual(activity(.connecting), .connecting)
        XCTAssertEqual(activity(.live), .listening)
        XCTAssertEqual(activity(.live, playing: true), .translating)
        XCTAssertEqual(activity(.live, link: .released), .released)
        XCTAssertEqual(activity(.live, link: .connecting), .connecting)
        XCTAssertEqual(activity(.reconnecting), .connecting)
        XCTAssertEqual(activity(.failed), .failed)
        XCTAssertEqual(activity(.idle, testing: true), .waitingForCall, "a Test holds the call's session back")
        XCTAssertEqual(VoiceIslandIndicator.make(armed: false, callIsOn: true, phase: .idle, testing: false,
                                                 link: .connected, translationPlaying: false, targetCode: "en",
                                                 microphoneBlocked: true)?.activity, .microphoneBlocked,
                       "a call that hears silence is shown even with translation off")
        XCTAssertNil(VoiceIslandIndicator.make(armed: false, callIsOn: false, phase: .idle, testing: false,
                                               link: .connected, translationPlaying: false, targetCode: "en",
                                               microphoneBlocked: true))
        XCTAssertEqual(VoiceIslandIndicator.make(armed: true, callIsOn: true, phase: .live, testing: false,
                                                 link: .connected, translationPlaying: false,
                                                 targetCode: "de")?.targetCode, "DE")
    }

    func testTheToolShowsOnOffAndTheLanguage() {
        func status(_ indicator: VoiceIslandIndicator?) -> String? {
            HoverToolPresentation.resolve(tool: .voiceTranslation, mode: .fast, inputLanguage: nil, outputLanguage: nil,
                                          meetingRecordingActive: false, voiceTranslation: indicator).status
        }
        XCTAssertEqual(status(nil), "Off")
        XCTAssertEqual(status(VoiceIslandIndicator(activity: .listening, targetCode: "EN")), "On · EN")
        XCTAssertEqual(status(VoiceIslandIndicator(activity: .failed, targetCode: "EN")), "Stopped")
        XCTAssertEqual(HoverSlotRouter.effect(for: .voiceTranslation), .toggleVoiceTranslation)
    }

    /// Voice yields to the agent and the meeting layers; a recording shows
    /// Voice in its own waveform.
    func testVoiceSitsBelowTheMeetingLayers() {
        func shows(countdown: Bool = false, recording: Bool = false, importing: Bool = false, agent: Bool = false) -> Bool {
            IslandRightBandPriority.showsVoiceTranslation(voiceNonNil: true, showsMeetingCountdown: countdown,
                                                          showsMeetingRecording: recording,
                                                          showsMeetingImport: importing, agentFlowActive: agent)
        }
        XCTAssertTrue(shows())
        XCTAssertFalse(shows(countdown: true))
        XCTAssertFalse(shows(recording: true))
        XCTAssertFalse(shows(importing: true))
        XCTAssertFalse(shows(agent: true))
        XCTAssertFalse(IslandRightBandPriority.showsVoiceTranslation(
            voiceNonNil: false, showsMeetingCountdown: false, showsMeetingRecording: false, showsMeetingImport: false))
    }

    // MARK: Coordinator

    func testTurningTranslationOnDuringACallTranslatesUntilTurnedOff() async {
        let model = makeModel()
        let relay = FakeRelay()
        let coordinator = makeCoordinator(model, relay: relay)
        var shown: [Activity?] = []
        coordinator.indicatorChanged = { shown.append($0?.activity) }
        coordinator.start()
        coordinator.monitorChanged(call)
        XCTAssertTrue(relay.running)
        XCTAssertTrue(coordinator.callState.callIsOn)

        coordinator.setTranslating(true)
        await waitUntil { model.phase == .live }
        XCTAssertFalse(relay.running, "the session's own audio replaces the relay")
        await waitUntil { shown.last == .listening }

        coordinator.setTranslating(false)
        await waitUntil { !model.phase.isActive }
        XCTAssertTrue(relay.running, "back to the user's own voice")
        XCTAssertFalse(coordinator.callState.armed)
        await waitUntil { shown.last == .some(nil) }
        coordinator.stop()
    }

    func testTranslationTurnedOnBeforeTheCallWaitsForIt() async {
        let model = makeModel()
        let coordinator = makeCoordinator(model)
        var shown: [Activity?] = []
        coordinator.indicatorChanged = { shown.append($0?.activity) }
        coordinator.start()
        coordinator.setTranslating(true)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.phase, .idle, "nobody to hear it yet")
        XCTAssertEqual(opens, 0)
        XCTAssertEqual(shown.last, .waitingForCall)
        coordinator.monitorChanged(call)
        await waitUntil { model.phase == .live }
        model.cancel()
        coordinator.stop()
    }

    func testHangingUpStopsTranslationAndTurnsItOff() async {
        let model = makeModel()
        let coordinator = makeCoordinator(model)
        var shown: [Activity?] = []
        coordinator.indicatorChanged = { shown.append($0?.activity) }
        coordinator.start()
        coordinator.monitorChanged(call)
        coordinator.setTranslating(true)
        await waitUntil { model.phase == .live }
        coordinator.monitorChanged(noCall)
        await waitUntil { !model.phase.isActive }
        XCTAssertFalse(coordinator.callState.armed, "the next call starts untranslated")
        await waitUntil { shown.last == .some(nil) }
        coordinator.monitorChanged(call)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.phase, .idle)
        coordinator.stop()
    }

    func testACallThatComesBackWithinTheGraceKeepsTranslating() async {
        let model = makeModel()
        let coordinator = makeCoordinator(model, grace: .milliseconds(80))
        coordinator.start()
        coordinator.monitorChanged(call)
        coordinator.setTranslating(true)
        await waitUntil { model.phase == .live }
        coordinator.monitorChanged(noCall)
        coordinator.monitorChanged(call)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(model.phase, .live)
        XCTAssertTrue(coordinator.callState.armed)
        model.cancel()
        coordinator.stop()
    }

    func testAFailedSessionWaitsForTheUserToTurnItOnAgain() async {
        let model = makeModel()
        let coordinator = makeCoordinator(model)
        var shown: [Activity?] = []
        coordinator.indicatorChanged = { shown.append($0?.activity) }
        openFails = true
        coordinator.start()
        coordinator.monitorChanged(call)
        coordinator.setTranslating(true)
        await waitUntil { model.phase == .failed }
        await waitUntil { shown.last == .failed }
        coordinator.monitorChanged(call)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(opens, 1, "no retry loop")
        openFails = false
        coordinator.setTranslating(true)
        await waitUntil { model.phase == .live }
        XCTAssertEqual(opens, 2)
        model.cancel()
        coordinator.stop()
    }

    func testHangingUpDoesNotStopATest() async {
        let model = makeModel()
        let relay = FakeRelay()
        let coordinator = makeCoordinator(model, relay: relay, grace: .milliseconds(20))
        coordinator.start()
        coordinator.monitorChanged(call)
        model.test()
        await waitUntil { model.phase == .live }
        XCTAssertTrue(relay.running)
        coordinator.monitorChanged(noCall)
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(model.phase, .live)
        model.cancel()
        coordinator.stop()
    }

    func testTurningTranslationOnEndsATestFirst() async {
        let model = makeModel()
        let coordinator = makeCoordinator(model)
        coordinator.start()
        coordinator.monitorChanged(call)
        model.test()
        await waitUntil { model.phase == .live && model.isTesting }
        coordinator.setTranslating(true)
        await waitUntil { model.phase == .live && !model.isTesting }
        XCTAssertEqual(opens, 2)
        model.cancel()
        coordinator.stop()
    }

    // MARK: Microphone access

    func testACallAsksForTheMicrophoneOnceThenRelays() async {
        var status = AVAuthorizationStatus.notDetermined
        var requests = 0
        let relay = FakeRelay()
        let coordinator = VoiceCallCoordinator(model: makeModel(), monitor: nil, relay: relay,
                                               microphoneStatus: { status },
                                               requestMicrophone: { requests += 1; status = .authorized; return true })
        coordinator.start()
        coordinator.monitorChanged(call)
        coordinator.monitorChanged(call)
        await waitUntil { relay.running }
        XCTAssertEqual(requests, 1)
        XCTAssertFalse(coordinator.callState.microphoneBlocked)
        coordinator.stop()
    }

    func testADeniedMicrophoneShowsInTheIsland() async {
        let coordinator = VoiceCallCoordinator(model: makeModel(), monitor: nil, relay: FakeRelay(),
                                               microphoneStatus: { .denied })
        var shown: [Activity?] = []
        coordinator.indicatorChanged = { shown.append($0?.activity) }
        coordinator.start()
        coordinator.monitorChanged(call)
        await waitUntil { shown.last == .microphoneBlocked }
        coordinator.monitorChanged(noCall)
        await waitUntil { shown.last == .some(nil) }
        coordinator.stop()
    }

    func testADeniedMicrophoneShowsTheHintAndNeverRelays() {
        var requests = 0
        let relay = FakeRelay()
        let coordinator = VoiceCallCoordinator(model: makeModel(), monitor: nil, relay: relay,
                                               microphoneStatus: { .denied },
                                               requestMicrophone: { requests += 1; return false })
        coordinator.start()
        coordinator.monitorChanged(call)
        XCTAssertTrue(coordinator.callState.microphoneBlocked)
        XCTAssertFalse(relay.running)
        XCTAssertEqual(requests, 0, "macOS never asks twice; Settings explains")
        coordinator.monitorChanged(noCall)
        XCTAssertFalse(coordinator.callState.microphoneBlocked)
        coordinator.stop()
    }

    func testCallChangesAreReported() {
        let coordinator = makeCoordinator(makeModel())
        var reported: [Bool] = []
        coordinator.callChanged = { reported.append($0) }
        coordinator.start()
        coordinator.monitorChanged(State(installed: true, anyReading: true, callReading: false))
        coordinator.monitorChanged(call)
        coordinator.monitorChanged(call)
        coordinator.monitorChanged(noCall)
        XCTAssertEqual(reported, [true, false])
        coordinator.stop()
    }

    // MARK: Hub

    func testTheHubSaysWhatIsMissingAndStaysOff() async {
        let model = makeModel()
        let hub = VoiceTranslationHub(model: model, missing: { .microphone })
        hub.startCalls(makeCoordinator(model))
        let missing = await hub.setTranslating(true)
        XCTAssertEqual(missing, .microphone)
        XCTAssertEqual(hub.missing, .microphone, "Voice's screen says why, also after the island's tool")
        XCTAssertFalse(hub.translating)
        await hub.setTranslating(false)
        XCTAssertNil(hub.missing)
        hub.stopCalls()
    }

    // MARK: Relay

    final class RecordingAudio: VoiceAudioIOing, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var mix: VoiceMixCore?
        var onConfigurationChange: (@Sendable () -> Void)?
        private var _starts = 0, _stops = 0
        var starts: Int { lock.withLock { _starts } }
        var stops: Int { lock.withLock { _stops } }
        func start(input: AudioDeviceID, output: AudioDeviceID, providerRate: Double,
                   onProviderAudio: (@Sendable (Data) -> Void)?) throws -> VoiceMixCore {
            let mix = VoiceMixCore(sampleRate: 1_000)
            lock.withLock { _starts += 1; self.mix = mix }
            return mix
        }
        func playTranslation(_ pcm: Data, sampleRate: Int) {}
        func stopMicrophone() {}
        func stop() { lock.withLock { _stops += 1 } }
    }

    func testTheRelayPassesTheMicrophoneAtFullLevelAndStops() async {
        let audio = RecordingAudio()
        let relay = VoiceRelay(devices: { (1, 2) }, makeAudio: { audio })
        relay.set(running: true)
        await waitUntil { relay.isRunning }
        XCTAssertEqual(audio.starts, 1)
        // Full level: a sample pushed as the original comes out unchanged.
        let sample: [Float] = [0.25]
        sample.withUnsafeBufferPointer { audio.mix?.pushOriginal($0) }
        var out: Float = 0
        audio.mix?.render(into: &out, frames: 1)
        XCTAssertEqual(out, 0.25, accuracy: 0.0001)
        relay.set(running: false)
        await waitUntil { audio.stops == 1 }
        XCTAssertFalse(relay.isRunning)
    }

    func testTheRelayStaysOffWithoutDevices() async {
        let audio = RecordingAudio()
        let relay = VoiceRelay(devices: { (nil, 2) }, makeAudio: { audio })
        relay.set(running: true)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(relay.isRunning)
        XCTAssertEqual(audio.starts, 0)
        relay.set(running: false)
    }

    /// A start that found no microphone (the HAL was still moving devices)
    /// is retried, so the call does not stay silent.
    func testAFailedRelayStartIsRetried() async {
        final class Found: @unchecked Sendable {
            private let lock = NSLock()
            private var calls = 0
            func next() -> (input: AudioDeviceID?, output: AudioDeviceID?) {
                lock.withLock { calls += 1; return calls == 1 ? (nil, 2) : (1, 2) }
            }
        }
        let found = Found()
        let audio = RecordingAudio()
        let relay = VoiceRelay(devices: { found.next() }, makeAudio: { audio }, retryDelay: .milliseconds(20))
        relay.set(running: true)
        await waitUntil { relay.isRunning }
        XCTAssertEqual(audio.starts, 1)
        relay.set(running: false)
    }

    func testAStopBeforeTheStartFinishesLeavesNothingRunning() async {
        let audio = RecordingAudio()
        let relay = VoiceRelay(devices: { usleep(50_000); return (1, 2) }, makeAudio: { audio })
        relay.set(running: true)
        relay.set(running: false)
        await waitUntil { audio.stops >= 1 }
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(relay.isRunning)
    }
}
