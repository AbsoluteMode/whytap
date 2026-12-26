import Foundation

struct DirectLLMRoute {
    let endpoint: OpenAICompatibleLLMEndpoint
    let model: String
    var usageContext: AIUsageContext? = nil
}

extension DirectLLMRoute: Equatable {
    static func == (lhs: DirectLLMRoute, rhs: DirectLLMRoute) -> Bool {
        lhs.model == rhs.model && lhs.endpoint == rhs.endpoint
    }
}

/// Resolves the route of one LLM feature (Drop Smart cleanup, Meeting notes) to
/// a concrete `/chat/completions` target. Each feature reads only its own
/// route in `AIRoutingStore`, so another feature's provider, model or key never
/// leaks in; without a route there is nothing to run on.
struct DirectLLMRouteResolver {
    let feature: AIFeature
    private let routing: AIRoutingStore
    private let keys: ProviderKeyStore

    init(feature: AIFeature, routing: AIRoutingStore, keys: ProviderKeyStore = ProviderKeyStore()) {
        self.feature = feature
        self.routing = routing
        self.keys = keys
    }

    @MainActor
    static func live(_ feature: AIFeature) -> DirectLLMRouteResolver {
        DirectLLMRouteResolver(feature: feature, routing: .shared)
    }

    /// A separate feature using the same routing and credential stores.
    func forFeature(_ feature: AIFeature) -> Self {
        Self(feature: feature, routing: routing, keys: keys)
    }

    /// Rebuild only the public destination of the current OpenRouter selection.
    /// The final Edit never reads a second key or switches to a new route.
    @MainActor
    func matchesOpenRouterDestination(_ expected: DropEditRequest.Route) -> Bool {
        guard let route = routing.route(for: feature), route.account == .openRouter else { return false }
        let model = route.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = DirectLLMRoute(endpoint: .openRouter(apiKey: nil, provider: route.provider), model: model,
                                     usageContext: .init(feature: feature, account: route.account, model: model))
        return DropEditRequest.Route(route: current) == expected
    }

    /// A request can finish after Settings or Sync replaced its credential.
    /// Recheck and update the badge in one main actor turn. A normal success
    /// with no refusal to clear needs no additional Keychain read.
    @MainActor
    func updateRefusal(for request: DirectLLMRoute, refused: Bool, checks: ModelCheckStore?) {
        let store = checks ?? .shared
        guard refused || store.refusedModel(for: feature) == request.model,
              let route = routing.route(for: feature),
              request.usageContext?.feature == feature, route.account == request.usageContext?.account,
              route.account != .openRouter || route.provider == request.endpoint.pinnedProvider,
              let current = try? FeatureRouteResolver(routing: routing, keys: keys).resolve(route, for: feature),
              current.model == request.model, current.apiKey == request.endpoint.apiKey else { return }
        if let server = current.server {
            let url = server.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard URL(string: url) == request.endpoint.baseURL else { return }
        }
        if refused {
            store.recordRefusal(feature: feature, model: request.model, at: Date())
        } else {
            store.clearRefusal(feature: feature, model: request.model)
        }
    }

    /// The feature's route, or nil when it has none (never set, a removed
    /// server, or a speech-to-text account that cannot serve an LLM). Read on
    /// the main actor at every call, so a change applies to the next one.
    /// Throws (`OpenRouterLLMError`) when the route lacks its key / base URL:
    /// a missing or unreadable key is never a reason to use another provider.
    func routeIfEnabled(catalogs: ModelCatalogStore? = nil) async throws -> DirectLLMRoute? {
        let snapshot = await MainActor.run { () -> Snapshot? in
            guard let route = routing.route(for: feature) else { return nil }
            let server: ServerEndpoint?
            if case .server(let id) = route.account {
                server = routing.server(id)
            } else {
                server = nil
            }
            return Snapshot(route: route, server: server, keyAccount: route.account.keychainAccount(in: routing),
                            priority: routing.llmSettings.isEnabled(for: feature, route: route),
                            effort: routing.llmSettings.effort(for: feature, route: route, catalogs: catalogs))
        }
        guard let snapshot else { return nil }
        let model = snapshot.route.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return nil }

        switch snapshot.route.account {
        case .openAI, .anthropic:
            guard let account = snapshot.keyAccount, case .key(let key) = try keys.lookup(account: account, for: feature) else {
                throw OpenRouterLLMError.missingKey
            }
            var endpoint: OpenAICompatibleLLMEndpoint = snapshot.route.account == .openAI
                ? .openAI(apiKey: key, priority: snapshot.priority) : .anthropic(apiKey: key)
            endpoint.reasoningEffort = snapshot.effort
            return DirectLLMRoute(endpoint: endpoint, model: model,
                                  usageContext: .init(feature: feature, account: snapshot.route.account, model: model))
        case .openRouter:
            guard let account = snapshot.keyAccount, case .key(let key) = try keys.lookup(account: account, for: feature) else {
                throw OpenRouterLLMError.missingKey
            }
            var endpoint = OpenAICompatibleLLMEndpoint.openRouter(apiKey: key, provider: snapshot.route.provider,
                                                                  priority: snapshot.priority)
            endpoint.reasoningEffort = snapshot.effort
            return DirectLLMRoute(endpoint: endpoint, model: model,
                                  usageContext: .init(feature: feature, account: snapshot.route.account, model: model))
        case .server:
            guard let server = snapshot.server else { return nil }
            let rawBaseURL = server.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawBaseURL.isEmpty else { throw OpenRouterLLMError.missingBaseURL }
            guard let baseURL = URL(string: rawBaseURL),
                  let scheme = baseURL.scheme?.lowercased(),
                  ["http", "https"].contains(scheme),
                  baseURL.host != nil
            else {
                throw OpenRouterLLMError.invalidBaseURL(rawBaseURL)
            }
            // The key is optional, but one that exists and cannot be read is
            // not "no key": the server may need it.
            let key: String?
            switch try keys.lookup(account: server.keyAccount, for: feature) {
            case .key(let stored): key = stored
            case .absent: key = nil
            case .unreadable: throw OpenRouterLLMError.missingKey
            }
            return DirectLLMRoute(endpoint: .custom(baseURL: baseURL, apiKey: key), model: model,
                                  usageContext: .init(feature: feature, account: snapshot.route.account, model: model))
        case .soniox, .deepgram, .elevenLabs, .thisMac:
            return nil
        }
    }

    private struct Snapshot {
        let route: FeatureRoute
        let server: ServerEndpoint?
        let keyAccount: String?
        let priority: Bool
        let effort: String?
    }
}
