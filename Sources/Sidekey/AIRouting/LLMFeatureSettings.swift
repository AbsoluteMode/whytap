import Foundation

/// A shared value belongs to one provider and model. Advanced overrides
/// each option independently, including explicit Auto and Priority off.
// WHY: docs/decisions/2026-12-24-llm-priority.md
@MainActor
final class LLMFeatureSettings: ObservableObject {
    enum Option: String { case tier, effort }

    private static let key = "sidekey.llm.featureOptions.v2"
    private static let modelKey = "sidekey.llm.sharedModel.v1"
    private let defaults: UserDefaults
    @Published private var options: [String: String]
    @Published private var routerAvailability: [String: Bool] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        options = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    /// Keep a chosen default even when Advanced changes most of the routes.
    /// A sync or external reassignment invalidates this local presentation
    /// hint. Only AIRoutingStore determines where a request actually goes.
    private struct SharedModel: Codable {
        let choice: FeatureRoute
        let routes: [String: FeatureRoute]
    }

    private func models(in routing: AIRoutingStore) -> [String: FeatureRoute] {
        var result: [String: FeatureRoute] = [:]
        for feature in SharedModelKind.llm.features {
            if var route = routing.route(for: feature) {
                route.provider = nil
                result[feature.rawValue] = route
            }
        }
        return result
    }

    func sharedModel(in routing: AIRoutingStore) -> FeatureRoute? {
        guard let data = defaults.data(forKey: Self.modelKey),
              let saved = try? JSONDecoder().decode(SharedModel.self, from: data),
              saved.routes == models(in: routing) else { return nil }
        return saved.choice
    }

    func rememberSharedModel(_ choice: FeatureRoute, in routing: AIRoutingStore) {
        let saved = SharedModel(choice: choice, routes: models(in: routing))
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.modelKey) }
    }

    /// v1 stored only explicit levels and Priority opt-ins. Promote unanimous
    /// settings shared by all routes. Keep differences as local exceptions.
    /// Reading older data never changes a route or opts in another model.
    func migrateLegacyPriority(routeFor: (AIFeature) -> FeatureRoute?) {
        guard defaults.object(forKey: Self.key) == nil else { return }
        let features = SharedModelKind.llm.features
        if let previous = defaults.dictionary(forKey: "sidekey.llm.featureOptions.v1") as? [String: String] {
            options = previous
        } else if let legacy = defaults.stringArray(forKey: "sidekey.llm.priorityModels") {
            for feature in features {
                guard let route = routeFor(feature),
                      legacy.contains("\(route.account.storageID):\(route.model)"),
                      route.account == .openRouter ? route.provider == nil : isAvailable(for: route)
                else { continue }
                options[key(.tier, feature, route)] = "priority"
            }
        } else { return }
        if let first = features.first, let route = routeFor(first),
           features.allSatisfy({ routeFor($0) == route }) {
            for option in [Option.tier, .effort] {
                guard let value = options[key(option, first, route)],
                      features.allSatisfy({ options[key(option, $0, route)] == value }) else { continue }
                options[key(option, nil, route)] = value
                for feature in features { options[key(option, feature, route)] = nil }
            }
        }
        defaults.set(options, forKey: Self.key)
    }

    private func key(_ option: Option, _ feature: AIFeature?, _ route: FeatureRoute) -> String {
        "\(option.rawValue):\(feature?.rawValue ?? "shared"):\(route.account.storageID):\(route.model)"
    }

    private func value(_ option: Option, for feature: AIFeature?, route: FeatureRoute) -> String? {
        if let feature, !SharedModelKind.llm.features.contains(feature) { return nil }
        return options[key(option, feature, route)] ?? options[key(option, nil, route)]
    }

    private func save(_ value: String?, _ option: Option, for feature: AIFeature?, route: FeatureRoute) {
        if let feature, !SharedModelKind.llm.features.contains(feature) { return }
        let id = key(option, feature, route)
        guard options[id] != value else { return }
        options[id] = value
        defaults.set(options, forKey: Self.key)
    }

    func overrides(_ option: Option, for feature: AIFeature, route: FeatureRoute) -> Bool {
        options[key(option, feature, route)] != nil
    }

    func inherit(_ option: Option, for feature: AIFeature, route: FeatureRoute) {
        save(nil, option, for: feature, route: route)
    }

    func updateEndpoints(_ endpoints: [OpenRouterEndpoint], for model: String) {
        let available = endpoints.contains { $0.isUp && $0.isPriority }
        if routerAvailability[model] != available { routerAvailability[model] = available }
    }

    func isAvailable(for route: FeatureRoute) -> Bool {
        switch route.account {
        case .openAI:
            return NativeAgentEffort.openAIPriority(route.model)
        case .openRouter:
            // A confirmed choice survives a relaunch until the next successful
            // refresh. A pin always takes precedence.
            guard route.provider == nil else { return false }
            if let available = routerAvailability[route.model] { return available }
            return options[key(.tier, nil, route)] == "priority" || SharedModelKind.llm.features.contains {
                options[key(.tier, $0, route)] == "priority"
            }
        default:
            return false
        }
    }

    /// A nil feature addresses the common control in the LLM card.
    func isEnabled(for feature: AIFeature?, route: FeatureRoute) -> Bool {
        value(.tier, for: feature, route: route) == "priority" && isAvailable(for: route)
    }

    func setEnabled(_ enabled: Bool, for feature: AIFeature?, route: FeatureRoute) {
        guard !enabled || isAvailable(for: route) else { return }
        save(enabled ? "priority" : "off", .tier, for: feature, route: route)
    }

    /// Text requests have no Agent web search tool. Use the same capability
    /// tables, including the levels that are incompatible only with a tool.
    func efforts(for route: FeatureRoute, catalogs: ModelCatalogStore? = nil) -> [String] {
        let provider: OpenCodeModelProvider
        switch route.account {
        case .openAI: provider = .openAI
        case .anthropic: provider = .anthropic
        case .openRouter: provider = .openRouter
        default: return []
        }
        let entry = (catalogs ?? .shared).snapshot(for: route.account)?.models.first { $0.id == route.model }
        return NativeAgentEffort.choices(provider: provider, model: route.model, entry: entry, forText: true)
    }

    func pendingEffort(for feature: AIFeature?, route: FeatureRoute, catalogs: ModelCatalogStore) -> String? {
        guard route.account == .openRouter else { return nil }
        let entry = catalogs.snapshot(for: .openRouter)?.models.first { $0.id == route.model }
        return NativeAgentEffort.pendingOpenRouterEffort(saved: value(.effort, for: feature, route: route), entry: entry)
    }

    func effort(for feature: AIFeature?, route: FeatureRoute, catalogs: ModelCatalogStore? = nil) -> String? {
        guard let level = value(.effort, for: feature, route: route), level != "auto",
              efforts(for: route, catalogs: catalogs).contains(level) else { return nil }
        return level
    }

    func setEffort(_ level: String?, for feature: AIFeature?, route: FeatureRoute, catalogs: ModelCatalogStore? = nil) {
        if let level, !efforts(for: route, catalogs: catalogs).contains(level) { return }
        save(level ?? "auto", .effort, for: feature, route: route)
    }
}
