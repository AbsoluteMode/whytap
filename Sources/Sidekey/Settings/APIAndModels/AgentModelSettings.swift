import Combine
import Foundation

/// Opening either settings screen may check an existing connection.
/// Only an explicit model choice can create one.
// WHY: .project-docs/decisions/2026-12-23-native-only-agent.md
@MainActor
final class AgentModelSettings: ObservableObject {
    private let store: AgentProviderStore
    let settings: AgentSettingsStore
    private let probe: () async -> ConnectOutcome
    private var forwarding: [AnyCancellable] = []
    @Published private(set) var isChecking = false
    @Published private var problem: String?

    init(store: AgentProviderStore, settings: AgentSettingsStore,
         probe: @escaping () async -> ConnectOutcome = { await NativeAgentProvider().probe() }) {
        self.store = store
        self.settings = settings
        self.probe = probe
        forwarding = [store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                      settings.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }]
    }

    var connected: Bool { store.activeProvider == .native }

    func needsSetup(agentEnabled: Bool) -> Bool {
        !connected && (agentEnabled || store.needsModelSetup)
    }

    func refresh() async {
        guard connected else { return }
        await useModel()
    }

    func useModel() async {
        guard !isChecking else { return }
        let revision = store.connectionRevision
        isChecking = true
        problem = nil
        defer { isChecking = false }
        let result = await probe()
        guard !Task.isCancelled, store.connectionRevision == revision else { return }
        switch result {
        case .connected:
            if !connected { store.markConnected(.native) }
        case .notLoggedIn:
            problem = "Add the model’s API key in Keys & models → API keys."
        case .failed(_, let message):
            problem = message
        case .notInstalled, .billing:
            problem = "Check your model and API key in Keys & models."
        }
    }

    static func effortLabel(_ level: String) -> String {
        level.lowercased() == "xhigh" ? "Very high" : level.capitalized
    }

    var summaryParts: [String] {
        guard connected else { return ["Not set up"] }
        var parts = [settings.selectedOpenCodeModelLabel ?? "Choose a model"]
        if let effort = settings.nativeEffort { parts.append(Self.effortLabel(effort)) }
        if settings.nativePriority { parts.append("Priority") }
        return parts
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
