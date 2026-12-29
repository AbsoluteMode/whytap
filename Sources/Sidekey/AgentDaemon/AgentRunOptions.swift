import Foundation

/// The Agent route. Custom servers are used only by the native runtime.
/// Capture the selected endpoint with the turn, without its credential.
enum OpenCodeModelProvider: Equatable, Sendable {
    case openRouter
    case openAI
    case anthropic
    case server(ServerEndpoint)

    var rawValue: String {
        switch self {
        case .openRouter: return "openrouter"
        case .openAI: return "openai"
        case .anthropic: return "anthropic"
        case .server: return "server"
        }
    }

    var usesChatCompletions: Bool {
        switch self {
        case .openRouter, .server: return true
        case .openAI, .anthropic: return false
        }
    }

    var displayName: String {
        switch self {
        case .openRouter: return "OpenRouter"
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .server(let endpoint): return endpoint.displayName
        }
    }

    /// The variable OpenCode reads the key from (`{env:…}` in its config).
    var keyEnvironmentName: String? {
        switch self {
        case .openRouter: return "OPENROUTER_API_KEY"
        case .openAI: return "OPENAI_API_KEY"
        case .anthropic: return "ANTHROPIC_API_KEY"
        case .server: return nil
        }
    }

    var account: ProviderAccount {
        switch self {
        case .openRouter: return .openRouter
        case .openAI: return .openAI
        case .anthropic: return .anthropic
        case .server(let endpoint): return .server(endpoint.id)
        }
    }

    @MainActor
    init?(account: ProviderAccount, routing: AIRoutingStore) {
        switch account {
        case .openRouter: self = .openRouter
        case .openAI: self = .openAI
        case .anthropic: self = .anthropic
        case .server(let id):
            guard let endpoint = routing.server(id) else { return nil }
            self = .server(endpoint)
        case .soniox, .deepgram, .elevenLabs, .thisMac: return nil
        }
    }
}

/// What OpenCode needs to know about a model its own snapshot lacks, taken from
/// the route's catalog (OpenRouter or Anthropic). Without it OpenCode treats the context as 0.
struct OpenCodeModelSpec: Equatable, Sendable {
    let toolCall: Bool
    let reasoning: Bool
    let contextLimit: Int
    let outputLimit: Int
}

/// An unattended, reading-only Codex turn (To-do's check).
// WHY: .project-docs/decisions/2026-11-30-todo-connectors.md
struct CodexReadOnlyRun: Equatable {
    /// Servers of the user's Codex configuration the turn may read.
    var chosen: [String]
    /// Every other server of that configuration.
    var off: [String]
}

/// Per-turn agent overrides chosen in Settings. A `nil` field means "send no
/// flag" (the CLI uses its own default). Codex controls are validated against
/// its model registry; absent capabilities leave controls to Codex.
/// Provider neutral: Claude ignores `serviceTier`.
struct AgentRunOptions: Equatable {
    /// Set only by the interactive Live session. Neither field is persisted.
    var liveTurn: AgentLiveTurn?
    var interruptedUtterance: String?
    /// Interactive navigation only. Never populated from a provider response.
    var panelRequest: AgentPanelRequest?
    /// Only explicit composer input, never persisted or inferred from history.
    var attachments: [AgentAttachment] = []
    var describeAttachmentsOnly = false
    var model: String?
    var effort: String?
    var serviceTier: String?
    var workingDirectory: URL?
    /// "Allow file edits and commands" (Features → Agent), mapped to each
    /// CLI's own permission flags by `AgentHarnessFlags`.
    var allowActions: Bool
    /// "Bypass mode": actions run without a card in the island.
    var bypassMode: Bool
    /// Bypass changes review only. It never enables an action or an unattended tool.
    // WHY: .project-docs/decisions/2026-12-29-agent-bypass-review.md
    var allowsInteractiveActions: Bool { allowActions && onlyTools == nil && codexReadOnly == nil }
    var bypassesActionReview: Bool { allowsInteractiveActions && bypassMode }
    var asksBeforeActions: Bool { allowsInteractiveActions && !bypassMode }
    /// The running app's `whytap mcp` helper, added to a Claude Code or Codex
    /// turn so app controls work without the Coding tools switch.
    /// `nil` outside a packaged app.
    var whytapMCPCommand: [String]?
    /// MCP servers of the harness the user switched off for the Agent.
    var disabledIntegrations: [String] = []
    /// Set for an unattended run (To-do's check): the turn may call exactly
    /// these tools and nothing else, whatever `allowActions` says. Claude Code
    /// only; a harness that cannot enforce it must not be given such a run.
    // WHY: .project-docs/decisions/2026-11-30-todo-connectors.md
    var onlyTools: [String]?
    /// The same unattended run on Codex, which is limited by server and not
    /// by tool name: `chosen` may be read, `off` are kept away for the turn.
    var codexReadOnly: CodexReadOnlyRun?
    /// The separate screen server is for interactive requests only, even when
    /// the background check uses the same bundled Whytap executable.
    var includeScreenTool: Bool {
        onlyTools == nil && codexReadOnly == nil && whytapMCPCommand?.first != nil
    }

    var openCodeModelSpec: OpenCodeModelSpec?
    var openCodeProvider: OpenCodeModelProvider
    /// `<helper> case mcp` when the built-in agent is registered in Case.
    var caseMCPCommand: [String]?
    /// App-owned screen capture; independent of Case registration.
    var screenMCPCommand: [String]?
    /// OpenRouter endpoint tag the agent's model is pinned to; `nil` is Auto.
    var openRouterProvider: String?
    /// The user picked Tavily in Keys & models → Models → Search.
    var preferTavilySearch: Bool
    /// The catalog's statement of built-in web search support (Anthropic's
    /// Models API), read even when the catalog gives no token limits; `nil`
    /// when it does not say.
    var webSearchSupport: Bool?
    /// The catalog's statement that the Agent model takes `effort: low`
    /// (Anthropic's Models API); `nil` when it does not say.
    var lowEffortSupport: Bool?
    /// OpenRouter's catalog entry for the Agent model's reasoning (optional or
    /// mandatory, the levels it takes); `nil` when the catalog does not say.
    var openRouterReasoning: OpenRouterReasoningCapabilities?
    /// The catalog's output token limit for the Agent model, read even when
    /// the catalog gives no context length; `nil` when it does not say.
    var outputTokenLimit: Int?
    /// Whether the Agent model accepts images (`ModelVision`); `nil` when
    /// nobody says. `false` keeps the display away from it.
    var imageSupport: Bool?

    init(model: String? = nil, effort: String? = nil, serviceTier: String? = nil,
         workingDirectory: URL? = nil, allowActions: Bool = true, bypassMode: Bool = false,
         whytapMCPCommand: [String]? = nil,
         disabledIntegrations: [String] = [],
         openCodeModelSpec: OpenCodeModelSpec? = nil,
         openCodeProvider: OpenCodeModelProvider = .openRouter,
         caseMCPCommand: [String]? = nil,
         screenMCPCommand: [String]? = nil,
         openRouterProvider: String? = nil,
         preferTavilySearch: Bool = false,
         webSearchSupport: Bool? = nil,
         lowEffortSupport: Bool? = nil,
         openRouterReasoning: OpenRouterReasoningCapabilities? = nil,
         outputTokenLimit: Int? = nil,
         imageSupport: Bool? = nil) {
        self.model = model
        self.effort = effort
        self.serviceTier = serviceTier
        self.workingDirectory = workingDirectory
        self.allowActions = allowActions
        self.bypassMode = bypassMode
        self.whytapMCPCommand = whytapMCPCommand
        self.disabledIntegrations = disabledIntegrations
        self.openCodeModelSpec = openCodeModelSpec
        self.openCodeProvider = openCodeProvider
        self.caseMCPCommand = caseMCPCommand
        self.screenMCPCommand = screenMCPCommand
        self.openRouterProvider = openRouterProvider
        self.preferTavilySearch = preferTavilySearch
        self.webSearchSupport = webSearchSupport
        self.lowEffortSupport = lowEffortSupport
        self.openRouterReasoning = openRouterReasoning
        self.outputTokenLimit = outputTokenLimit
        self.imageSupport = imageSupport
    }
}

extension AgentRunOptions {
    /// Resolve credentials just before use. A server may have no key, but it
    /// must still be the selected server, with the same address and model.
    @MainActor
    func nativeAPIKey(keys: ProviderKeyStore, routing: AIRoutingStore? = nil) throws -> String? {
        let routes = routing ?? .shared
        let account = openCodeProvider.account
        if case .server(let endpoint) = openCodeProvider {
            guard let route = routes.route(for: .agent), route.account == account, route.model == model,
                  let current = routes.server(endpoint.id), current.baseURL == endpoint.baseURL,
                  current.keyAccount == endpoint.keyAccount, current.hasModel(route.model, kind: .llm),
                  current.apiURL("chat/completions") != nil else { throw FeatureRouteError.notSet(.agent) }
            return try FeatureRouteResolver(routing: routes, keys: keys).resolve(route, for: .agent).apiKey
        }
        guard let name = account.keychainAccount(in: routes), let key = keys.read(account: name) else {
            throw FeatureRouteError.missingKey(.agent)
        }
        return key
    }

    /// Editing the address also starts a fresh conversation. Keep the URL out of the history file.
    func conversationRoute(model: String) -> String {
        if case .server(let endpoint) = openCodeProvider {
            let digest = ModelCatalogStore.source(of: endpoint)
            return "\(openCodeProvider.account.storageID)/\(digest)/\(model)"
        }
        return "\(openCodeProvider.rawValue)/\(model)/\(openRouterProvider ?? "")"
    }
}
