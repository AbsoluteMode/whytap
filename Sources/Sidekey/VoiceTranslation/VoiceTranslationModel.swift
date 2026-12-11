import AVFoundation
import CoreAudio
import Foundation
import os

enum VoicePhase: Equatable {
    case idle, connecting, live, reconnecting, finishing, failed
    var isActive: Bool { self == .connecting || self == .live || self == .reconnecting || self == .finishing }
    /// The session is up and its audio feeds the call.
    var isRunning: Bool { self == .live || self == .reconnecting }
    /// The session's audio, not the relay, is what the call hears.
    var speaksIntoCall: Bool { isRunning || self == .finishing }
}

/// Whether the provider connection is up. It is let go while the user is
/// quiet (`SpeechGatedSession`).
enum VoiceProviderLink: Equatable {
    case connected, connecting, released
}

enum VoiceStartError: Error, Equatable {
    case missingKey
    case unreadableKey
    case noOutputDevice
    /// Test found no headphones or speakers to play to.
    case noListeningDevice
    case noMicrophone
    case microphoneDenied
}

/// The audio ends of a Voice session (`VoiceAudioIO`), behind a seam so the
/// session's lifecycle is testable without devices.
protocol VoiceAudioIOing: AnyObject, Sendable {
    var mix: VoiceMixCore? { get }
    var onConfigurationChange: (@Sendable () -> Void)? { get set }
    func start(input: AudioDeviceID, output: AudioDeviceID, providerRate: Double,
               onProviderAudio: (@Sendable (Data) -> Void)?) throws -> VoiceMixCore
    func playTranslation(_ pcm: Data, sampleRate: Int)
    func stopMicrophone()
    func stop()
}

extension VoiceAudioIO: VoiceAudioIOing {}

/// Who speaks the translation into the call.
enum VoiceTranslatorVoice: String, CaseIterable, Identifiable {
    /// Gemini's default: a replica of the user's own voice, built on the fly.
    case mine
    case male
    case female

    var id: String { rawValue }

    /// Google's prebuilt voice; nil keeps the replica.
    var voiceName: String? {
        switch self {
        case .mine: return nil
        case .male: return "Charon"
        case .female: return "Kore"
        }
    }

    var label: String {
        switch self {
        case .mine: return "Like mine"
        case .male: return "Male"
        case .female: return "Female"
        }
    }
}

/// Everything a Voice session touches outside itself.
struct VoiceEnvironment {
    /// The physical microphone and the output the call reads; nil when absent.
    var devices: () -> (input: AudioDeviceID?, output: AudioDeviceID?)
    /// Where Test plays: the user's own headphones or speakers.
    var testOutput: () -> AudioDeviceID? = { VoiceAudioDevices.listeningDevice() }
    /// Throws `VoiceStartError` when the key is missing or unreadable. Runs
    /// before the microphone prompt: no key, no prompt.
    var checkKey: () throws -> Void
    /// True when the microphone may be used (asks the first time).
    var microphoneAllowed: () async -> Bool
    /// Target language code and prebuilt voice name (nil: the replica).
    var openSession: (String, String?) async throws -> SpeechToSpeechSession
    var makeAudio: () -> VoiceAudioIOing
    /// Device changes come in bursts; rebuild once they settle.
    var restartDebounce: Duration = .milliseconds(400)
    var playoutLimit: Duration = .seconds(10)
    /// How often "translation playing" and the microphone level are refreshed.
    var playingPoll: Duration = .milliseconds(50)
    /// Records each provider connection's open seconds in Costs: Gemini bills
    /// the audio a connection carries, both ways, silence included.
    var recordUsage: (Double) -> Void = { seconds in
        AIUsageRecorder.record(.speech(VoiceTranslationModel.usageContext, seconds: seconds))
    }

    static func live(keys: ProviderKeyStore = ProviderKeyStore()) -> VoiceEnvironment {
        VoiceEnvironment(
            devices: { (VoiceAudioDevices.inputDevice(), VoiceAudioDevices.outputDevice()) },
            checkKey: { _ = try VoiceTranslationModel.geminiKey(keys) },
            microphoneAllowed: {
                if PermissionsHelper.microphoneStatus() == .authorized { return true }
                return await PermissionsHelper.requestMicrophone()
            },
            openSession: { target, voice in
                // The connection is up only while the user speaks.
                // WHY: .project-docs/decisions/2026-12-07-voice-speech-gated-session.md
                try await SpeechGatedSession.open(detector: SileroSpeechDetector()) {
                    try await VoiceTranslationModel.gemini(keys: keys)(target, voice)
                }
            },
            makeAudio: { VoiceAudioIO() }
        )
    }
}

/// The user's own speech, translated and spoken into the call: microphone ->
/// Gemini Live Translate -> Whytap Microphone, with the original kept quiet
/// underneath. Nothing is saved; the last few hundred characters of text are
/// shown while the session runs.
// WHY: .project-docs/decisions/2026-12-01-voice-translation-gemini-session.md
@MainActor
final class VoiceTranslationModel: ObservableObject {
    static let targetKey = "sidekey.translation.voiceTarget"
    static let originalLevelKey = "sidekey.translation.voiceOriginalDb"
    static let translatorVoiceKey = "sidekey.translation.voiceTranslatorVoice"
    /// A prebuilt voice starts sooner than the replica (2026-12-03 runs).
    static let defaultTranslatorVoice = VoiceTranslatorVoice.male
    /// Translation still counts as playing this long after its last chunk,
    /// so the gaps between Gemini's chunks do not flicker the window.
    static let playingHold: Duration = .milliseconds(300)
    /// Off is stored as this value; the slider's lowest stop.
    static let originalOff = -60.0
    static let defaultOriginalLevel = -24.0
    /// The Google key's Keychain account (see `ProviderAccount.google`).
    nonisolated static let geminiKeyAccount = ProviderAccount.googleKeychainAccount
    /// Costs lists Voice under Translation, priced by `GeminiLiveTranslatePrice`.
    nonisolated static let usageContext = AIUsageContext(feature: .translation, account: .google,
                                                         model: GeminiLiveTranslatePrice.model)
    static let textLimit = 600
    /// More audio-device rebuilds than this in a minute end the session.
    static let restartLimit = 5

    @Published var targetCode: String {
        didSet { defaults.set(targetCode, forKey: Self.targetKey) }
    }
    /// The user's own voice in the call, in dB; `originalOff` is silence.
    @Published var originalLevel: Double {
        didSet {
            defaults.set(originalLevel, forKey: Self.originalLevelKey)
            if phase != .reconnecting { io?.mix?.setOriginalLevel(decibels: Self.decibels(originalLevel)) }
        }
    }
    @Published var translatorVoice: VoiceTranslatorVoice {
        didSet { defaults.set(translatorVoice.rawValue, forKey: Self.translatorVoiceKey) }
    }
    @Published private(set) var phase: VoicePhase = .idle
    /// The provider connection while a session runs.
    @Published private(set) var link: VoiceProviderLink = .connected
    /// The session plays to the user's own headphones instead of the call
    /// (Test): they hear exactly what the call would hear.
    @Published private(set) var isTesting = false
    /// The call is still hearing translated speech: the user waits for it
    /// to finish before going on.
    @Published private(set) var translationPlaying = false
    @Published private(set) var heard = ""
    @Published private(set) var translated = ""
    @Published private(set) var issue: String?
    /// The issue is about the Google key, so Settings offers Keys & models.
    @Published private(set) var issueNeedsKey = false

    /// Called with true when a session starts and false when it is over
    /// (app-initiated update restarts wait for it).
    var activityChanged: ((Bool) -> Void)?
    /// The microphone's level (0...1) while a session runs, every
    /// `playingPoll`: the island draws it.
    var onLevel: ((Double) -> Void)?

    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "voice-translation")
    private let defaults: UserDefaults
    private let environment: VoiceEnvironment
    private let audioQueue = DispatchQueue(label: "com.rootwise.sidekey.voice.audio", qos: .userInitiated)
    private var task: Task<Void, Never>?
    private var session: SpeechToSpeechSession?
    private(set) var io: VoiceAudioIOing?
    private var micContinuation: AsyncStream<Data>.Continuation?
    /// Sends the microphone's chunks in order; Stop waits for it to drain.
    private var sender: Task<Void, Never>?
    private let meter = VoiceLevelMeter()
    private var lastTranslationAudio: ContinuousClock.Instant?
    private var stopRequested = false
    private var providerRate = 16_000.0
    private var restartTask: Task<Void, Never>?
    private var restarts: [ContinuousClock.Instant] = []
    /// Why a live session was ended from inside (audio lost), shown when it ends.
    private var abortIssue: String?
    /// Which session may touch the shared state. Cancel bumps it, so a
    /// session still winding down never tears down the next one's audio.
    private var generation = 0
    /// Whether any session is between Start and its end (for `activityChanged`).
    private var reportedActive = false

    init(defaults: UserDefaults = .standard, environment: VoiceEnvironment? = nil) {
        self.defaults = defaults
        targetCode = defaults.string(forKey: Self.targetKey) ?? "en"
        originalLevel = defaults.object(forKey: Self.originalLevelKey) as? Double ?? Self.defaultOriginalLevel
        translatorVoice = defaults.string(forKey: Self.translatorVoiceKey).flatMap(VoiceTranslatorVoice.init(rawValue:))
            ?? Self.defaultTranslatorVoice
        self.environment = environment ?? .live()
    }

    static func decibels(_ level: Double) -> Double? { level <= originalOff ? nil : level }

    /// Reads the Google key only when a connection opens; it goes to the
    /// adapter and nowhere else.
    nonisolated static func gemini(keys: ProviderKeyStore) -> (String, String?) async throws -> SpeechToSpeechSession {
        { target, voice in
            try await GeminiLiveTranslateAdapter(apiKey: geminiKey(keys)).open(target: target, voice: voice)
        }
    }

    /// The Google key, or why there is none.
    nonisolated static func geminiKey(_ keys: ProviderKeyStore) throws -> String {
        switch keys.lookup(account: geminiKeyAccount) {
        case .key(let key): return key
        case .absent: throw VoiceStartError.missingKey
        case .unreadable: throw VoiceStartError.unreadableKey
        }
    }

    var canStart: Bool { !phase.isActive }

    func start() { begin(testing: false) }

    /// Test: a real session, played to the user's headphones instead of
    /// Whytap Microphone. Works without the driver.
    // WHY: .project-docs/decisions/2026-12-07-voice-test-mode.md
    func test() { begin(testing: true) }

    private func begin(testing: Bool) {
        guard canStart else { return }
        isTesting = testing
        phase = .connecting
        link = .connecting
        issue = nil
        issueNeedsKey = false
        heard = ""
        translated = ""
        translationPlaying = false
        lastTranslationAudio = nil
        stopRequested = false
        abortIssue = nil
        restarts = []
        generation += 1
        let current = generation
        setActive(true)
        task = Task { await run(current) }
    }

    /// Stops listening; the translation already queued plays out first.
    func stop() {
        guard phase.isActive, !stopRequested else { return }
        stopRequested = true
        restartTask?.cancel()
        if phase == .connecting { cancel(); return }
        phase = .finishing
        micContinuation?.finish()
        let io = io
        audioQueue.async { io?.stopMicrophone() }
        let session = session
        let sender = sender
        // The last words still queued for the sender go out before the end.
        Task {
            await sender?.value
            await session?.endInput()
        }
    }

    /// Ends at once: nothing more is played.
    func cancel() {
        generation += 1
        task?.cancel()
        restartTask?.cancel()
        micContinuation?.finish()
        let session = session
        self.session = nil
        Task { await session?.close() }
        teardownAudio()
        if phase.isActive { phase = .idle }
        stopRequested = false
        isTesting = false
        setActive(false)
    }

    // MARK: Session

    private func run(_ current: Int) async {
        var owned: SpeechToSpeechSession?
        var connection = VoiceUsageClock(record: environment.recordUsage)
        defer { connection.stop() }
        // How long each step of Start takes (names and milliseconds only).
        let began = ContinuousClock.now
        func mark(_ step: String) {
            let elapsed = ContinuousClock.now - began
            let ms = Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
            os_log("voice start %{public}@ at %d ms", log: Self.log, type: .info, step, ms)
        }
        do {
            let devices = await lookUpDevices()
            mark("devices")
            guard let output = devices.output else { throw outputMissing }
            guard let input = devices.input else { throw VoiceStartError.noMicrophone }
            try environment.checkKey()
            mark("key")
            guard await environment.microphoneAllowed() else { throw VoiceStartError.microphoneDenied }
            mark("microphone access")
            guard current == generation else { return }
            // The provider accepts the key before the microphone opens: a
            // refused key never captures anything.
            let session = try await environment.openSession(targetCode, translatorVoice.voiceName)
            mark("session")
            owned = session
            connection.start()
            link = .connected
            guard current == generation, !Task.isCancelled else { await session.close(); return }
            self.session = session

            let (micAudio, micContinuation) = AsyncStream.makeStream(of: Data.self,
                                                                    bufferingPolicy: .bufferingNewest(200))
            self.micContinuation = micContinuation
            providerRate = Double(session.inputSampleRate)
            try await startAudio(input: input, output: output, generation: current)
            mark("audio")
            phase = .live
            os_log("voice live", log: Self.log, type: .info)

            // One sender keeps the microphone's chunks in order.
            let sender = Task.detached {
                for await chunk in micAudio { await session.sendAudio(chunk) }
            }
            self.sender = sender
            let playing = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: self?.environment.playingPoll ?? .milliseconds(50))
                    guard let self, !Task.isCancelled else { return }
                    self.refreshTranslationPlaying()
                    self.onLevel?(Double(AudioMeter.normalize(dB: 20 * log10(max(self.meter.take(), 1e-6)))))
                }
            }
            defer { sender.cancel(); self.sender = nil; playing.cancel() }

            let ending = await consume(session.events, generation: current, connection: &connection)
            guard current == generation else { await session.close(); return }
            restartTask?.cancel()
            await waitForPlayout()
            await session.close()
            guard current == generation else { return }
            teardownAudio()
            switch ending {
            case .failed(let failure):
                fail(Self.message(for: failure, target: targetCode), needsKey: Self.needsKey(failure))
            default:
                if let abortIssue { fail(abortIssue) } else { phase = .idle }
            }
        } catch {
            if let owned { await owned.close() }
            guard current == generation else { return }
            teardownAudio()
            if Task.isCancelled { return }
            fail(Self.message(for: error), needsKey: Self.needsKey(error))
        }
        guard current == generation else { return }
        session = nil
        stopRequested = false
        isTesting = false
        setActive(false)
    }

    /// Opens the microphone and the output and points the microphone at the
    /// session's sender. Used at Start and after a device change.
    private func startAudio(input: AudioDeviceID, output: AudioDeviceID, generation started: Int) async throws {
        guard let micContinuation else { throw VoiceAudioError.badFormat }
        let io = environment.makeAudio()
        let rate = providerRate
        let level = phase == .reconnecting ? 0 : Self.decibels(originalLevel)
        let meter = meter
        io.onConfigurationChange = { [weak self] in
            Task { @MainActor in self?.audioChanged() }
        }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            audioQueue.async {
                do {
                    let mix = try io.start(input: input, output: output, providerRate: rate) { chunk in
                        meter.note(chunk)
                        micContinuation.yield(chunk)
                    }
                    mix.setOriginalLevel(decibels: level)
                    done.resume()
                } catch {
                    done.resume(throwing: error)
                }
            }
        }
        // Cancelled (or a new session began) while the devices were opening:
        // this audio belongs to nobody.
        guard started == generation else {
            audioQueue.async { io.stop() }
            throw CancellationError()
        }
        self.io = io
    }

    /// A device changed under a live session (headset unplugged, a call app
    /// switched Whytap Microphone's rate, a new default input): rebuild the
    /// audio and keep the Gemini session.
    private func audioChanged() {
        guard phase.isRunning else { return }
        restartTask?.cancel()
        let debounce = environment.restartDebounce
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: debounce)
            guard let self, !Task.isCancelled, self.phase.isRunning else { return }
            await self.restartAudio()
        }
    }

    private func restartAudio() async {
        let current = generation
        let now = ContinuousClock.now
        restarts = restarts.filter { now - $0 < .seconds(60) } + [now]
        let old = io
        io = nil
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            audioQueue.async { old?.stop(); done.resume() }
        }
        // Stopped or cancelled while the old devices closed: nothing to reopen.
        guard current == generation, phase.isRunning else { return }
        guard restarts.count <= Self.restartLimit else {
            abort("The audio devices kept changing, so Voice stopped. Start again once they settle.")
            return
        }
        let devices = await lookUpDevices()
        guard current == generation, phase.isRunning else { return }
        guard let output = devices.output else {
            abort(Self.message(for: outputMissing))
            return
        }
        guard let input = devices.input else {
            abort(Self.message(for: VoiceStartError.noMicrophone))
            return
        }
        do {
            try await startAudio(input: input, output: output, generation: current)
            os_log("voice audio restarted", log: Self.log, type: .info)
        } catch {
            if current == generation { abort(Self.message(for: error)) }
        }
    }

    /// Device lookups block on the HAL, which stalls exactly when a call
    /// brings its devices up: never on the main thread.
    // WHY: docs/decisions/2026-07-08-meeting-audio-hal-scan-off-main.md
    private func lookUpDevices() async -> (input: AudioDeviceID?, output: AudioDeviceID?) {
        let devices = environment.devices
        let testOutput = isTesting ? environment.testOutput : nil
        return await withCheckedContinuation { done in
            audioQueue.async {
                var found = devices()
                if let testOutput { found.output = testOutput() }
                done.resume(returning: found)
            }
        }
    }

    private var outputMissing: VoiceStartError { isTesting ? .noListeningDevice : .noOutputDevice }

    /// Ends a live session from inside; `run` shows the message when it ends.
    private func abort(_ message: String) {
        abortIssue = message
        let session = session
        Task { await session?.close() }
    }

    /// Plays audio as it arrives and publishes text; returns how it ended.
    private func consume(_ events: AsyncStream<SpeechToSpeechEvent>, generation current: Int,
                         connection: inout VoiceUsageClock) async -> SpeechToSpeechEvent {
        var ending = SpeechToSpeechEvent.closed
        var resumingSince: ContinuousClock.Instant?
        for await event in events {
            // A cancelled session's late events change nothing on screen.
            guard current == generation else { continue }
            switch event {
            case .audio(let pcm, let rate):
                // Converter state lives in `io`; one queue feeds it.
                let io = io
                audioQueue.async { io?.playTranslation(pcm, sampleRate: rate) }
                lastTranslationAudio = .now
                if !translationPlaying { translationPlaying = true }
            case .heard(let text):
                heard = Self.tail(heard + text)
            case .translated(let text):
                translated = Self.tail(translated + text)
            case .reconnecting:
                if phase == .live { phase = .reconnecting }
                // The other side keeps hearing the user while the
                // translation reconnects.
                io?.mix?.setOriginalLevel(decibels: 0)
            case .reconnected:
                if phase == .reconnecting { phase = .live }
                io?.mix?.setOriginalLevel(decibels: Self.decibels(originalLevel))
            case .released:
                // Costs counts each connection's own time.
                let open = connection.stop()
                os_log("voice released after %.1f s open", log: Self.log, type: .info, open ?? 0)
                link = .released
                // A connection let go mid-reconnect never says `.reconnected`.
                endReconnecting()
            case .resuming:
                resumingSince = .now
                link = .connecting
            case .resumed:
                if let since = resumingSince {
                    let ms = Int(VoiceUsageClock.seconds(.now - since) * 1000)
                    os_log("voice resumed in %d ms", log: Self.log, type: .info, ms)
                    resumingSince = nil
                }
                connection.start()
                link = .connected
                endReconnecting()
            case .closed, .failed:
                ending = event
            }
        }
        return ending
    }

    private func endReconnecting() {
        guard phase == .reconnecting else { return }
        phase = .live
        io?.mix?.setOriginalLevel(decibels: Self.decibels(originalLevel))
    }

    private func waitForPlayout() async {
        let deadline = ContinuousClock.now + environment.playoutLimit
        while let mix = io?.mix, mix.pendingTranslationSeconds > 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(200))
    }

    /// Playing while translated speech waits in the mix, or arrived within
    /// `playingHold`.
    private func refreshTranslationPlaying() {
        let pending = io?.mix?.pendingTranslationSeconds ?? 0
        let recent = lastTranslationAudio.map { ContinuousClock.now - $0 < Self.playingHold } ?? false
        let playing = pending > 0 || recent
        if playing != translationPlaying { translationPlaying = playing }
    }

    private func teardownAudio() {
        translationPlaying = false
        lastTranslationAudio = nil
        micContinuation?.finish()
        micContinuation = nil
        let io = io
        self.io = nil
        audioQueue.async { io?.stop() }
    }

    private func fail(_ message: String, needsKey: Bool = false) {
        issue = message
        issueNeedsKey = needsKey
        phase = .failed
    }

    /// Errors the user fixes in Keys & models: a missing, unreadable or
    /// refused Google key, or one without access to live translation.
    static func needsKey(_ error: Error) -> Bool {
        if let failure = error as? SpeechTranslationFailure { return needsKey(failure) }
        switch error as? VoiceStartError {
        case .missingKey, .unreadableKey: return true
        default: return false
        }
    }

    /// The failures the shared message sends to Keys & models.
    static func needsKey(_ failure: SpeechTranslationFailure) -> Bool {
        issue(for: failure, target: nil).feature != nil
    }

    private func setActive(_ active: Bool) {
        guard reportedActive != active else { return }
        reportedActive = active
        activityChanged?(active)
    }

    static func tail(_ text: String) -> String {
        text.count > textLimit ? String(text.suffix(textLimit)) : text
    }

    static func message(for error: Error) -> String {
        if let failure = error as? SpeechTranslationFailure { return message(for: failure, target: nil) }
        switch error as? VoiceStartError {
        case .missingKey:
            return "Voice needs a Google API key. Add it in Keys & models."
        case .unreadableKey:
            return "Whytap couldn't read the Google key from the Keychain. Unlock it or add the key again in Keys & models."
        case .noOutputDevice:
            return "Install Whytap Microphone first: calls hear your translation through it."
        case .noListeningDevice:
            return "No headphones or speakers to play the test to. Connect headphones and try again."
        case .noMicrophone:
            return "No microphone found. Connect one or choose it in System Settings -> Sound."
        case .microphoneDenied:
            return "Whytap may not use the microphone. Allow it in System Settings -> Privacy & Security -> Microphone."
        case nil:
            return "Voice could not start the audio. Check the microphone and Whytap Microphone, then try again."
        }
    }

    static func message(for failure: SpeechTranslationFailure, target: String? = nil) -> String {
        issue(for: failure, target: target).message
    }

    private static func issue(for failure: SpeechTranslationFailure, target: String?) -> TranslationIssue {
        TranslationIssue.speechTranslation(failure, target: target, provider: "Google", featureName: "Voice")
    }
}

/// The time a provider connection is open, recorded in Costs when it ends.
struct VoiceUsageClock {
    let record: (Double) -> Void
    private var since: ContinuousClock.Instant?

    init(record: @escaping (Double) -> Void) {
        self.record = record
    }

    mutating func start(at now: ContinuousClock.Instant = .now) {
        if since == nil { since = now }
    }

    /// Records the open time and returns it in seconds (nil if not open).
    @discardableResult
    mutating func stop(at now: ContinuousClock.Instant = .now) -> Double? {
        guard let since else { return nil }
        self.since = nil
        let open = Self.seconds(now - since)
        record(open)
        return open
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}

/// The microphone's loudest chunk since the island last asked. Written on
/// the audio thread, read on the main thread.
final class VoiceLevelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: Float = 0

    func note(_ pcm: Data) {
        let rms = PCM16.rms(pcm)
        lock.lock()
        peak = max(peak, rms)
        lock.unlock()
    }

    /// The peak RMS since the last call, then starts over.
    func take() -> Float {
        lock.lock()
        defer { peak = 0; lock.unlock() }
        return peak
    }
}
