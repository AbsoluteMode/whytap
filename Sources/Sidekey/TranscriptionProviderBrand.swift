import Foundation

/// Small presentation descriptor for a recording-source brand mark. Despite
/// the name (kept for source compatibility) it now covers any source the
/// Dynamic Island breathing ticker can show during a voice turn: transcription
/// providers (drop dictation), the user's agent CLI (Codex / Claude Code), and
/// Google search. The same value can render in Settings rows or in the island.
struct TranscriptionProviderBrand: Equatable, Sendable {
    let assetName: String?
    let systemName: String?
    let label: String
    var modelBrand: AgentModelBrand? = nil

    init(assetName: String, label: String) {
        self.assetName = assetName
        self.systemName = nil
        self.label = label
    }

    init(systemName: String, label: String) {
        self.assetName = nil
        self.systemName = systemName
        self.label = label
    }

    static func byok(_ provider: BYOKProvider) -> TranscriptionProviderBrand {
        switch provider {
        case .openAI:
            return .openAI
        case .selfHosted:
            return TranscriptionProviderBrand(systemName: "server.rack", label: "Self-hosted")
        case .deepgram:
            return TranscriptionProviderBrand(assetName: "deepgram", label: "Deepgram")
        case .soniox:
            return TranscriptionProviderBrand(assetName: "soniox", label: "Soniox")
        case .elevenLabs:
            return TranscriptionProviderBrand(assetName: "elevenlabs", label: "ElevenLabs")
        }
    }

    /// Settings and Case draw a hollow ring. The voice ticker uses the
    /// system circle only when there is no model author to identify.
    static let whytapAgent = TranscriptionProviderBrand(systemName: "circle", label: "Whytap Agent")

    /// Compatibility fallback when no model route is supplied.
    static func agent(_ provider: CLIProviderID) -> TranscriptionProviderBrand {
        agent(provider, route: nil)
    }

    static func agent(_ provider: CLIProviderID, route: FeatureRoute?) -> TranscriptionProviderBrand {
        switch provider {
        case .codex:
            return TranscriptionProviderBrand(assetName: "codex", label: "Codex")
        case .claude:
            return TranscriptionProviderBrand(assetName: "claude-code", label: "Claude Code")
        case .native:
            if let route, let model = AgentModelBrand.resolve(route) {
                var brand = TranscriptionProviderBrand(assetName: model.assetName, label: model.label)
                brand.modelBrand = model
                return brand
            }
            if route?.account == .openRouter { return .openRouter }
            return .whytapAgent
        case .opencode:
            return TranscriptionProviderBrand(systemName: "terminal", label: "OpenCode")
        }
    }

    /// Brand shown in the island breathing ticker during Google voice search
    /// (Right Option hold).
    static let google = TranscriptionProviderBrand(assetName: "google", label: "Google")

    /// Brand shown while Drop's LLM cleanup runs directly through OpenRouter.
    static let openRouter = TranscriptionProviderBrand(assetName: "openrouter", label: "OpenRouter")

    /// One mark per provider: a route on OpenAI's or Anthropic's own API shows
    /// the bundled mark the Agent shows for that author's models.
    static let openAI = TranscriptionProviderBrand(
        assetName: AgentModelBrand.openai.assetName, label: "OpenAI")

    /// Brand of a route on Anthropic's own API (see `openAI`).
    static let anthropic = TranscriptionProviderBrand(
        assetName: AgentModelBrand.anthropic.assetName, label: "Anthropic")

    /// Brand shown while Drop's LLM cleanup runs through a custom
    /// OpenAI-compatible endpoint.
    static let customLLM = TranscriptionProviderBrand(systemName: "server.rack", label: "Custom LLM")

    /// Use the bundled artwork only. Server model IDs are local display hints.
    static func serverLLM(_ route: FeatureRoute?, for feature: AIFeature,
                          fallback: Self = .customLLM) -> Self? {
        guard let route, case .server = route.account, ServerModel.Kind(feature) == .llm else { return nil }
        guard let author = AgentModelBrand.serverModel(route.model) else { return fallback }
        return Self(assetName: author.assetName, label: author.label)
    }

    /// Brand for the provider account a route runs on: the built-in
    /// providers keep their own mark, a server shows the rack symbol with the
    /// name the user gave it.
    @MainActor
    static func brand(for account: ProviderAccount, in routing: AIRoutingStore) -> TranscriptionProviderBrand {
        switch account {
        case .soniox:
            return TranscriptionProviderBrand(assetName: "soniox", label: "Soniox")
        case .deepgram:
            return TranscriptionProviderBrand(assetName: "deepgram", label: "Deepgram")
        case .elevenLabs:
            return TranscriptionProviderBrand(assetName: "elevenlabs", label: "ElevenLabs")
        case .openRouter:
            return .openRouter
        case .openAI:
            return .openAI
        case .anthropic:
            return .anthropic
        case .thisMac:
            return TranscriptionProviderBrand(systemName: "laptopcomputer", label: "On this Mac")
        case .server(let id):
            return TranscriptionProviderBrand(systemName: "server.rack", label: routing.server(id)?.name ?? "Server")
        }
    }

    /// Brand of the provider the current Drop take runs on: the route the take
    /// latched when it began, so a mode switch mid-take does not change it.
    /// `nil` when the take had no route (Not set).
    @MainActor
    static func currentDrop(take: DropTake? = nil, routing: AIRoutingStore? = nil) -> TranscriptionProviderBrand? {
        let routing = routing ?? .shared
        guard let route = (take ?? .shared).route else { return nil }
        return brand(for: route.account, in: routing)
    }

    /// The text provider for a regular Smart take or a verified Edit.
    @MainActor
    static func currentDropCleanup(routing: AIRoutingStore? = nil, take: DropTake? = nil) -> TranscriptionProviderBrand? {
        let routing = routing ?? .shared
        if (take ?? .shared).textFeature == .dropEdit {
            return routing.route(for: .dropEdit).map { brand(for: $0.account, in: routing) }
        }
        guard let route = routing.route(for: .dropSmartCleanup) else { return nil }
        let provider = brand(for: route.account, in: routing)
        return serverLLM(route, for: .dropSmartCleanup, fallback: provider) ?? provider
    }
}
