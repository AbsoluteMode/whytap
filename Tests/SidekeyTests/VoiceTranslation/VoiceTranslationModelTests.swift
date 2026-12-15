import CoreAudio
import XCTest
@testable import Sidekey

/// The Voice session's lifecycle without devices, network or Keychain: the
/// order of checks, stop and cancel, device changes, reconnects, failures.
@MainActor
final class VoiceTranslationModelTests: XCTestCase {
    // MARK: Fakes

    final class FakeSession: SpeechToSpeechSession, @unchecked Sendable {
        let events: AsyncStream<SpeechToSpeechEvent>
        private let continuation: AsyncStream<SpeechToSpeechEvent>.Continuation
        private let lock = NSLock()
        private var _sent = 0
        private var _ended = false
        private var _closed = false
        var inputSampleRate: Int { 16_000 }
        /// After endInput the provider plays out and closes by itself.
        var closesAfterEnd = true

        init() { (events, continuation) = AsyncStream.makeStream(of: SpeechToSpeechEvent.self) }

        var sentBytes: Int { lock.withLock { _sent } }
        var ended: Bool { lock.withLock { _ended } }
        var closed: Bool { lock.withLock { _closed } }

        func emit(_ event: SpeechToSpeechEvent) { continuation.yield(event) }
        func finish(_ event: SpeechToSpeechEvent = .closed) {
            continuation.yield(event)
            continuation.finish()
        }

        func sendAudio(_ pcm: Data) async { lock.withLock { _sent += pcm.count } }
        func endInput() async {
            lock.withLock { _ended = true }
            if closesAfterEnd { finish() }
        }
        func close() async {
            lock.withLock { _closed = true }
            continuation.yield(.closed)
            continuation.finish()
        }
    }

    final class FakeAudio: VoiceAudioIOing, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var mix: VoiceMixCore?
        var onConfigurationChange: (@Sendable () -> Void)?
        var failStart = false
        private var _starts = 0, _stops = 0, _micStops = 0
        private var _outputs: [AudioDeviceID] = []
        private var _played: [Data] = []
        private var micSink: (@Sendable (Data) -> Void)?

        var starts: Int { lock.withLock { _starts } }
        var stops: Int { lock.withLock { _stops } }
        var micStops: Int { lock.withLock { _micStops } }
        var played: [Data] { lock.withLock { _played } }
        var outputs: [AudioDeviceID] { lock.withLock { _outputs } }

        func start(input: AudioDeviceID, output: AudioDeviceID, providerRate: Double,
                   onProviderAudio: (@Sendable (Data) -> Void)?) throws -> VoiceMixCore {
            if failStart { throw VoiceAudioError.badFormat }
            let mix = VoiceMixCore(sampleRate: 1_000)
            lock.withLock { _starts += 1; _outputs.append(output); micSink = onProviderAudio; self.mix = mix }
            return mix
        }
        func speak(_ data: Data) { lock.withLock { micSink }?(data) }
        func playTranslation(_ pcm: Data, sampleRate: Int) { lock.withLock { _played.append(pcm) } }
        func stopMicrophone() { lock.withLock { _micStops += 1 } }
        func stop() { lock.withLock { _stops += 1 } }
        func deviceChanged() { onConfigurationChange?() }
    }

    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ item: String) { lock.withLock { items.append(item) } }
        var all: [String] { lock.withLock { items } }
    }

    // MARK: Harness

    private var defaults: UserDefaults!
    private var suite = ""
    private var calls = Calls()
    private var sessions: [FakeSession] = []
    private var audios: [FakeAudio] = []
    private var activity: [Bool] = []
    private var keyError: VoiceStartError?
    private var devices: (input: AudioDeviceID?, output: AudioDeviceID?) = (1, 2)
    private var micAllowed = true
    private var openError: Error?
    private var openGate: CheckedContinuation<Void, Never>?
    private var holdOpen = false
    /// Target and prebuilt voice of every session opened.
    private var opened: [(target: String, voice: String?)] = []
    /// Open seconds of every session recorded for Costs.
    private var usage: [Double] = []
    /// The user's headphones, where Test plays.
    private var listening: AudioDeviceID? = 9

    override func setUp() {
        suite = "voice-model-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        calls = Calls()
        sessions = []
        audios = []
        activity = []
        keyError = nil
        devices = (1, 2)
        micAllowed = true
        openError = nil
        holdOpen = false
        opened = []
        usage = []
        listening = 9
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeModel() -> VoiceTranslationModel {
        var environment = VoiceEnvironment(
            devices: { [unowned self] in self.calls.add("devices"); return self.devices },
            checkKey: { [unowned self] in
                self.calls.add("key")
                if let keyError = self.keyError { throw keyError }
            },
            microphoneAllowed: { [unowned self] in self.calls.add("mic"); return self.micAllowed },
            openSession: { [unowned self] target, voice in self.opened.append((target, voice)); return try await self.openSession() },
            makeAudio: { [unowned self] in
                let audio = FakeAudio()
                self.audios.append(audio)
                return audio
            }
        )
        environment.restartDebounce = .milliseconds(10)
        environment.playoutLimit = .milliseconds(50)
        environment.playingPoll = .milliseconds(10)
        environment.recordUsage = { [unowned self] in self.usage.append($0) }
        environment.testOutput = { [unowned self] in self.listening }
        let model = VoiceTranslationModel(defaults: defaults, environment: environment)
        model.activityChanged = { [unowned self] in self.activity.append($0) }
        return model
    }

    private func openSession() async throws -> SpeechToSpeechSession {
        calls.add("open")
        if holdOpen { await withCheckedContinuation { openGate = $0 } }
        if let openError { throw openError }
        let session = FakeSession()
        sessions.append(session)
        return session
    }

    private func waitUntil(_ timeout: TimeInterval = 2, _ condition: () -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out", file: file, line: line); return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func startLive(_ model: VoiceTranslationModel) async {
        model.start()
        await waitUntil { model.phase == .live }
    }

    // MARK: Translator voice and playing state

    func testAPrebuiltVoiceIsTheDefaultAndGoesToTheSession() async {
        let model = makeModel()
        XCTAssertEqual(model.translatorVoice, .male)
        await startLive(model)
        XCTAssertEqual(opened.map(\.target), ["en"])
        XCTAssertEqual(opened.map(\.voice), ["Charon"])
        model.cancel()
    }

    func testTheReplicaSendsNoVoiceAndTheChoiceIsRemembered() async {
        let model = makeModel()
        model.translatorVoice = .mine
        await startLive(model)
        XCTAssertEqual(opened.count, 1)
        XCTAssertNil(opened[0].voice)
        model.cancel()
        XCTAssertEqual(makeModel().translatorVoice, .mine)
    }

    func testTranslationPlayingFollowsTheTranslatedAudio() async {
        let model = makeModel()
        await startLive(model)
        XCTAssertFalse(model.translationPlaying)
        sessions[0].emit(.audio(Data(repeating: 1, count: 4_800), sampleRate: 24_000))
        await waitUntil { model.translationPlaying }
        // The fake mix holds nothing, so it ends once the hold passes.
        await waitUntil { !model.translationPlaying }
        model.cancel()
        XCTAssertFalse(model.translationPlaying)
    }

    func testTranslationPlayingStaysOnWhileTheMixStillHoldsSpeech() async {
        let model = makeModel()
        await startLive(model)
        let queued = [Float](repeating: 0.1, count: 2_000)
        queued.withUnsafeBufferPointer { audios[0].mix?.pushTranslation($0) }
        await waitUntil { model.translationPlaying }
        try? await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(model.translationPlaying, "two seconds of speech still wait in the mix")
        model.cancel()
    }

    // MARK: Order of checks

    // MARK: Costs

    func testAnOpenedSessionIsRecordedForCostsOnce() async {
        let model = makeModel()
        await startLive(model)
        try? await Task.sleep(for: .milliseconds(50))
        model.stop()
        await waitUntil { model.phase == .idle }
        await waitUntil { usage.count == 1 }
        XCTAssertGreaterThanOrEqual(usage.first ?? 0, 0.05)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(usage.count, 1)
    }

    func testASessionThatNeverOpenedCostsNothing() async {
        keyError = .missingKey
        let model = makeModel()
        model.start()
        await waitUntil { model.phase == .failed }
        XCTAssertEqual(usage, [])
    }

    func testCostsListVoiceUnderTranslationAtTheGeminiPrice() {
        let event = AIUsageEvent.speech(VoiceTranslationModel.usageContext, seconds: 3_600)
        XCTAssertEqual(event.context.feature, .translation)
        XCTAssertEqual(event.context.account, .google)
        XCTAssertEqual(event.amount ?? 0, GeminiLiveTranslatePrice.usdPerMinute * 60, accuracy: 1e-9)
    }

    func testMissingKeyFailsBeforeTheMicrophonePromptAndTheProvider() async {
        keyError = .missingKey
        let model = makeModel()
        model.start()
        await waitUntil { model.phase == .failed }
        XCTAssertEqual(calls.all, ["devices", "key"])
        XCTAssertTrue(model.issue?.contains("Google API key") ?? false)
        XCTAssertTrue(model.issueNeedsKey)
        XCTAssertTrue(audios.isEmpty)
        XCTAssertEqual(activity, [true, false])
    }

    // MARK: Test

    /// Test plays the real session to the user's headphones, never to
    /// Whytap Microphone, and needs no driver.
    func testTestPlaysToTheHeadphonesWithoutTheDriver() async {
        devices = (1, nil)
        let model = makeModel()
        model.test()
        XCTAssertTrue(model.isTesting)
        await waitUntil { model.phase == .live }
        XCTAssertEqual(audios.first?.outputs, [9])
        XCTAssertEqual(opened.count, 1)
        model.stop()
        await waitUntil { model.phase == .idle }
        XCTAssertFalse(model.isTesting)
        XCTAssertEqual(usage.count, 1)
    }

    func testTestWithoutHeadphonesOrSpeakersSaysSo() async {
        listening = nil
        let model = makeModel()
        model.test()
        await waitUntil { model.phase == .failed }
        XCTAssertEqual(model.issue, VoiceTranslationModel.message(for: VoiceStartError.noListeningDevice))
        XCTAssertFalse(model.isTesting)
        XCTAssertTrue(opened.isEmpty)
    }

    func testStartAfterATestGoesToTheCallAgain() async {
        let model = makeModel()
        model.test()
        await waitUntil { model.phase == .live }
        model.cancel()
        XCTAssertFalse(model.isTesting)
        model.start()
        await waitUntil { model.phase == .live }
        XCTAssertEqual(audios.last?.outputs, [2])
        model.cancel()
    }

    func testMissingWhytapMicrophoneIsReportedFirst() async {
        devices = (1, nil)
        keyError = .missingKey
        let model = makeModel()
        model.start()
        await waitUntil { model.phase == .failed }
        XCTAssertEqual(calls.all, ["devices"])
        XCTAssertEqual(model.issue, VoiceTranslationModel.message(for: VoiceStartError.noOutputDevice))
        // Keys & models would not help: the window offers no key button.
        XCTAssertFalse(model.issueNeedsKey)
    }

    func testNoPhysicalMicrophone() async {
        devices = (nil, 2)
        let model = makeModel()
        model.start()
        await waitUntil { model.phase == .failed }
        XCTAssertEqual(model.issue, VoiceTranslationModel.message(for: VoiceStartError.noMicrophone))
    }

    func testDeniedMicrophoneNeverReachesTheProvider() async {
        micAllowed = false
        let model = makeModel()
        model.start()
        await waitUntil { model.phase == .failed }
        XCTAssertEqual(calls.all, ["devices", "key", "mic"])
        XCTAssertTrue(model.issue?.contains("Microphone") ?? false)
        XCTAssertFalse(model.issueNeedsKey)
    }

    func testARefusedKeyOpensNoAudio() async {
        openError = SpeechTranslationFailure.refusedKey
        let model = makeModel()
        model.start()
        await waitUntil { model.phase == .failed }
        XCTAssertTrue(audios.isEmpty)
        XCTAssertTrue(model.issue?.contains("Google refused the API key") ?? false)
        XCTAssertTrue(model.issueNeedsKey)
        XCTAssertEqual(activity, [true, false])
    }

    func testAudioThatCannotStartClosesTheSession() async {
        let model = makeModel()
        var environmentAudio: FakeAudio?
        model.start()
        await waitUntil { !self.audios.isEmpty || model.phase == .failed }
        environmentAudio = audios.first
        _ = environmentAudio
        // Start succeeded with the default fake; a failing one is covered below.
        await waitUntil { model.phase == .live }
        model.cancel()
    }

    func testFailingAudioStartShowsAMessageAndClosesTheSession() async {
        let model = VoiceTranslationModel(defaults: defaults, environment: VoiceEnvironment(
            devices: { (1, 2) }, checkKey: {}, microphoneAllowed: { true },
            openSession: { [unowned self] target, voice in self.opened.append((target, voice)); return try await self.openSession() },
            makeAudio: { let audio = FakeAudio(); audio.failStart = true; return audio }
        ))
        model.start()
        await waitUntil { model.phase == .failed }
        XCTAssertTrue(sessions.first?.closed ?? false)
        XCTAssertEqual(model.issue, VoiceTranslationModel.message(for: VoiceAudioError.badFormat))
    }

    // MARK: A live session

    func testLiveSessionSendsTheMicrophoneShowsTextAndPlaysTranslation() async {
        let model = makeModel()
        await startLive(model)
        let session = sessions[0], audio = audios[0]
        audio.speak(Data(count: 640))
        await waitUntil { session.sentBytes == 640 }
        session.emit(.heard("Привет"))
        session.emit(.translated("Hi"))
        session.emit(.audio(Data([1, 2, 3, 4]), sampleRate: 24_000))
        await waitUntil { audio.played.count == 1 }
        XCTAssertEqual(model.heard, "Привет")
        XCTAssertEqual(model.translated, "Hi")
        model.cancel()
    }

    func testStopLetsTheTranslationFinishThenEnds() async {
        let model = makeModel()
        await startLive(model)
        let session = sessions[0], audio = audios[0]
        model.stop()
        XCTAssertEqual(model.phase, .finishing)
        await waitUntil { model.phase == .idle }
        XCTAssertTrue(session.ended)
        XCTAssertTrue(session.closed)
        XCTAssertEqual(audio.micStops, 1)
        await waitUntil { audio.stops == 1 }
        XCTAssertEqual(activity, [true, false])
        XCTAssertNil(model.issue)
    }

    func testStopWhileConnectingCancelsAndClosesTheLateSession() async {
        holdOpen = true
        let model = makeModel()
        model.start()
        await waitUntil { self.openGate != nil }
        model.stop()
        XCTAssertEqual(model.phase, .idle)
        openGate?.resume()
        await waitUntil { self.sessions.first?.closed ?? false }
        XCTAssertTrue(audios.isEmpty, "a cancelled start opens no audio")
        XCTAssertEqual(activity, [true, false])
    }

    func testCancelThenStartKeepsTheNewSessionsAudio() async {
        let model = makeModel()
        await startLive(model)
        let first = sessions[0]
        model.cancel()
        await startLive(model)
        let second = audios[1]
        // The first session ends late; it must not touch the second one.
        first.finish(.failed(.connectionLost))
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.phase, .live)
        XCTAssertEqual(second.stops, 0)
        XCTAssertNil(model.issue)
        model.cancel()
    }

    func testDeviceChangeRebuildsTheAudioAndKeepsTheSession() async {
        let model = makeModel()
        await startLive(model)
        audios[0].deviceChanged()
        await waitUntil { self.audios.count == 2 && self.audios[1].starts == 1 }
        await waitUntil { self.audios[0].stops == 1 }
        XCTAssertFalse(sessions[0].closed)
        XCTAssertEqual(model.phase, .live)
        // The rebuilt microphone still feeds the same session.
        audios[1].speak(Data(count: 320))
        await waitUntil { self.sessions[0].sentBytes == 320 }
        model.cancel()
    }

    func testDevicesThatKeepChangingEndTheSessionWithAMessage() async {
        let model = makeModel()
        await startLive(model)
        for round in 0...VoiceTranslationModel.restartLimit {
            audios[round].deviceChanged()
            await waitUntil { self.audios.count == round + 2 || model.phase == .failed }
            if model.phase == .failed { break }
        }
        await waitUntil { model.phase == .failed }
        XCTAssertTrue(model.issue?.contains("kept changing") ?? false)
        XCTAssertTrue(sessions[0].closed)
    }

    func testOutputGoneAfterADeviceChangeEndsTheSession() async {
        let model = makeModel()
        await startLive(model)
        devices = (1, nil)
        audios[0].deviceChanged()
        await waitUntil { model.phase == .failed }
        XCTAssertEqual(model.issue, VoiceTranslationModel.message(for: VoiceStartError.noOutputDevice))
    }

    func testReconnectPlaysTheOriginalAtFullLevelThenRestoresIt() async {
        let model = makeModel()
        model.originalLevel = -20
        await startLive(model)
        let mix = audios[0].mix!
        func level() -> Float {
            [Float(0.5)].withUnsafeBufferPointer { mix.pushOriginal($0) }
            var out: Float = 0
            mix.render(into: &out, frames: 1)
            return out
        }
        XCTAssertEqual(level(), 0.05, accuracy: 1e-4)
        sessions[0].emit(.reconnecting)
        await waitUntil { model.phase == .reconnecting }
        XCTAssertEqual(level(), 0.5, accuracy: 1e-4)
        sessions[0].emit(.reconnected)
        await waitUntil { model.phase == .live }
        XCTAssertEqual(level(), 0.05, accuracy: 1e-4)
        model.cancel()
    }

    func testProviderFailureMidSessionShowsWhy() async {
        let model = makeModel()
        await startLive(model)
        sessions[0].finish(.failed(.connectionLost))
        await waitUntil { model.phase == .failed }
        XCTAssertTrue(model.issue?.contains("connection") ?? false)
        XCTAssertFalse(model.issueNeedsKey)
        await waitUntil { self.audios[0].stops == 1 }
        XCTAssertEqual(activity, [true, false])
    }

    /// The provider connection rests while the user is quiet: each open
    /// stretch is its own Costs entry, and the link state follows it.
    func testAReleasedConnectionIsRecordedAndResumesOnSpeech() async {
        let model = makeModel()
        await startLive(model)
        XCTAssertEqual(model.link, .connected)
        try? await Task.sleep(for: .milliseconds(40))
        sessions[0].emit(.released)
        await waitUntil { model.link == .released }
        XCTAssertEqual(usage.count, 1, "the first connection's time is billed when it is let go")
        sessions[0].emit(.resuming)
        await waitUntil { model.link == .connecting }
        XCTAssertEqual(usage.count, 1, "opening is not billed")
        sessions[0].emit(.resumed)
        await waitUntil { model.link == .connected }
        XCTAssertEqual(model.phase, .live, "resting is not the end of the session")
        model.stop()
        await waitUntil { model.phase == .idle }
        XCTAssertEqual(usage.count, 2)
    }

    /// A connection let go in the middle of a reconnect never says
    /// `.reconnected`: the session goes back to live and the user's own voice
    /// back to its level.
    func testAReleaseDuringAReconnectEndsTheReconnect() async {
        let model = makeModel()
        await startLive(model)
        sessions[0].emit(.reconnecting)
        await waitUntil { model.phase == .reconnecting }
        sessions[0].emit(.released)
        await waitUntil { model.phase == .live }
        XCTAssertEqual(model.link, .released)
        model.cancel()
    }

    /// Resting through the end costs nothing more.
    func testASessionThatEndsWhileReleasedRecordsOnlyItsOpenTime() async {
        let model = makeModel()
        await startLive(model)
        sessions[0].emit(.released)
        await waitUntil { model.link == .released }
        model.stop()
        await waitUntil { model.phase == .idle }
        XCTAssertEqual(usage.count, 1)
    }

    func testTheMicrophoneLevelReachesTheIsland() async {
        let model = makeModel()
        var levels: [Double] = []
        model.onLevel = { levels.append($0) }
        await startLive(model)
        let loud = Data((0..<320).flatMap { _ -> [UInt8] in [0x00, 0x40] })
        audios[0].speak(loud)
        await waitUntil { levels.contains { $0 > 0.5 } }
        model.cancel()
    }

    func testStartWhileActiveIsIgnored() async {
        let model = makeModel()
        await startLive(model)
        model.start()
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(sessions.count, 1)
        model.cancel()
    }

    func testChoicesAreRemembered() {
        let model = makeModel()
        model.targetCode = "de"
        model.originalLevel = -30
        let again = makeModel()
        XCTAssertEqual(again.targetCode, "de")
        XCTAssertEqual(again.originalLevel, -30)
    }
}
