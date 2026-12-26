import Foundation

/// Local opt-in per text model. The same provider key can also serve the
/// Agent, whose settings never authorize a higher price for these requests.
// WHY: docs/decisions/2026-12-24-llm-priority.md
@MainActor
final class LLMPriorityStore: ObservableObject {
    private static let key = "sidekey.llm.priorityModels"
    private let defaults: UserDefaults
    @Published private var optedIn: Set<String>
    @Published private var routerAvailability: [String: Bool] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        optedIn = Set(defaults.stringArray(forKey: Self.key) ?? [])
    }

    private func id(_ route: FeatureRoute) -> String {
        "\(route.account.storageID):\(route.model)"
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
            return route.provider == nil && (routerAvailability[route.model] ?? optedIn.contains(id(route)))
        default:
            return false
        }
    }

    func isEnabled(for route: FeatureRoute) -> Bool {
        optedIn.contains(id(route)) && isAvailable(for: route)
    }

    func setEnabled(_ enabled: Bool, for route: FeatureRoute) {
        guard !enabled || isAvailable(for: route) else { return }
        let key = id(route)
        guard optedIn.contains(key) != enabled else { return }
        if enabled { optedIn.insert(key) } else { optedIn.remove(key) }
        defaults.set(optedIn.sorted(), forKey: Self.key)
    }
}
