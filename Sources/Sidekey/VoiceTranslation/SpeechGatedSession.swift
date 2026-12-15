import FluidAudio
import Foundation

/// Tells speech from silence in the user's microphone, on this Mac.
protocol VoiceSpeechDetecting: Sendable {
    /// Feeds mono PCM16 at 16 kHz. Returns whether the user is speaking now,
    /// or nil while the detector cannot tell (its model is not loaded).
    func speaking(after pcm: Data) async -> Bool?
}

/// FluidAudio's Silero VAD on the microphone. Its model downloads once from
/// Hugging Face, like the meeting detector's. Until it loads, or if it
/// cannot, the answer is nil and Voice keeps the provider connected.
actor SileroSpeechDetector: VoiceSpeechDetecting {
    static let sampleRate = 16_000

    private var manager: VadManager?
    private var loading = false
    private var state = VadStreamState.initial()
    private var pending: [Float] = []
    private var decision: Bool?

    func speaking(after pcm: Data) async -> Bool? {
        guard let manager = readyManager() else { return nil }
        pending.append(contentsOf: PCM16.floats(pcm))
        while pending.count >= VadManager.chunkSize {
            let chunk = Array(pending.prefix(VadManager.chunkSize))
            pending.removeFirst(VadManager.chunkSize)
            do {
                let result = try await manager.processStreamingChunk(chunk, state: state)
                state = result.state
                decision = result.state.triggered
            } catch {
                decision = nil
            }
        }
        return decision
    }

    /// Loads in the background: the microphone never waits for a download.
    private func readyManager() -> VadManager? {
        if let manager { return manager }
        if !loading {
            loading = true
            Task { [weak self] in
                let manager = try? await VadManager()
                await self?.loaded(manager)
            }
        }
        return nil
    }

    private func loaded(_ manager: VadManager?) {
        // A failed load stays nil for this session: Voice stays connected.
        self.manager = manager
    }
}

/// Keeps the provider connected only while the user speaks. A meeting where
/// the user talks five minutes of an hour should cost about five minutes, and
/// Gemini bills every second of audio a connection carries, silence included.
///
/// The first connection opens at once, so a bad key fails before anything
/// else. After `hold` without speech (and once the translation has played
/// out) the connection is closed and `.released` is sent. While released,
/// the last `preroll` of microphone audio is kept; when the detector hears
/// speech, a new connection opens (`.resuming`, then `.resumed`) and that
/// audio goes out first, so the first words are not lost. While the detector
/// cannot tell (its model is not loaded, or the rate is not 16 kHz), a level
/// gate decides instead. A reopen that fails for a network reason is retried
/// on the next speech after a growing pause; a refused key ends the session.
// WHY: .project-docs/decisions/2026-12-07-voice-speech-gated-session.md
actor SpeechGatedSession: SpeechToSpeechSession {
    struct Timing: Sendable {
        /// Silence this long lets the connection go.
        var hold: Duration = .seconds(30)
        /// Kept while released and sent first on speech: the detector hears
        /// speech a few hundred milliseconds after it starts.
        var preroll: Duration = .milliseconds(1_500)
        /// The connection stays while translated speech arrived this recently.
        var outputQuiet: Duration = .seconds(3)
        /// How often the silence is checked.
        var tick: Duration = .seconds(1)
        /// At most this much audio waits while a connection opens.
        var backlogLimit: Duration = .seconds(20)
        /// After a failed reopen, the next try waits this long, doubling.
        var retryPause: Duration = .seconds(1)
        /// This many failed reopens in a row end the session.
        var retryLimit = 5
    }

    /// RMS above this counts as speech when the detector cannot tell
    /// (about -40 dBFS: a voice into a headset or laptop microphone, not a
    /// quiet room).
    static let fallbackSpeechLevel: Float = 0.01

    private enum Link {
        case open(SpeechToSpeechSession)
        case opening
        case released
        case ended
    }

    nonisolated let events: AsyncStream<SpeechToSpeechEvent>
    nonisolated let inputSampleRate: Int
    private let continuation: AsyncStream<SpeechToSpeechEvent>.Continuation
    private let openProvider: @Sendable () async throws -> SpeechToSpeechSession
    private let detector: VoiceSpeechDetecting?
    private let timing: Timing
    private var link: Link
    /// The connection whose events are passed on.
    private var currentID: ObjectIdentifier?
    private var held: [Data] = []
    private var heldBytes = 0
    private var lastSpeech = ContinuousClock.now
    private var lastOutput: ContinuousClock.Instant?
    private var ending = false
    private var ticker: Task<Void, Never>?
    private var failedReopens = 0
    /// Which reopen is current: a late result of an older one changes nothing.
    private var attempt = 0
    private var nextReopen = ContinuousClock.now

    /// Opens the first connection; throws what the provider throws.
    static func open(detector: VoiceSpeechDetecting?, timing: Timing = Timing(),
                     provider: @escaping @Sendable () async throws -> SpeechToSpeechSession) async throws -> SpeechGatedSession {
        let first = try await provider()
        // The detector hears 16 kHz only; another rate falls back to the level.
        let usable = first.inputSampleRate == SileroSpeechDetector.sampleRate ? detector : nil
        let gated = SpeechGatedSession(first: first, detector: usable, timing: timing, provider: provider)
        await gated.begin(first)
        return gated
    }

    private init(first: SpeechToSpeechSession, detector: VoiceSpeechDetecting?, timing: Timing,
                 provider: @escaping @Sendable () async throws -> SpeechToSpeechSession) {
        (events, continuation) = AsyncStream.makeStream(of: SpeechToSpeechEvent.self)
        inputSampleRate = first.inputSampleRate
        openProvider = provider
        self.detector = detector
        self.timing = timing
        link = .open(first)
    }

    private func begin(_ first: SpeechToSpeechSession) {
        forward(first)
        let tick = timing.tick
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: tick)
                await self?.releaseIfQuiet()
            }
        }
    }

    func sendAudio(_ pcm: Data) async {
        guard !ending else { return }
        var speech: Bool? = nil
        if let detector { speech = await detector.speaking(after: pcm) }
        // Until the detector can tell, the level decides: Voice never goes
        // deaf, and a missing model never keeps the connection open for good.
        let speaking = speech ?? (PCM16.rms(pcm) > Self.fallbackSpeechLevel)
        if speaking { lastSpeech = .now }
        guard !ending else { return }
        switch link {
        case .open(let session):
            await session.sendAudio(pcm)
        case .opening:
            hold(pcm, keeping: timing.backlogLimit)
        case .released:
            hold(pcm, keeping: timing.preroll)
            if speaking && ContinuousClock.now >= nextReopen { wake() }
        case .ended:
            break
        }
    }

    func endInput() async {
        guard !ending else { return }
        ending = true
        switch link {
        case .open(let session):
            await session.endInput()
        case .opening:
            // `opened` sends what is held, then ends.
            break
        case .released:
            end(.closed)
        case .ended:
            break
        }
    }

    func close() async {
        var current: SpeechToSpeechSession?
        if case .open(let session) = link { current = session }
        ending = true
        end(.closed)
        await current?.close()
    }

    // MARK: Connections

    private func wake() {
        link = .opening
        attempt += 1
        let mine = attempt
        continuation.yield(.resuming)
        let provider = openProvider
        Task { [weak self] in
            do {
                let session = try await provider()
                guard let self else { await session.close(); return }
                await self.opened(session, attempt: mine)
            } catch {
                await self?.wakeFailed(error, attempt: mine)
            }
        }
    }

    private func isOpening(_ mine: Int) -> Bool {
        if case .opening = link { return mine == attempt }
        return false
    }

    private func opened(_ session: SpeechToSpeechSession, attempt mine: Int) async {
        guard isOpening(mine) else {
            await session.close()
            return
        }
        currentID = ObjectIdentifier(session)
        forward(session)
        continuation.yield(.resumed)
        // Held audio first, in order; chunks arriving meanwhile join the queue.
        while !held.isEmpty {
            let chunk = held.removeFirst()
            heldBytes -= chunk.count
            await session.sendAudio(chunk)
            if case .ended = link {
                await session.close()
                return
            }
        }
        // The connection may have closed while the held audio went out (and
        // speech may already be opening the next one).
        guard isOpening(mine) else { return }
        link = .open(session)
        lastSpeech = .now
        failedReopens = 0
        if ending { await session.endInput() }
    }

    private func wakeFailed(_ error: Error, attempt mine: Int) {
        guard isOpening(mine) else { return }
        let failure = error as? SpeechTranslationFailure ?? .connectionLost
        failedReopens += 1
        // Stopped while it opened: nothing to report.
        if ending { end(.closed); return }
        guard Self.retries(failure), failedReopens < timing.retryLimit else {
            end(.failed(failure))
            return
        }
        // Rest again and keep the latest audio; the next speech tries again.
        let pause = timing.retryPause * (1 << min(failedReopens - 1, 4))
        nextReopen = .now + pause
        link = .released
        trim(keeping: timing.preroll)
        continuation.yield(.released)
    }

    /// A network hiccup is worth another try; a key, credit or language
    /// problem is not.
    static func retries(_ failure: SpeechTranslationFailure) -> Bool {
        switch failure {
        case .connectionLost, .busy, .provider: return true
        case .refusedKey, .noCredit, .unsupportedLanguage, .permissionDenied, .modelUnavailable: return false
        }
    }

    private func releaseIfQuiet() async {
        guard !ending, case .open(let session) = link else { return }
        let now = ContinuousClock.now
        guard now - lastSpeech >= timing.hold else { return }
        if let lastOutput, now - lastOutput < timing.outputQuiet { return }
        link = .released
        currentID = nil
        held = []
        heldBytes = 0
        continuation.yield(.released)
        await session.close()
    }

    private func forward(_ session: SpeechToSpeechSession) {
        let id = ObjectIdentifier(session)
        if currentID == nil { currentID = id }
        Task { [weak self] in
            for await event in session.events {
                await self?.relay(event, from: id)
            }
        }
    }

    /// A released connection's late events are dropped.
    private func relay(_ event: SpeechToSpeechEvent, from id: ObjectIdentifier) {
        guard id == currentID else { return }
        switch event {
        case .closed:
            if ending {
                end(.closed)
            } else {
                // The provider ended on its own: wait for the next speech.
                link = .released
                currentID = nil
                continuation.yield(.released)
            }
        case .failed:
            end(event)
        case .audio:
            lastOutput = .now
            continuation.yield(event)
        default:
            continuation.yield(event)
        }
    }

    private func hold(_ pcm: Data, keeping limit: Duration) {
        held.append(pcm)
        heldBytes += pcm.count
        trim(keeping: limit)
    }

    private func trim(keeping limit: Duration) {
        let seconds = Double(limit.components.seconds) + Double(limit.components.attoseconds) / 1e18
        let limitBytes = Int(seconds * Double(inputSampleRate)) * 2
        while heldBytes > limitBytes, held.count > 1 {
            heldBytes -= held.removeFirst().count
        }
    }

    private func end(_ event: SpeechToSpeechEvent) {
        if case .ended = link { return }
        link = .ended
        currentID = nil
        ticker?.cancel()
        held = []
        heldBytes = 0
        continuation.yield(event)
        continuation.finish()
    }
}
