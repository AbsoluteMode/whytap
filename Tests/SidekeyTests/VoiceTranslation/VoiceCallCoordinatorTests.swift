import AppKit
import AVFoundation
import CoreAudio
import SwiftUI
import XCTest
@testable import Sidekey

/// Whytap Microphone always usable: the relay, the Translate pill, and the
/// session ending with the call. No devices, windows or network.
@MainActor
final class VoiceCallCoordinatorTests: XCTestCase {
    typealias State = WhytapMicrophoneMonitor.State

    final class FakeRelay: VoiceRelaying {
        var running = false
        var changes = 0
        func set(running: Bool) {
            if running != self.running { changes += 1 }
            self.running = running
        }
    }

    final class FakePill: VoiceCallPillPresenting {
        var shown = false
        func show() { shown = true }
        func hide() { shown = false }
    }

    final class FakeSession: SpeechToSpeechSession, @unchecked Sendable {
        let events: AsyncStream<SpeechToSpeechEvent>
        private let continuation: AsyncStream<SpeechToSpeechEvent>.Continuation
        var inputSampleRate: Int { 16_000 }
        init() { (events, continuation) = AsyncStream.makeStream(of: SpeechToSpeechEvent.self) }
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

    override func setUp() {
        suite = "voice-call-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeModel() -> VoiceTranslationModel {
        var environment = VoiceEnvironment(
            devices: { (1, 2) },
            checkKey: {},
            microphoneAllowed: { true },
            openSession: { _, _ in FakeSession() },
            makeAudio: { SilentAudio() }
        )
        environment.playoutLimit = .milliseconds(20)
        environment.playingPoll = .milliseconds(10)
        environment.testOutput = { 3 }
        return VoiceTranslationModel(defaults: defaults, environment: environment)
    }

    private func waitUntil(_ timeout: TimeInterval = 2, _ condition: () -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out", file: file, line: line); return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: Drawing

    /// The meeting nudge with Translate and the pill in its states draw
    /// offscreen at a usable size. With WHYTAP_VOICE_RENDER_DIR set the
    /// images are written there for review (no window is shown).
    func testTheNudgeAndThePillDraw() async throws {
        let output = ProcessInfo.processInfo.environment["WHYTAP_VOICE_RENDER_DIR"]
        func draw<V: View>(_ view: V, _ name: String) throws {
            for (suffix, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                let host = NSHostingView(rootView: view.padding(12))
                host.appearance = NSAppearance(named: appearance)
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                host.layoutSubtreeIfNeeded()
                XCTAssertGreaterThan(host.bounds.width, 100, name)
                XCTAssertGreaterThan(host.bounds.height, 20, name)
                guard let output else { continue }
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png: Data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("\(name)-\(suffix).png"))
            }
        }
        try draw(MeetingNudgeView(duration: 60, showsTranslate: true) { _ in }, "nudge-translate")
        let model = makeModel()
        let callState = VoiceCallState()
        let pill = VoiceCallPillView(model: model, callState: callState) {}
        try draw(pill, "pill-off")
        callState.microphoneBlocked = true
        try draw(pill, "pill-blocked")
        callState.microphoneBlocked = false
        model.start()
        await waitUntil { model.phase == .live }
        try draw(pill, "pill-on")
        model.cancel()
    }

    // MARK: Plan

    func testThePlanPassesTheMicrophoneThroughUntilASessionSpeaks() {
        let reading = State(installed: true, anyReading: true, callReading: true)
        XCTAssertEqual(VoiceCallPlan.make(monitor: reading, phase: .idle, microphoneAuthorized: true),
                       VoiceCallPlan(relay: true, pill: true))
        // Connecting: the call keeps hearing the user until translation is live.
        XCTAssertEqual(VoiceCallPlan.make(monitor: reading, phase: .connecting, microphoneAuthorized: true),
                       VoiceCallPlan(relay: true, pill: true))
        for phase in [VoicePhase.live, .reconnecting, .finishing] {
            XCTAssertEqual(VoiceCallPlan.make(monitor: reading, phase: phase, microphoneAuthorized: true),
                           VoiceCallPlan(relay: false, pill: true), "\(phase)")
        }
        XCTAssertEqual(VoiceCallPlan.make(monitor: reading, phase: .failed, microphoneAuthorized: true),
                       VoiceCallPlan(relay: true, pill: true))
    }

    func testThePlanKeepsTheMicrophoneClosedWithoutAReaderOrPermission() {
        let idle = State(installed: true, anyReading: false, callReading: false)
        XCTAssertEqual(VoiceCallPlan.make(monitor: idle, phase: .idle, microphoneAuthorized: true),
                       VoiceCallPlan(relay: false, pill: false))
        let reading = State(installed: true, anyReading: true, callReading: true)
        XCTAssertFalse(VoiceCallPlan.make(monitor: reading, phase: .idle, microphoneAuthorized: false).relay)
        XCTAssertFalse(VoiceCallPlan.make(monitor: State(), phase: .idle, microphoneAuthorized: true).relay)
    }

    /// Whytap's own Drop reading Whytap Microphone (it is the system input)
    /// gets the relay but no pill.
    func testWhytapsOwnReadingGetsTheRelayButNoPill() {
        let own = State(installed: true, anyReading: true, callReading: false)
        XCTAssertEqual(VoiceCallPlan.make(monitor: own, phase: .idle, microphoneAuthorized: true),
                       VoiceCallPlan(relay: true, pill: false))
        // A session started from the window still shows the pill.
        XCTAssertTrue(VoiceCallPlan.make(monitor: State(installed: true), phase: .live,
                                         microphoneAuthorized: true).pill)
    }

    // MARK: Coordinator

    func testACallShowsThePillAndRelaysUntilTranslationIsLive() async {
        let model = makeModel()
        let relay = FakeRelay(), pill = FakePill()
        let coordinator = VoiceCallCoordinator(model: model, monitor: nil, relay: relay, pill: pill,
                                               microphoneStatus: { .authorized })
        coordinator.start()
        XCTAssertFalse(pill.shown)
        coordinator.monitorChanged(State(installed: true, anyReading: true, callReading: true))
        XCTAssertTrue(pill.shown)
        XCTAssertTrue(relay.running)
        XCTAssertTrue(coordinator.callIsOn)

        model.start()
        await waitUntil { model.phase == .live }
        XCTAssertFalse(relay.running, "the session's own audio replaces the relay")
        model.stop()
        await waitUntil { !model.phase.isActive }
        XCTAssertTrue(relay.running, "back to the user's own voice")

        coordinator.monitorChanged(State(installed: true, anyReading: false, callReading: false))
        XCTAssertFalse(pill.shown)
        XCTAssertFalse(relay.running)
        coordinator.stop()
    }

    /// A Test plays to the user's headphones: for a call it is as if no
    /// session ran, so the call keeps the relay and the pill stays away.
    func testATestLeavesTheCallToTheRelay() {
        let reading = State(installed: true, anyReading: true, callReading: false)
        XCTAssertEqual(VoiceCallPlan.make(monitor: reading, phase: .live, microphoneAuthorized: true, testing: true),
                       VoiceCallPlan(relay: true, pill: false))
        let call = State(installed: true, anyReading: true, callReading: true)
        XCTAssertEqual(VoiceCallPlan.make(monitor: call, phase: .live, microphoneAuthorized: true, testing: true),
                       VoiceCallPlan(relay: true, pill: true))
    }

    func testHangingUpDoesNotStopATest() async {
        let model = makeModel()
        let relay = FakeRelay()
        let coordinator = VoiceCallCoordinator(model: model, monitor: nil, relay: relay, pill: FakePill(),
                                               microphoneStatus: { .authorized }, callEndGrace: .milliseconds(20))
        coordinator.start()
        coordinator.monitorChanged(State(installed: true, anyReading: true, callReading: true))
        model.test()
        await waitUntil { model.phase == .live }
        XCTAssertTrue(relay.running)
        coordinator.monitorChanged(State(installed: true, anyReading: false, callReading: false))
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(model.phase, .live)
        model.cancel()
        coordinator.stop()
    }

    func testHangingUpStopsTheSessionAfterTheGrace() async {
        let model = makeModel()
        let coordinator = VoiceCallCoordinator(model: model, monitor: nil, relay: FakeRelay(), pill: FakePill(),
                                               microphoneStatus: { .authorized }, callEndGrace: .milliseconds(30))
        coordinator.start()
        coordinator.monitorChanged(State(installed: true, anyReading: true, callReading: true))
        model.start()
        await waitUntil { model.phase == .live }
        coordinator.monitorChanged(State(installed: true, anyReading: false, callReading: false))
        await waitUntil { !model.phase.isActive }
        coordinator.stop()
    }

    func testACallThatComesBackWithinTheGraceKeepsTheSession() async {
        let model = makeModel()
        let coordinator = VoiceCallCoordinator(model: model, monitor: nil, relay: FakeRelay(), pill: FakePill(),
                                               microphoneStatus: { .authorized }, callEndGrace: .milliseconds(80))
        coordinator.start()
        coordinator.monitorChanged(State(installed: true, anyReading: true, callReading: true))
        model.start()
        await waitUntil { model.phase == .live }
        coordinator.monitorChanged(State(installed: true, anyReading: false, callReading: false))
        coordinator.monitorChanged(State(installed: true, anyReading: true, callReading: true))
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(model.phase, .live)
        model.cancel()
        coordinator.stop()
    }

    /// A session started from the window with no call is never stopped by
    /// the coordinator: there was no call to hang up.
    func testASessionWithoutACallIsLeftAlone() async {
        let model = makeModel()
        let coordinator = VoiceCallCoordinator(model: model, monitor: nil, relay: FakeRelay(), pill: FakePill(),
                                               microphoneStatus: { .authorized }, callEndGrace: .milliseconds(20))
        coordinator.start()
        coordinator.monitorChanged(State(installed: true, anyReading: false, callReading: false))
        model.start()
        await waitUntil { model.phase == .live }
        coordinator.monitorChanged(State(installed: true, anyReading: false, callReading: false))
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.phase, .live)
        model.cancel()
        coordinator.stop()
    }

    // MARK: Microphone access

    func testACallAsksForTheMicrophoneOnceThenRelays() async {
        var status = AVAuthorizationStatus.notDetermined
        var requests = 0
        let relay = FakeRelay()
        let coordinator = VoiceCallCoordinator(model: makeModel(), monitor: nil, relay: relay, pill: FakePill(),
                                               microphoneStatus: { status },
                                               requestMicrophone: { requests += 1; status = .authorized; return true })
        coordinator.start()
        coordinator.monitorChanged(State(installed: true, anyReading: true, callReading: true))
        coordinator.monitorChanged(State(installed: true, anyReading: true, callReading: true))
        await waitUntil { relay.running }
        XCTAssertEqual(requests, 1)
        XCTAssertFalse(coordinator.callState.microphoneBlocked)
        coordinator.stop()
    }

    func testADeniedMicrophoneShowsTheHintAndNeverRelays() {
        var requests = 0
        let relay = FakeRelay()
        let coordinator = VoiceCallCoordinator(model: makeModel(), monitor: nil, relay: relay, pill: FakePill(),
                                               microphoneStatus: { .denied },
                                               requestMicrophone: { requests += 1; return false })
        coordinator.start()
        coordinator.monitorChanged(State(installed: true, anyReading: true, callReading: true))
        XCTAssertTrue(coordinator.callState.microphoneBlocked)
        XCTAssertFalse(relay.running)
        XCTAssertEqual(requests, 0, "macOS never asks twice; the hint opens Settings")
        coordinator.monitorChanged(State(installed: true, anyReading: false, callReading: false))
        XCTAssertFalse(coordinator.callState.microphoneBlocked)
        coordinator.stop()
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

    func testCallChangesAreReported() {
        let model = makeModel()
        let coordinator = VoiceCallCoordinator(model: model, monitor: nil, relay: FakeRelay(), pill: FakePill(),
                                               microphoneStatus: { .authorized })
        var reported: [Bool] = []
        coordinator.callChanged = { reported.append($0) }
        coordinator.start()
        coordinator.monitorChanged(State(installed: true, anyReading: true, callReading: false))
        coordinator.monitorChanged(State(installed: true, anyReading: true, callReading: true))
        coordinator.monitorChanged(State(installed: true, anyReading: true, callReading: true))
        coordinator.monitorChanged(State(installed: true, anyReading: false, callReading: false))
        XCTAssertEqual(reported, [true, false])
        coordinator.stop()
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
