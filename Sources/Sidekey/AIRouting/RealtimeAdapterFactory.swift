import Foundation

/// Builds the real-time transcription adapter of a route's own provider. It
/// only builds: no socket opens until the adapter does.
enum RealtimeAdapterFactory {
    /// Runtime only. Synthetic model probes deliberately use `make` below.
    /// On this Mac costs nothing and records no Costs row.
    static func makeMetered(_ route: ResolvedRoute) throws -> BYOKTranscriptionAdapter {
        let adapter = try make(route)
        if route.account == .thisMac { return adapter }
        return AIUsageMeteredAdapter(adapter: adapter, context: AIUsageContext(route))
    }

    static func make(_ route: ResolvedRoute) throws -> BYOKTranscriptionAdapter {
        switch route.account {
        case .soniox:
            return SonioxBYOKAdapter(apiKey: try requiredKey(route), model: route.model)
        case .deepgram:
            return DeepgramBYOKAdapter(apiKey: try requiredKey(route), model: route.model)
        case .elevenLabs:
            // Subtitles have no take to end: Scribe commits each phrase at a
            // pause. Every take-based feature keeps its manual commit.
            // WHY: .project-docs/decisions/2026-11-21-subtitle-phrase-pairs.md
            return ElevenLabsBYOKAdapter(apiKey: try requiredKey(route), model: route.model,
                                         commit: route.feature == .subtitlesAudio ? .subtitles : .manual)
        case .server:
            // No default host: a server without a usable address fails here
            // instead of reaching any other host.
            guard let url = BYOKRealtimeURL.openAIRealtime(baseURL: route.server?.baseURL) else {
                throw FeatureRouteError.invalidBaseURL(route.feature)
            }
            return OpenAIRealtimeAdapter(apiKey: route.apiKey ?? "", url: url, model: route.model)
        case .thisMac:
            if route.model == TinyASRSupport.modelID {
                #if WHYTAP_OWNER_TINYASR && arch(arm64)
                guard TinyASRSupport.supports(route.feature) else { throw FeatureRouteError.notSet(route.feature) }
                // The resolver checked TinyASR's package. The default file
                // check belongs to Parakeet, which need not be installed.
                return OnDeviceStreamingAdapter(feature: route.feature, livePartials: route.feature != .meetings,
                                                readiness: .ready, decoder: TinyASRDecoder.shared,
                                                normalizeLanguage: TinyASRSupport.languageCode)
                #else
                throw FeatureRouteError.missingKey(route.feature)
                #endif
            }
            // Not a socket: the model on this Mac behind the adapter contract,
            // for Subtitles audio and Meetings. Drop, Agent voice and Voice
            // search get their own session from `TranscriptionSessionFactory`.
            // WHY: .project-docs/decisions/2026-11-21-on-device-everywhere.md
            return OnDeviceStreamingAdapter(feature: route.feature, livePartials: route.feature != .meetings)
        case .openAI:
            // OpenAI's own host, explicitly, on the shared OpenAI key.
            // WHY: .project-docs/decisions/2026-11-22-openai-speech-provider.md
            return OpenAIRealtimeAdapter(apiKey: try requiredKey(route), url: BYOKRealtimeURL.openAIHosted,
                                         model: route.model, dialect: .openAI,
                                         isFastDictation: route.feature == .dropFast)
        case .openRouter, .anthropic:
            // OpenRouter and Anthropic serve text models only.
            throw FeatureRouteError.notSet(route.feature)
        }
    }

    /// The resolver always supplies a hosted provider's key; this keeps a
    /// hand-built route without one from opening a keyless connection.
    private static func requiredKey(_ route: ResolvedRoute) throws -> String {
        guard let key = route.apiKey, !key.isEmpty else { throw FeatureRouteError.missingKey(route.feature) }
        return key
    }
}
