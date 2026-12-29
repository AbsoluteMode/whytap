import Combine
import Foundation

/// Opening Features → Agent may check an existing connection.
/// Only an explicit model choice can create one.
// WHY: .project-docs/decisions/2026-12-23-native-only-agent.md
@MainActor
final class AgentModelSettings: ObservableObject {
    private let store: AgentProviderStore
    private let keys: ProviderKeyStore
    private var revision = 0
    let settings: AgentSettingsStore
    private let probe: () async -> ConnectOutcome
    private var forwarding: [AnyCancellable] = []
    @Published private(set) var isChecking = false
    @Published private var problem: String?

    init(store: AgentProviderStore, settings: AgentSettingsStore, keys: ProviderKeyStore,
         probe: @escaping () async -> ConnectOutcome = { await NativeAgentProvider().probe() }) {
        self.store = store
        self.keys = keys
        self.settings = settings
        self.probe = probe
        forwarding = [store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                      settings.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }]
    }

    var connected: Bool { store.activeProvider == .native && settings.canRunNativeAgent(keys: keys) }

    /// Do not let a late probe reconnect a removed model or restore a stale
    /// error after the user changed its credential.
    func connectionChanged(removed: Bool) {
        revision += 1
        problem = nil
        if removed { store.disconnect() }
    }

    func refresh() async {
        guard store.activeProvider == .native else { return }
        await useModel()
    }

    func useModel() async {
        guard !isChecking else { return }
        let providerRevision = store.connectionRevision
        let revision = self.revision
        let provider = settings.selectedOpenCodeProvider
        let model = settings.selectedOpenCodeModel
        isChecking = true
        problem = nil
        defer { isChecking = false }
        let result = await probe()
        guard !Task.isCancelled, store.connectionRevision == providerRevision, self.revision == revision,
              provider == settings.selectedOpenCodeProvider, model == settings.selectedOpenCodeModel else { return }
        switch result {
        case .connected:
            guard settings.canRunNativeAgent(keys: keys) else { return }
            if store.activeProvider != .native { store.markConnected(.native) }
        case .notLoggedIn:
            problem = "Add the model’s API key in Keys & models → API keys."
        case .failed(_, let message):
            problem = message
        case .notInstalled, .billing:
            problem = "Check the Agent model here and its key in Keys & models → API keys."
        }
    }

    static func effortLabel(_ level: String) -> String {
        level.lowercased() == "xhigh" ? "Very high" : level.capitalized
    }

    /// Keep long server addresses out of the narrow model field.
    func menuLabel(for row: FeatureRow) -> String {
        if case .server = settings.selectedOpenCodeProvider { return row.modelSummary }
        return row.selectionLabel
    }

    var statusLine: (text: String, isProblem: Bool) {
        if isChecking { return ("Checking Whytap Agent…", false) }
        if let problem { return (problem, true) }
        if case .server(let endpoint) = settings.selectedOpenCodeProvider {
            return connected ? ("Server · \(endpoint.displayName)", false)
                             : ("Use the saved model on \(endpoint.displayName) or choose another model.", true)
        }
        if connected { return ("Whytap Agent uses your API key.", false) }
        if settings.selectedOpenCodeModel != nil {
            return ("Use the saved model with your API key or choose another model.", true)
        }
        return ("Choose a model for Whytap Agent.", store.needsModelSetup)
    }

    var actionTitle: String? {
        if connected { return "Check again" }
        return settings.selectedOpenCodeModel == nil ? nil : "Use model"
    }
}
