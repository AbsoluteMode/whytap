import Foundation

/// Opens a real-time transcription session on the route of the feature that
/// asks for it: the feature's own provider account, model and key. A feature
/// that is Not set, or whose key is missing, fails with `FeatureRouteError`;
/// nothing is ever opened on another feature's provider.
@MainActor
struct TranscriptionSessionFactory {
    private let resolver: FeatureRouteResolver
    private let vocab: VocabularyCache
    private let makeAdapter: (ResolvedRoute) throws -> BYOKTranscriptionAdapter
    private let makeOnDeviceSession: @MainActor (String?, [String]) -> StreamingSessionRunning

    /// `vocab` defaults to the shared cache, looked up when the session is
    /// built: a literal `.shared` default does not compile for a main-actor
    /// value in Swift 5 mode.
    init(
        resolver: FeatureRouteResolver = FeatureRouteResolver(),
        vocab: VocabularyCache? = nil,
        makeAdapter: @escaping (ResolvedRoute) throws -> BYOKTranscriptionAdapter = RealtimeAdapterFactory.makeMetered,
        makeOnDeviceSession: @escaping @MainActor (String?, [String]) -> StreamingSessionRunning = {
            OnDeviceTranscriptionSession(language: $0, vocabulary: $1)
        }
    ) {
        self.resolver = resolver
        self.vocab = vocab ?? .shared
        self.makeAdapter = makeAdapter
        self.makeOnDeviceSession = makeOnDeviceSession
    }

    /// Build the session for `feature`. `resilient` enables degraded-turn batch
    /// recovery and must be `true` ONLY for the Drop flow; agent-voice and
    /// Google-search pass `false` so they can never resolve `.degraded` (their
    /// handlers treat it as a no-op, which would silently drop dictation).
    /// `endsOnlyByStop` marks a Drop auto-stop take: see the session's field.
    func make(
        feature: AIFeature,
        language: String?,
        resilient: Bool = false,
        endsOnlyByStop: Bool = false
    ) throws -> StreamingSessionRunning {
        let resolved = try resolveSpeech(feature: feature, language: language)
        return try build(resolved, feature: feature, language: language, resilient: resilient, endsOnlyByStop: endsOnlyByStop)
    }

    // Live segments a single voice-processed microphone into ordinary Agent
    // utterances. It must not open a second input tap or change providers.
    func makeLive(audio: any StreamingAudioSourcing, language: String?) throws -> StreamingSessionRunning {
        let route = try resolveSpeech(feature: .agentVoice, language: language)
        if route.account == .thisMac {
            return try localSession(route, language: language, liveAudio: audio)
        }
        return DirectProviderStreamingSession(audioEngine: audio, adapter: try makeAdapter(route),
            language: language, terms: vocab.terms, resilient: false, requiresConfirmedInput: true)
    }

    private func resolveSpeech(feature: AIFeature, language: String?) throws -> ResolvedRoute {
        guard let route = resolver.route(for: feature) else {
            throw FeatureRouteError.notSet(feature)
        }
        // The language check comes before the key: a model that cannot take
        // the input language is a setup problem whatever the key says.
        if route.account == .deepgram,
           let error = DeepgramLanguagePolicy.configurationError(model: route.model, language: language) {
            throw FeatureRouteError.invalidLanguageConfiguration(feature, error)
        }
        return try resolver.resolve(route, for: feature)
    }

    // Live must use the same model as a regular Agent voice take, with
    // the audio source supplied by the running Live session.
    private func localSession(_ route: ResolvedRoute, language: String?,
                              liveAudio: (any StreamingAudioSourcing)? = nil) throws -> StreamingSessionRunning {
        if route.model == TinyASRSupport.modelID {
            #if WHYTAP_OWNER_TINYASR && arch(arm64)
            guard TinyASRSupport.supportsLanguage(language) else {
                throw FeatureRouteError.invalidLanguageConfiguration(route.feature, .unsupportedTinyASRLanguage)
            }
            return OnDeviceTranscriptionSession(audioEngine: liveAudio ?? StreamingAudioEngine(),
                                                decoder: TinyASRDecoder.shared, language: language,
                                                vocabulary: vocab.terms,
                                                fastFirstWords: route.feature == .dropFast || route.feature == .dropSmart)
            #else
            throw FeatureRouteError.missingKey(route.feature)
            #endif
        }
        if let liveAudio {
            return OnDeviceTranscriptionSession(audioEngine: liveAudio, language: language, vocabulary: vocab.terms)
        }
        return makeOnDeviceSession(language, vocab.terms)
    }

    private func build(_ resolved: ResolvedRoute, feature: AIFeature, language: String?,
                       resilient: Bool, endsOnlyByStop: Bool) throws -> StreamingSessionRunning {
        // On this Mac: no adapter and no socket. The session keeps the take's
        // audio itself, so it never resolves `.degraded`.
        // WHY: .project-docs/decisions/2026-11-19-on-device-dictation.md
        if resolved.account == .thisMac {
            return try localSession(resolved, language: language)
        }
        let adapter = try makeAdapter(resolved)
        return DirectProviderStreamingSession(
            audioEngine: StreamingAudioEngine(realtimeDrop: feature == .dropFast || feature == .dropSmart),
            adapter: adapter,
            language: language,
            terms: vocab.terms,
            resilient: resilient,
            endsOnlyByStop: endsOnlyByStop
        )
    }
}
