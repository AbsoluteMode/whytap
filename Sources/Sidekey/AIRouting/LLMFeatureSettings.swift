import Foundation

/// Local choices for text requests. Sharing a model never shares an opt-in
/// with another feature or with the Agent.
// WHY: docs/decisions/2026-12-24-llm-priority.md
@MainActor
final class LLMFeatureSettings: ObservableObject {
    private static let key = "sidekey.llm.featureOptions.v1"
    private let defaults: UserDefaults
    @Published private var options: [String: String]
    @Published private var routerAvailability: [String: Bool] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        options = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    /// Take a single snapshot of the old effective choices before any
    /// model changes. Keep the legacy key intact for rollback. Even an empty
    /// snapshot is final, so switching to an old model cannot turn Priority on.
    func migrateLegacyPriority(routeFor: (AIFeature) -> FeatureRoute?) {
        guard defaults.object(forKey: Self.key) == nil,
              let legacy = defaults.stringArray(forKey: "sidekey.llm.priorityModels") else { return }
        for feature in SharedModelKind.llm.features {
            guard let route = routeFor(feature),
                  legacy.contains("\(route.account.storageID):\(route.model)"),
                  route.account == .openRouter ? route.provider == nil : isAvailable(for: route)
            else { continue }
            options[key("tier", feature, route)] = "priority"
        }
        defaults.set(options, forKey: Self.key)
    }

    private func key(_ option: String, _ feature: AIFeature, _ route: FeatureRoute) -> String {
        "\(option):\(feature.rawValue):\(route.account.storageID):\(route.model)"
    }

    private func save(_ value: String?, _ option: String, for feature: AIFeature, route: FeatureRoute) {
        let id = key(option, feature, route)
        guard SharedModelKind.llm.features.contains(feature), options[id] != value else { return }
        options[id] = value
        defaults.set(options, forKey: Self.key)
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
            // As for the Agent, a confirmed choice survives a relaunch until
            // the next successful refresh. A pin always takes precedence.
            guard route.provider == nil else { return false }
            return routerAvailability[route.model] ?? SharedModelKind.llm.features.contains {
                options[key("tier", $0, route)] == "priority"
            }
        default:
            return false
        }
    }

    func isEnabled(for feature: AIFeature, route: FeatureRoute) -> Bool {
        SharedModelKind.llm.features.contains(feature)
            && options[key("tier", feature, route)] == "priority" && isAvailable(for: route)
    }

    func setEnabled(_ enabled: Bool, for feature: AIFeature, route: FeatureRoute) {
        guard !enabled || isAvailable(for: route) else { return }
        save(enabled ? "priority" : nil, "tier", for: feature, route: route)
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

    func effort(for feature: AIFeature, route: FeatureRoute, catalogs: ModelCatalogStore? = nil) -> String? {
        guard SharedModelKind.llm.features.contains(feature),
              let level = options[key("effort", feature, route)],
              efforts(for: route, catalogs: catalogs).contains(level) else { return nil }
        return level
    }

    func setEffort(_ level: String?, for feature: AIFeature, route: FeatureRoute, catalogs: ModelCatalogStore? = nil) {
        if let level, !efforts(for: route, catalogs: catalogs).contains(level) { return }
        save(level, "effort", for: feature, route: route)
    }
}
