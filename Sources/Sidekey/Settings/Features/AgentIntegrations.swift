import Combine
import SwiftUI

/// Features → Agent → Integrations: the MCP servers the chosen harness already
/// has, and which of them the Agent may use. Everything is on unless the user
/// switches it off; the switch changes only the Agent's turns, never the
/// harness's own setup.
// WHY: .project-docs/decisions/2026-11-29-agent-harness-integrations.md
@MainActor
final class HarnessIntegrationsModel: ObservableObject {
    let store: AgentProviderStore
    let settings: AgentSettingsStore
    @Published private(set) var integrations: [HarnessIntegration] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    /// The harness the list was read from.
    @Published private(set) var loadedFor: CLIProviderID?

    private let read: (CLIProviderID) async throws -> [HarnessIntegration]
    private var generation = 0
    private var forwarding: [AnyCancellable] = []

    init(store: AgentProviderStore = .shared, settings: AgentSettingsStore = .shared,
         read: @escaping (CLIProviderID) async throws -> [HarnessIntegration] = HarnessIntegrationsModel.liveRead) {
        self.store = store
        self.settings = settings
        self.read = read
        forwarding = [store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                      settings.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }]
    }

    static func liveRead(_ id: CLIProviderID) async throws -> [HarnessIntegration] {
        switch id {
        case .claude: return try await ClaudeIntegrationsReader().read()
        case .codex: return try await CodexIntegrationsReader().read()
        case .opencode, .native: return []
        }
    }

    var active: CLIProviderID? { store.activeProvider }

    /// Reads the active harness's servers. Without `force`, a list already
    /// read from that harness is kept.
    func load(force: Bool = false) async {
        guard let id = active else {
            integrations = []; loadedFor = nil; error = nil
            return
        }
        if !force, loadedFor == id, error == nil { return }
        generation += 1
        let mine = generation
        loading = true
        defer { if mine == generation { loading = false } }
        do {
            let list = try await read(id)
            guard mine == generation, active == id else { return }
            integrations = Self.sorted(list)
            loadedFor = id
            error = nil
        } catch {
            guard mine == generation, active == id else { return }
            integrations = []
            loadedFor = id
            self.error = Self.message(error, harness: id)
        }
    }

    /// Working servers first, then the ones that need attention, by name.
    static func sorted(_ list: [HarnessIntegration]) -> [HarnessIntegration] {
        list.sorted {
            let a = rank($0.state), b = rank($1.state)
            return a != b ? a < b : $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    private static func rank(_ state: HarnessIntegration.State) -> Int {
        switch state {
        case .connected, .available: return 0
        case .starting: return 1
        case .needsSignIn: return 2
        case .failed: return 3
        case .offInHarness: return 4
        }
    }

    static func message(_ error: Error, harness: CLIProviderID) -> String {
        let name = HarnessSettingsModel.name(harness)
        switch error as? HarnessIntegrationsError {
        case .notInstalled: return "\(name) isn’t on this Mac."
        case .timedOut: return "\(name) didn’t answer in time. Try again."
        case .workspaceUnavailable: return "Couldn’t prepare the Agent’s folder. Check its permissions."
        case .unreadable, nil: return "Couldn’t read \(name)’s integrations. Try again."
        }
    }

    // MARK: The Agent's choice

    private var disabled: [String] {
        switch active {
        case .claude: return settings.claudeDisabledIntegrations
        case .codex: return settings.codexDisabledIntegrations
        case .opencode, .native, nil: return []
        }
    }

    /// The Agent may use it: the harness has it on and the user did not
    /// switch it off here.
    func isOn(_ integration: HarnessIntegration) -> Bool {
        integration.state != .offInHarness && !disabled.contains(integration.name)
    }

    /// The switch can change something: the harness has the server on, and a
    /// per-turn override exists for it.
    func canSwitch(_ integration: HarnessIntegration) -> Bool {
        integration.state != .offInHarness && integration.canSwitchOff
    }

    func set(_ on: Bool, for integration: HarnessIntegration) {
        guard canSwitch(integration) else { return }
        var names = disabled.filter { $0 != integration.name }
        if !on { names.append(integration.name) }
        names.sort()
        switch active {
        case .claude: settings.claudeDisabledIntegrations = names
        case .codex: settings.codexDisabledIntegrations = names
        case .opencode, .native, nil: break
        }
    }

    /// The servers the harness can use now. The closed section and the open
    /// list show these; the rest wait behind "Show".
    private func available(_ server: HarnessIntegration) -> Bool {
        Self.isWorking(server) && (!settings.acceptMode || server.launch != nil)
    }

    var working: [HarnessIntegration] { integrations.filter(available) }
    /// Not usable until the user fixes them in the harness: no sign-in, no
    /// connection (a plugin's server without an address), or off there.
    var notWorking: [HarnessIntegration] { integrations.filter { !available($0) } }

    static func isWorking(_ integration: HarnessIntegration) -> Bool {
        switch integration.state {
        case .connected, .available, .starting: return true
        case .needsSignIn, .failed, .offInHarness: return false
        }
    }

    /// How many the user switched off for the Agent; known without asking the harness.
    var switchedOffCount: Int { disabled.count }

    /// The closed section's line.
    var summary: String {
        let name = active.map(HarnessSettingsModel.name) ?? "your harness"
        guard active != nil else { return "Choose a harness first" }
        if loadedFor == active, error == nil, !loading {
            let on = working.filter(isOn).count
            let off = working.count - on
            if working.isEmpty { return "None working in \(name)" }
            return off == 0 ? "\(on) on" : "\(on) on · \(off) off for the Agent"
        }
        if settings.acceptMode { return "Show integrations available for review" }
        return switchedOffCount == 0 ? "Everything \(name) has" : "\(switchedOffCount) off for the Agent"
    }
}

/// The Agent's harness on its own feature screen: the same controls as Keys &
/// models → Models → Harness, with the harness's state under them.
// WHY: .project-docs/decisions/2026-11-29-agent-harness-integrations.md
@MainActor
struct AgentHarnessSection: View {
    @ObservedObject var model: HarnessSettingsModel
    @State private var checked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Harness")
            MacCard(needsSetup: model.active == nil) {
                VStack(alignment: .leading, spacing: 0) {
                    HarnessControls(model: model)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    if let line = model.statusLine {
                        MacRowSeparator()
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if model.isChecking { ProgressView().controlSize(.mini) }
                            Text(line.text)
                                .font(.system(size: 11.5))
                                .foregroundStyle(line.isProblem ? MacSettingsTheme.orange : MacSettingsTheme.text2)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if (model.attempted ?? model.active) != nil {
                                MacButton(title: "Check again") { Task { await model.refresh() } }
                                    .fixedSize()
                                    .disabled(model.isChecking)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                    }
                }
            }
        }
        .task {
            // The first opening checks the chosen harness and loads its models.
            guard !checked else { return }
            checked = true
            await model.refresh()
        }
    }
}

/// The list itself: one row per server of the chosen harness.
@MainActor
struct AgentIntegrationsSection: View {
    @ObservedObject var model: HarnessIntegrationsModel

    static func footnote(_ harness: CLIProviderID?, allowActions: Bool) -> String {
        let name = harness.map(HarnessSettingsModel.name) ?? "your coding tool"
        let base = "These are the integrations \(name) already has. Switching one off here keeps it away from the Agent only; \(name) itself is unchanged. To add, remove or sign in to one, use \(name)."
        return allowActions ? base
            : base + " While “\(AgentOtherSection.actionsTitle)” is off, the Agent uses none of them."
    }

    /// Closed until the user opens it: the list is long and rarely needed,
    /// and reading it starts the harness. Servers that do not work stay
    /// behind their own "Show".
    // WHY: .project-docs/decisions/2026-11-29-agent-harness-integrations.md
    @State private var expanded: Bool
    @State private var showsNotWorking: Bool
    @FocusState private var headerFocused: Bool
    @FocusState private var showFocused: Bool

    init(model: HarnessIntegrationsModel, initiallyExpanded: Bool = false, initiallyShowsNotWorking: Bool = false) {
        self.model = model
        _expanded = State(initialValue: initiallyExpanded)
        _showsNotWorking = State(initialValue: initiallyShowsNotWorking)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Integrations")
            MacCard {
                header
                if expanded {
                    MacRowSeparator()
                    list
                }
            }
            if expanded {
                Text(model.settings.acceptMode
                     ? (model.settings.allowActions
                         ? "Accept mode uses directly reachable MCP servers. Telegram may look up a chat name before confirmation."
                         : "Integrations are off. See Allow file edits and commands below.")
                     : Self.footnote(model.active, allowActions: model.settings.allowActions))
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.text3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6).padding(.top, 7)
            }
        }
        .task(id: LoadKey(harness: model.active, expanded: expanded)) {
            // Nothing is started while the section stays closed.
            if expanded { await model.load() }
        }
    }

    private struct LoadKey: Equatable {
        let harness: CLIProviderID?
        let expanded: Bool
    }

    private var header: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.active.map { "\(HarnessSettingsModel.name($0)) integrations" } ?? "Integrations")
                        .font(.system(size: 13))
                        .foregroundStyle(MacSettingsTheme.text)
                    Text(model.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacSettingsTheme.text2)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                if expanded, model.loading { ProgressView().controlSize(.mini) }
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .frame(width: 12)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(MacButtonInteractionStyle(focused: headerFocused))
        .focused($headerFocused)
        .accessibilityLabel("Integrations")
        .accessibilityValue("\(expanded ? "Expanded" : "Collapsed"), \(model.summary)")
        .accessibilityHint(expanded ? "Hide the integrations" : "Show the integrations")
    }

    @ViewBuilder
    private var list: some View {
        if model.active == nil {
            note("Choose a harness above to see its integrations.")
        } else if let error = model.error {
            note(error, problem: true)
        } else if model.integrations.isEmpty {
            note(model.loading ? "Reading integrations…" : "No integrations yet.")
        } else {
            if model.working.isEmpty {
                note("None of them works right now.")
            }
            rows(model.working)
            if !model.notWorking.isEmpty {
                if !model.working.isEmpty { MacRowSeparator() }
                notWorkingToggle
                if showsNotWorking {
                    MacRowSeparator()
                    rows(model.notWorking)
                }
            }
        }
        if model.active != nil {
            MacRowSeparator()
            HStack(spacing: 8) {
                Spacer(minLength: 8)
                MacButton(title: "Refresh") { Task { await model.load(force: true) } }
                    .fixedSize()
                    .disabled(model.loading)
                    .accessibilityHint("Reads the integrations again")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    private func rows(_ integrations: [HarnessIntegration]) -> some View {
        ForEach(Array(integrations.enumerated()), id: \.element.id) { index, integration in
            if index > 0 { MacRowSeparator() }
            let unavailable = model.settings.acceptMode && integration.launch == nil
            IntegrationRow(integration: integration, unavailable: unavailable, isOn: !unavailable && model.isOn(integration),
                           canSwitch: !unavailable && model.canSwitch(integration),
                           set: { model.set($0, for: integration) })
        }
    }

    static func notWorkingLine(_ count: Int, harness: CLIProviderID?) -> String {
        let name = harness.map(HarnessSettingsModel.name) ?? "the harness"
        return count == 1 ? "1 more isn’t working in \(name)" : "\(count) more aren’t working in \(name)"
    }

    private var notWorkingToggle: some View {
        Button { showsNotWorking.toggle() } label: {
            HStack(spacing: 8) {
                Text(model.settings.acceptMode ? "\(model.notWorking.count) unavailable in Accept mode"
                     : Self.notWorkingLine(model.notWorking.count, harness: model.active))
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.text2)
                Spacer(minLength: 8)
                Text(showsNotWorking ? "Hide" : "Show")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.accent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(MacButtonInteractionStyle(focused: showFocused))
        .focused($showFocused)
        .accessibilityLabel(Self.notWorkingLine(model.notWorking.count, harness: model.active))
        .accessibilityHint(showsNotWorking ? "Hide them" : "Show them")
    }

    private func note(_ text: String, problem: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(problem ? MacSettingsTheme.orange : MacSettingsTheme.text2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
    }
}

@MainActor
private struct IntegrationRow: View {
    let integration: HarnessIntegration
    let unavailable: Bool
    let isOn: Bool
    let canSwitch: Bool
    let set: (Bool) -> Void

    private var subtitle: String {
        if unavailable { return "\(integration.originLabel) · Unavailable in Accept mode" }
        if !canSwitch, integration.state != .offInHarness {
            return "\(integration.originLabel) · \(integration.stateLabel) · always on with this harness"
        }
        return "\(integration.originLabel) · \(integration.stateLabel)"
    }

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(dot)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(integration.title)
                    .font(.system(size: 13))
                    .foregroundStyle(MacSettingsTheme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(integration.isProblem ? MacSettingsTheme.orange : MacSettingsTheme.text2)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            MacSwitch(isOn: Binding(get: { isOn }, set: set), size: .compact, label: integration.title)
                .disabled(!canSwitch)
                .opacity(canSwitch ? 1 : 0.45)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(integration.title)
        .accessibilityValue("\(subtitle), \(isOn ? "on" : "off")")
    }

    private var dot: Color {
        switch integration.state {
        case .connected, .available: return MacSettingsTheme.green
        case .needsSignIn, .failed: return MacSettingsTheme.orange
        case .starting, .offInHarness: return MacSettingsTheme.text3
        }
    }
}
