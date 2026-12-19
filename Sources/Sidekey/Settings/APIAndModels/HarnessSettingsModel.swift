import Combine
import Foundation

/// What Settings last learned about one harness on this Mac.
enum HarnessStatus: Equatable {
    case unknown
    case checking
    case ready
    case notInstalled
    case signedOut
    case billing
    case failed(String)
}

/// Both Harness menus share a selection. Check CLI sign-in or local API setup
/// before activating a pick.
// WHY: .project-docs/decisions/2026-11-27-agent-harness-cli.md
@MainActor
final class HarnessSettingsModel: ObservableObject {
    let store: AgentProviderStore
    let settings: AgentSettingsStore
    @Published private(set) var statuses: [CLIProviderID: HarnessStatus] = [:]
    /// A pick that has not become active (still checking, or its check
    /// failed), with the harness that was active when it was made. It is
    /// shown and re-checked only while that harness is still the active one:
    /// a newer choice (another pick, a synced selection) supersedes it.
    @Published private var pending: (id: CLIProviderID, over: CLIProviderID?)?
    /// Each pick or check gets a number; a result arriving after a newer one
    /// started is not applied.
    private var generation = 0

    /// The pick whose problem the row shows instead of the active harness.
    var attempted: CLIProviderID? {
        guard let pending, pending.over == store.activeProvider else { return nil }
        return pending.id
    }

    private let probe: (CLIProviderID) async -> ConnectOutcome
    private let refreshClaude: (AgentSettingsStore) async -> Void
    private let refreshCodex: (AgentSettingsStore) async -> Void
    private var forwarding: [AnyCancellable] = []

    init(store: AgentProviderStore = .shared,
         settings: AgentSettingsStore = .shared,
         probe: @escaping (CLIProviderID) async -> ConnectOutcome = HarnessSettingsModel.liveProbe,
         refreshClaude: @escaping (AgentSettingsStore) async -> Void = { await $0.refreshClaudeCatalog(force: true) },
         refreshCodex: @escaping (AgentSettingsStore) async -> Void = { await $0.refreshCodexCatalog(force: true) }) {
        self.store = store
        self.settings = settings
        self.probe = probe
        self.refreshClaude = refreshClaude
        self.refreshCodex = refreshCodex
        // The row's words follow the stores the pickers write.
        forwarding = [store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                      settings.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }]
    }

    static func liveProbe(_ id: CLIProviderID) async -> ConnectOutcome {
        switch id {
        case .claude: return await ClaudeCodeProvider().probe()
        case .codex: return await CodexProvider().probe()
        case .native: return await NativeAgentProvider().probe()
        case .opencode: return .notInstalled
        }
    }

    static func name(_ id: CLIProviderID) -> String {
        switch id {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .opencode: return "OpenCode"
        case .native: return "Whytap Agent"
        }
    }

    var active: CLIProviderID? { store.activeProvider }
    /// Keep a failed native pick configurable while the previous harness runs.
    var configuringNative: Bool { (attempted ?? active) == .native }
    var displayed: CLIProviderID? { configuringNative ? .native : active }

    func status(_ id: CLIProviderID) -> HarnessStatus { statuses[id] ?? .unknown }
    var isChecking: Bool { statuses.values.contains(.checking) }

    /// The user picked a harness in the menu. Check setup, then make it
    /// the Agent's harness. A failed check leaves the previous one in place.
    func choose(_ id: CLIProviderID) async {
        let before = active
        pending = (id, before)
        guard let ok = await checkIfStillCurrent(id, activeBefore: before) else { return }
        guard ok else { return }
        pending = nil
        store.markConnected(id)
        await refreshCatalog(id)
    }

    /// "Check again", and the first time the row opens: the active harness
    /// (or a pick that failed and is still the newest choice) and its model
    /// list. It never brings back a harness a newer choice replaced.
    func refresh() async {
        let pick = attempted
        guard let id = pick ?? active else { return }
        let before = active
        guard let ok = await checkIfStillCurrent(id, activeBefore: before), ok else { return }
        // A pick that failed before (not installed, signed out) becomes the
        // Agent's harness once it passes: the user chose it.
        if pick == id {
            pending = nil
            if active != id { store.markConnected(id) }
        }
        await refreshCatalog(id)
    }

    /// The check's result, or nil when a newer pick or check started, or the
    /// active harness changed (a synced selection), while it ran.
    // WHY: .project-docs/decisions/2026-11-27-agent-harness-cli.md
    private func checkIfStillCurrent(_ id: CLIProviderID, activeBefore: CLIProviderID?) async -> Bool? {
        generation += 1
        let mine = generation
        let ok = await check(id)
        guard mine == generation, active == activeBefore else { return nil }
        return ok
    }

    @discardableResult
    private func check(_ id: CLIProviderID) async -> Bool {
        statuses[id] = .checking
        let outcome = await probe(id)
        let status: HarnessStatus
        switch outcome {
        case .connected: status = .ready
        case .notInstalled: status = .notInstalled
        case .notLoggedIn: status = .signedOut
        case .billing: status = .billing
        case .failed(_, let message): status = .failed(message)
        }
        statuses[id] = status
        return status == .ready
    }

    private func refreshCatalog(_ id: CLIProviderID) async {
        switch id {
        case .claude: await refreshClaude(settings)
        case .codex: await refreshCodex(settings)
        case .opencode, .native: break
        }
    }

    // MARK: Words

    /// Closed row: harness · model · reasoning, or what is missing.
    var summaryParts: [String] {
        guard let id = active else { return ["Not set up"] }
        var parts = [Self.name(id)]
        switch id {
        case .claude:
            parts.append(settings.selectedClaudeOption?.displayName
                         ?? settings.claudeRunModel ?? "Default model")
            if let effort = settings.claudeRunEffort { parts.append(Self.effortLabel(effort)) }
        case .codex:
            parts.append(settings.selectedCodexOption?.label ?? settings.selectedCodexModel ?? "Default model")
            if let effort = settings.options(for: .codex).effort { parts.append(Self.effortLabel(effort)) }
            if let tier = speedTier { parts.append(Self.tierName(tier)) }
        case .native:
            parts.append(settings.selectedOpenCodeModelLabel ?? "Choose a model")
            if let effort = settings.nativeEffort { parts.append(Self.effortLabel(effort)) }
            if settings.nativePriority { parts.append("Priority") }
        case .opencode: break
        }
        return parts
    }

    static func effortLabel(_ level: String) -> String {
        switch level.lowercased() {
        case "xhigh": return "Very high"
        default: return level.capitalized
        }
    }

    /// The line under the controls: the state of the harness the user is
    /// dealing with, in words.
    var statusLine: (text: String, isProblem: Bool)? {
        guard let id = attempted ?? active else {
            return ("Choose Whytap Agent with your API key, Claude Code or Codex.",
                    store.needsHarnessChoice)
        }
        let name = Self.name(id)
        if id == .native {
            let suffix = active.flatMap { $0 == .native ? nil : " \(Self.name($0)) remains active." } ?? ""
            switch status(id) {
            case .signedOut: return ("Add the model’s API key in Keys & models → API keys." + suffix, true)
            case .failed(let reason): return (reason + suffix, true)
            case .ready: return ("Uses your API key and the Whytap plugin. For external integrations, choose Claude Code or Codex.", false)
            default: break
            }
        }
        switch status(id) {
        case .unknown: return nil
        case .checking: return ("Checking \(name)…", false)
        case .ready:
            if id == .claude, let error = settings.claudeCatalogError { return (error, true) }
            if id == .codex, let error = settings.codexCatalogError { return (error, true) }
            if id == .claude, let version = settings.claudeVersion { return ("Ready · \(name) \(version)", false) }
            return ("Ready · \(name)", false)
        case .notInstalled:
            return ("\(name) isn’t on this Mac. Install it, sign in, then check again.", true)
        case .signedOut:
            return (id == .claude ? "Claude Code is signed out. Run claude in Terminal and sign in, then check again."
                                  : "Codex is signed out. Run codex login in Terminal, then check again.", true)
        case .billing:
            return ("Your \(name) plan can’t run requests right now.", true)
        case .failed(let message):
            return (message, true)
        }
    }

    /// The setup contour: the Agent is on (or was before) and has no harness.
    func needsSetup(agentEnabled: Bool) -> Bool {
        active == nil && (agentEnabled || store.needsHarnessChoice)
    }

    // MARK: Codex speed

    /// Codex's own name for normal speed in a `service_tier` override.
    static let standardSpeed = "default"

    /// The speeds the selected Codex model offers besides Standard (Fast,
    /// Ultrafast…), as Codex lists them. They run on the user's Codex plan.
    var speedTiers: [CodexModelOption.ServiceTier] { settings.selectedCodexOption?.tiers ?? [] }

    /// The speed a turn runs with: a tier's id, or `standardSpeed`.
    var speed: String { settings.options(for: .codex).serviceTier ?? Self.standardSpeed }

    /// The chosen tier, nil at Standard.
    var speedTier: CodexModelOption.ServiceTier? { speedTiers.first { $0.id == speed } }

    func setSpeed(_ id: String) {
        guard id == Self.standardSpeed || speedTiers.contains(where: { $0.id == id }) else { return }
        settings.codexServiceTier = id
    }

    static func tierName(_ tier: CodexModelOption.ServiceTier) -> String {
        tier.name.flatMap { $0.isEmpty ? nil : $0 } ?? tier.id.capitalized
    }

    // MARK: Codex Fast mode

    /// The selected Codex model's Fast tier, if it has one.
    var fastTier: CodexModelOption.ServiceTier? {
        settings.selectedCodexOption?.tiers.first { ["priority", "fast"].contains($0.id.lowercased()) }
    }

    var fastModeOn: Bool {
        guard let tier = fastTier else { return false }
        return settings.options(for: .codex).serviceTier == tier.id
    }

    func setFastMode(_ on: Bool) {
        guard let tier = fastTier else { return }
        settings.codexServiceTier = on ? tier.id : "default"
    }
}
