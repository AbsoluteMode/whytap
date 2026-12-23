import Foundation

/// Only an explicit Whytap Agent connection can dispatch a request. Previous
/// CLI choices stay on disk for rollback and never activate an API route.
// WHY: .project-docs/decisions/2026-12-23-native-only-agent.md
@MainActor
final class AgentProviderStore: ObservableObject {
    static let shared = AgentProviderStore()

    @Published private(set) var activeProvider: CLIProviderID?
    @Published private(set) var needsModelSetup = false

    /// A sync can replace one inactive choice with another during a setup
    /// check. Invalidate that check even when activeProvider remains nil.
    private(set) var connectionRevision = 0
    private var savedConnection: String?

    private let defaults: UserDefaults
    nonisolated static let key = "agent.harness.active"
    static let legacyKey = "agent.activeProvider"
    private static let legacyNeedsSetupKey = "agent.opencode.needsSetup"
    private static let chosenKey = "agent.harness.chosen"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.key) != nil {
            switch defaults.string(forKey: Self.key).flatMap(CLIProviderID.init) {
            case .native, .claude, .codex: break
            case .opencode, nil: defaults.removeObject(forKey: Self.key)
            }
        }
        reload()
    }

    func markConnected(_ id: CLIProviderID) {
        guard id == .native else { return }
        defaults.set(id.rawValue, forKey: Self.key)
        defaults.set(true, forKey: Self.chosenKey)
        reload()
    }

    func disconnect() {
        guard activeProvider == .native else { return }
        defaults.removeObject(forKey: Self.key)
        reload()
    }

    /// Apply a saved connection, including settings sync and restored backups.
    func reload() {
        let saved = defaults.string(forKey: Self.key)
        if savedConnection != saved {
            savedConnection = saved
            connectionRevision += 1
        }
        let provider = saved.flatMap(CLIProviderID.init)
        let active: CLIProviderID? = provider == .native ? .native : nil
        if activeProvider != active { activeProvider = active }

        // The earlier one-time setup hint also applies to pre-harness builds.
        let hadAgent = defaults.string(forKey: Self.legacyKey).flatMap(CLIProviderID.init) != nil
            || defaults.bool(forKey: Self.legacyNeedsSetupKey)
        let needsSetup = active == nil && (provider == .claude || provider == .codex
            || (hadAgent && !defaults.bool(forKey: Self.chosenKey)))
        if needsModelSetup != needsSetup { needsModelSetup = needsSetup }
    }
}
