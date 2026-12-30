import Accelerate
import FluidAudio
import Foundation
import os.log

/// Decode seam over FluidAudio's Parakeet `AsrManager`, so the session and the
/// batch path can be driven (and tested) without the Core ML model.
///
/// `decode` is a self-contained pass over `samples` with a fresh decoder
/// state. The on-stop final (the whole take) and the live partials (a bounded
/// trailing window) both use it, so a partial can never corrupt the final.
protocol OnDeviceSpeechDecoding: Sendable {
    func decode(samples: [Float], language: String?) async throws -> String
    func decodeFinal(samples: [Float], language: String?, terms: [String]) async throws -> String
    /// Starts loading the model (or joins the load in progress) without
    /// waiting for it.
    func prepareModel() async
    /// Whether a decode can start without loading the model first.
    func modelIsLoaded() async -> Bool
    func pinModel() async -> OnDeviceSpeechPin?
}

extension OnDeviceSpeechDecoding {
    func decodeFinal(samples: [Float], language: String?, terms: [String]) async throws -> String {
        try await decode(samples: samples, language: language)
    }
    func prepareModel() async {}
    func modelIsLoaded() async -> Bool { true }
    func pinModel() async -> OnDeviceSpeechPin? { nil }
}

/// Production decoder: one stateless full-buffer pass per call. An `actor`, so
/// Core ML inference runs off the main actor. The session serialises calls.
///
/// Ultra decodes fixed-size windows. FluidAudio's batch reuse cache is for
/// identical, completed windows, not the changing tail shown during speech.
// WHY: .project-docs/decisions/2026-12-24-parakeet-ultra.md
actor ParakeetSpeechDecoder: OnDeviceSpeechDecoding {
    /// How long a take waits, after the key is released, for a model that is
    /// still loading. Past it the take ends with Retry and the load goes on.
    // WHY: .project-docs/decisions/2026-11-28-on-device-model-preparation.md
    static let takePreparationWait: Duration = .seconds(45)
    /// The batch rung and Retry: under `BatchRecoveryDeadline` (30 s), so
    /// the take ends with the model's own reason, not a generic timeout.
    static let batchPreparationWait: Duration = .seconds(20)

    private let store: any OnDeviceSpeechModelManaging
    private let preparationWait: Duration?

    init(
        store: any OnDeviceSpeechModelManaging = OnDeviceSpeechModelStore.shared,
        preparationWait: Duration? = ParakeetSpeechDecoder.takePreparationWait
    ) {
        self.store = store
        self.preparationWait = preparationWait
    }

    nonisolated func prepareModel() async {
        let store = self.store
        Task(priority: .userInitiated) { await store.prepare() }
    }

    nonisolated func pinModel() async -> OnDeviceSpeechPin? { await store.pinModel() }

    nonisolated func modelIsLoaded() async -> Bool {
        await store.isLoaded()
    }

    func decode(samples: [Float], language: String?) async throws -> String {
        try await decodeFinal(samples: samples, language: language, terms: [])
    }

    func decodeFinal(samples: [Float], language: String?, terms: [String]) async throws -> String {
        let vocabulary = Self.vocabulary(terms)
        let manager = try await store.acquire(within: preparationWait, vocabulary: vocabulary)
        do {
            var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            try Task.checkCancellation()
            let result = try await manager.transcribe(
                samples, decoderState: &state, language: Self.scriptFilter(for: language)
            )
            await store.release()
            return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            await store.release()
            throw error
        }
    }

    /// Skip entries the TDT decoder cannot use. FluidAudio emits aliases
    /// as written, so pass only the user's preferred spelling.
    nonisolated static func vocabulary(_ terms: [String]) -> [CustomVocabularyTerm] {
        var seen = Set<String>()
        return terms.prefix(VocabularyCache.maxTermCount).compactMap { raw in
            let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard term.count <= VocabularyCache.maxTermLength,
                  term.filter({ !$0.isWhitespace }).count >= 3,
                  seen.insert(term.lowercased()).inserted else { return nil }
            return CustomVocabularyTerm(text: term)
        }
    }

    /// FluidAudio's `language` is a script filter, not a hint: it drops tokens
    /// of the other script. A Latin-script language keeps it (it stops a
    /// Polish or Czech take drifting into Cyrillic). A Cyrillic-script one
    /// passes nothing, so a Russian speaker's English terms can stay Latin.
    nonisolated static func scriptFilter(for code: String?) -> Language? {
        guard let primary = code?.split(separator: "-").first?.lowercased(),
              let language = Language(rawValue: primary), language.script == .latin
        else { return nil }
        return language
    }
}

@MainActor
final class OnDeviceTranscriptionSession: StreamingSessionRunning {
    var onTranscriptUpdate: ((String) -> Void)?
    /// The same partials, plus whether the decoded window no longer starts at
    /// the beginning of the take (audio past `partialWindowSamples`). For
    /// `drop_live`, which keeps the start of a long take in a client's field.
    // WHY: .project-docs/decisions/2026-11-24-drop-live-for-dictation-clients.md
    var onTranscriptWindow: ((String, Bool) -> Void)?
    /// The key was released and the model is still loading: the take waits
    /// for it (at most `ParakeetSpeechDecoder.takePreparationWait`). Lets the
    /// island say so instead of showing "listening…".
    // WHY: .project-docs/decisions/2026-11-28-on-device-model-preparation.md
    var onPreparingModel: (() -> Void)?

    private nonisolated static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "on-device-speech")

    /// New audio (in PCM16 bytes) accumulated before a partial decode runs.
    /// 16 kHz mono PCM16 = 32_000 bytes/s, so 25_600 bytes ≈ 800 ms cadence.
    /// Each partial is a bounded-window full re-decode (see
    /// `partialWindowSamples`), so the per-tick cost is roughly constant but
    /// non-trivial (a padded-to-15 s encoder pass); ~800 ms gives that decode
    /// comfortable headroom to finish before the next tick on Apple Silicon.
    /// A slow decoder skips intermediate ticks and reads the newest window.
    /// Four 120 ms chunks give the first words a head start. A steady
    /// background can defer one pass after two unchanged previews.
    private static let firstPreviewBytes = 15_360
    private nonisolated static let partialByteStride = 25_600  // ~800 ms @ 16 kHz PCM16

    nonisolated static func previewStride(after elapsed: Duration) -> Int {
        elapsed > .milliseconds(400) ? 2 * partialByteStride : partialByteStride
    }

    /// Trailing window (in samples) re-decoded for each live partial. Kept
    /// strictly below FluidAudio's single-chunk threshold (`maxModelSamples`
    /// 240_000 / 15 s) so every partial stays on the constant-cost single-chunk
    /// encoder path and never falls into the O(buffer) `ChunkProcessor`
    /// multi-chunk path (the source of a ~6 s lag and a pegged core).
    /// 224_000 (~14 s) leaves margin for frame-alignment padding
    /// (`frameAlignedAudio` rounds up to the next 1280-sample frame). For
    /// dictations under this length the partial is the WHOLE growing transcript;
    /// for longer ones the island shows a correct, growing transcript of roughly
    /// the last ~14 s — fine for a display-only ticker. The on-stop final always
    /// re-decodes the entire captured buffer.
    /// Internal (not private) so the streaming regression test can assert the
    /// fed window is capped at this value.
    static let partialWindowSamples = 224_000  // ~14 s @ 16 kHz, < 240k

    /// Characters at the end of a partial that must differ for it to count as
    /// new live text.
    private static let stableTailLength = 32

    private enum Signal {
        case stop
        case cancel
        case failure(StreamingSessionError)
    }

    private let audioEngine: any StreamingAudioSourcing
    private let decoder: any OnDeviceSpeechDecoding
    private let languageCode: String?
    private let vocabulary: [String]

    private var drainTask: Task<Void, Never>?
    private var partialTask: Task<Void, Never>?
    private var finalTask: Task<String, Error>?
    private var cancelRequested = false
    /// Whether the model was in memory when the take began. An empty result
    /// from a model that loaded during the take is not trusted as silence.
    private var modelLoadedAtStart = true
    private var failureWatchTask: Task<Void, Never>?
    private var signalContinuation: CheckedContinuation<Signal, Never>?
    private var pendingSignal: Signal?

    /// Latest partial transcript emitted, used to suppress duplicate emits: a
    /// partial is forwarded to the island only when its text DIFFERS from this
    /// (emit-on-change). Length is deliberately NOT compared — the trailing
    /// window scrolls once speech exceeds it, so newer text is often shorter,
    /// and a length-monotonic guard would freeze the ticker.
    private var lastEmittedPartial: String = ""

    /// Every chunk of the take, kept by the session itself: the engine's turn
    /// buffer stops at 20 MB (about 11 minutes), and the pasted text must
    /// cover a longer take too.
    private var streamed = Data()
    private var bytesSinceLastDecode = 0
    private var hasNewSignal = false
    // TinyASR often has no words at 480 ms. Try the next capture packet
    // until the first text or the ordinary second preview at 1.32 s.
    // WHY: docs/decisions/2026-12-30-tinyasr-drop.md
    private static let capturePacketBytes = 3_840
    private var openingRetries: Int
    private var nextPreviewBytes = firstPreviewBytes
    private var previewActivity = OnDevicePreviewActivity()

    // Both forms of backoff wait for 1.6 s of new audio, rounded up to a packet.
    private var previewDue: Bool {
        let minimum = previewActivity.canDefer && nextPreviewBytes != Self.capturePacketBytes
            ? 2 * Self.partialByteStride : nextPreviewBytes
        return hasNewSignal && bytesSinceLastDecode >= minimum
    }

    /// Set by `stop()`: chunks still in the stream are kept, but no further
    /// partial is decoded, so the final pass starts at once.
    private var stopping = false

    init(
        audioEngine: any StreamingAudioSourcing = StreamingAudioEngine(),
        decoder: any OnDeviceSpeechDecoding = ParakeetSpeechDecoder(),
        language: String?,
        vocabulary: [String] = [],
        fastFirstWords: Bool = false
    ) {
        openingRetries = fastFirstWords ? 7 : 0
        self.vocabulary = vocabulary
        self.audioEngine = audioEngine
        self.decoder = decoder
        self.languageCode = language
    }

    func run() async -> StreamingSessionResult {
        do {
            try audioEngine.start()
        } catch {
            os_log(
                "on-device speech: audio engine start failed: %{public}@",
                log: Self.log,
                type: .error,
                String(describing: error)
            )
            return .failed(.transportFailed)
        }

        // Load the model while the user speaks: after a launch, an idle
        // unload or a fresh download it is not in memory yet.
        let decoder = self.decoder
        let pin = await decoder.pinModel()
        defer { withExtendedLifetime(pin) {} }
        modelLoadedAtStart = await decoder.modelIsLoaded()
        Task { await decoder.prepareModel() }

        // Drain even while a preview is decoding. Only the live window may
        // skip intermediate audio, never the full take or the release tail.
        drainTask = Task(priority: .utility) { [weak self, audioEngine] in
            for await chunk in audioEngine.chunks {
                guard let self, !Task.isCancelled else { return }
                self.ingest(chunk)
            }
        }

        failureWatchTask = Task { [weak self, audioEngine] in
            for await _ in audioEngine.failures {
                await MainActor.run {
                    self?.signal(.failure(.audioEngineFailed))
                }
                break
            }
        }

        let signal = await nextSignal()
        switch signal {
        case .cancel:
            await teardown()
            return .cancelled
        case .failure(let error):
            await teardown()
            return .failed(error)
        case .stop:
            await drainTask?.value
            guard !cancelRequested else {
                await teardown()
                return .cancelled
            }
            failureWatchTask?.cancel()
            let pcm = takeAudio()
            let final = Task { @MainActor [weak self] () async throws -> String in
                guard let self else { throw CancellationError() }
                return try await self.transcribe(pcm: pcm)
            }
            finalTask = final
            do {
                let text = try await final.value
                finalTask = nil
                guard !cancelRequested else {
                    await teardown()
                    return .cancelled
                }
                onTranscriptUpdate?(text)
                await teardown()
                return .transcript(text)
            } catch {
                finalTask = nil
                await teardown()
                if cancelRequested { return .cancelled }
                os_log(
                    "on-device speech failed: %{public}@",
                    log: Self.log,
                    type: .error,
                    OnDeviceSpeechModelStore.describe(error)
                )
                return .failed(Self.sessionError(for: error))
            }
        }
    }

    /// Any 100 ms of the take louder than about -34 dBFS: speech, not a
    /// silent room or digital silence.
    nonisolated static func hasSpeechLevelAudio(_ pcm: Data, threshold: Float = 0.02) -> Bool {
        hasSpeechLevelAudio(floatSamples(fromPCM16LittleEndian: pcm), threshold: threshold)
    }

    private nonisolated static func hasSpeechLevelAudio(_ samples: [Float], threshold: Float = 0.02) -> Bool {
        let window = 1_600
        guard samples.count >= window else { return false }
        var start = 0
        while start + window <= samples.count {
            var sum: Float = 0
            for index in start..<(start + window) { sum += samples[index] * samples[index] }
            if (sum / Float(window)).squareRoot() > threshold { return true }
            start += window
        }
        return false
    }

    nonisolated static func sessionError(for error: Error) -> StreamingSessionError {
        switch error as? OnDeviceSpeechError {
        case .modelPreparing: return .localModelPreparing
        case .modelLoadFailed, .modelNotDownloaded: return .localModelFailed
        case .modelNoText: return .localModelNoText
        case .noAudio, .none: return .transportFailed
        }
    }

    func stop() async {
        stopping = true
        partialTask?.cancel()
        audioEngine.finish()
        // The release tail drains in parallel with any non-interruptible
        // Core ML call. That call signals stop on return. Until then Escape
        // can still resume run() directly, without waiting for the preview.
        if partialTask == nil { signal(.stop) }
    }

    func cancel() async {
        cancelRequested = true
        partialTask?.cancel()
        audioEngine.stop()
        finalTask?.cancel()
        signal(.cancel)
    }

    func capturedAudioPCM16() -> Data {
        takeAudio()
    }

    /// The whole take: the session's own copy of the stream, or the engine's
    /// turn buffer when that holds more (a source that tees without streaming).
    private func takeAudio() -> Data {
        let captured = audioEngine.capturedPCM16()
        return streamed.count >= captured.count ? streamed : captured
    }

    private func ingest(_ chunk: Data) {
        streamed.append(chunk)
        guard !stopping, !cancelRequested else { return }
        bytesSinceLastDecode += chunk.count
        // Voice isolation can deliver long runs of digital silence. Skip
        // those preview passes only. Even the quietest nonzero sample counts,
        // and the complete unmodified PCM still reaches the final pass.
        if !hasNewSignal {
            hasNewSignal = chunk.withUnsafeBytes { $0.contains { $0 != 0 } }
        }
        previewActivity.observe(chunk)
        guard previewDue, partialTask == nil else { return }
        partialTask = Task(priority: .utility) { [weak self] in
            await self?.runPartials()
        }
    }

    /// The byte count, not a queue of windows, records pending work. When
    /// inference falls behind, the next pass reads the latest audio once.
    private func runPartials() async {
        defer {
            partialTask = nil
            if stopping && !cancelRequested { signal(.stop) }
        }
        while !Task.isCancelled, previewDue {
            let ready = await decoder.modelIsLoaded()
            bytesSinceLastDecode = 0
            let canRetry = openingRetries > 0
            if canRetry { openingRetries -= 1 }
            nextPreviewBytes = canRetry ? Self.capturePacketBytes : Self.partialByteStride
            guard ready, !Task.isCancelled else { return }
            hasNewSignal = false
            let window = partialWindow()
            let start = ContinuousClock.now
            await emitPartial(pcm: window.pcm, shifted: window.shifted)
            // Back off one interval when the preview consumed over half of
            // its budget. The next fast pass restores the normal cadence.
            let elapsed = start.duration(to: .now)
            if !lastEmittedPartial.isEmpty || elapsed > .milliseconds(120) {
                openingRetries = 0
                nextPreviewBytes = Self.previewStride(after: elapsed)
            }
        }
    }

    private func partialWindow() -> (pcm: Data, shifted: Bool) {
        let audio = streamed
        let start = max(audio.startIndex, audio.endIndex - Self.partialWindowSamples * 2)
        // A slice would retain the entire backing store across an await and
        // make the next append copy the whole take. Copy only the bounded tail.
        return (audio.subdata(in: start..<audio.endIndex), start > audio.startIndex)
    }

    private func emitPartial(pcm: Data, shifted: Bool) async {
        do {
            let text = try await Self.decodePCM(pcm, decoder: decoder, language: languageCode)
            guard !Task.isCancelled, !stopping, !cancelRequested else { return }
            let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            // Emit when the END of the text changes. Past 14 s the window
            // scrolls: older words fall off the front on every tick, also
            // while the speaker is silent. Comparing whole strings would keep
            // "changing" the live text through a pause, which erases the
            // ticker and holds Drop auto-stop (it waits for the transcript to
            // stop changing). New speech always changes the tail. Length is
            // not compared: a scrolled window is often shorter.
            let changed = !trimmed.isEmpty &&
                trimmed.suffix(Self.stableTailLength) != lastEmittedPartial.suffix(Self.stableTailLength)
            previewActivity.decoded(textChanged: changed)
            guard changed else { return }
            lastEmittedPartial = trimmed
            onTranscriptUpdate?(trimmed)
            onTranscriptWindow?(trimmed, shifted)
        } catch {
            // Partials are best-effort; the final decode on stop is the
            // authority. Never surface a partial failure to the user.
            previewActivity = OnDevicePreviewActivity()
        }
    }

    private func transcribe(pcm: Data) async throws -> String {
        try Task.checkCancellation()
        if pcm.count >= 9_600, !(await decoder.modelIsLoaded()) {
            try Task.checkCancellation()
            os_log("on-device take: waiting for the model samples=%{public}d",
                   log: Self.log, type: .info, pcm.count / 2)
            onPreparingModel?()
        }
        return try await Self.decodePCM(
            pcm, decoder: decoder, language: languageCode,
            finalVocabulary: vocabulary, checkEmptyResult: !modelLoadedAtStart
        )
    }

    /// Convert off the main actor, including long final takes. A cold model
    /// that returned nothing can reuse the same samples for the speech check.
    private nonisolated static func decodePCM(
        _ pcm: Data, decoder: any OnDeviceSpeechDecoding, language: String?,
        finalVocabulary: [String]? = nil, checkEmptyResult: Bool = false
    ) async throws -> String {
        try Task.checkCancellation()
        let samples = floatSamples(fromPCM16LittleEndian: pcm)
        try Task.checkCancellation()
        // Parakeet rejects audio shorter than 0.3 s.
        let started = ContinuousClock.now
        let text: String
        if samples.count < 4_800 {
            text = ""
        } else if let finalVocabulary {
            text = try await decoder.decodeFinal(samples: samples, language: language, terms: finalVocabulary)
        } else {
            text = try await decoder.decode(samples: samples, language: language)
        }
        os_log("on-device decode: final=%{public}d samples=%{public}d ms=%{public}d",
               log: Self.log, type: .debug, finalVocabulary == nil ? 0 : 1, samples.count,
               OnDeviceSpeechModelStore.milliseconds(since: started))
        try Task.checkCancellation()
        // WHY: .project-docs/decisions/2026-11-28-on-device-model-preparation.md
        if checkEmptyResult, text.isEmpty, hasSpeechLevelAudio(samples) {
            throw OnDeviceSpeechError.modelNoText
        }
        return text
    }

    private func nextSignal() async -> Signal {
        if let pendingSignal {
            self.pendingSignal = nil
            return pendingSignal
        }
        return await withCheckedContinuation { continuation in
            signalContinuation = continuation
        }
    }

    private func signal(_ signal: Signal) {
        if let continuation = signalContinuation {
            signalContinuation = nil
            continuation.resume(returning: signal)
        } else {
            pendingSignal = signal
        }
    }

    private func teardown() async {
        failureWatchTask?.cancel()
        drainTask?.cancel()
        partialTask?.cancel()
        audioEngine.stop()
        signalContinuation = nil
        pendingSignal = nil
    }

    nonisolated static func floatSamples(fromPCM16LittleEndian data: Data) -> [Float] {
        let count = data.count / 2
        guard count > 0 else { return [] }
        return data.withUnsafeBytes { bytes in
            // PCM is little-endian on both macOS architectures. A Data
            // slice may start on an odd byte, which vDSP cannot assume.
            guard let base = bytes.baseAddress,
                  Int(bitPattern: base).isMultiple(of: MemoryLayout<Int16>.alignment) else {
                return (0..<count).map { index in
                    Float(bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)) / Float(Int16.max)
                }
            }
            return [Float](unsafeUninitializedCapacity: count) { output, initializedCount in
                let samples = bytes.bindMemory(to: Int16.self)
                let result = output.baseAddress!
                vDSP_vflt16(samples.baseAddress!, 1, result, 1, vDSP_Length(count))
                var scale = Float(Int16.max)
                vDSP_vsdiv(result, 1, &scale, result, 1, vDSP_Length(count))
                initializedCount = count
            }
        }
    }
}

extension StreamingSessionError {
    /// The on-device model's own reason, for the delivery ladder: retrying
    /// the same model at once cannot help, so the take ends with Retry.
    var onDeviceModelError: OnDeviceSpeechError? {
        switch self {
        case .localModelPreparing: return .modelPreparing
        case .localModelFailed: return .modelLoadFailed
        case .localModelNoText: return .modelNoText
        default: return nil
        }
    }
}
