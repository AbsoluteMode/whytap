import Combine
import SwiftUI

/// The services of the user's Claude Code, as To-do's connectors list shows them.
// WHY: .project-docs/decisions/2026-11-30-todo-connectors.md
@MainActor
final class TodoConnectorsModel: ObservableObject {
    let store: TodoConnectorsStore
    let runner: TodoCheckRunner
    let settings: AgentSettingsStore
    @Published private(set) var integrations: [HarnessIntegration] = []
    @Published private(set) var loading = false
    @Published private(set) var loaded = false
    @Published private(set) var error: String?

    private let read: () async throws -> [HarnessIntegration]
    private var forwarding: [AnyCancellable] = []

    init(store: TodoConnectorsStore = .shared, runner: TodoCheckRunner = .shared,
         settings: AgentSettingsStore = .shared,
         read: @escaping () async throws -> [HarnessIntegration] = { try await ClaudeIntegrationsReader().read() }) {
        self.store = store
        self.runner = runner
        self.settings = settings
        self.read = read
        forwarding = [store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                      runner.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                      settings.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }]
    }

    func load(force: Bool = false) async {
        guard !loading, force || !loaded else { return }
        loading = true
        defer { loading = false }
        do {
            integrations = HarnessIntegrationsModel.sorted(try await read())
            error = nil
        } catch {
            integrations = []
            self.error = HarnessIntegrationsModel.message(error, harness: .claude)
        }
        loaded = true
    }

    /// To-do can check it: connected, and it marks at least one tool as read-only.
    static func canCheck(_ integration: HarnessIntegration) -> Bool {
        if case .connected = integration.state { return !integration.readOnlyTools.isEmpty }
        return false
    }

    var checkable: [HarnessIntegration] { integrations.filter(Self.canCheck) }
    var others: [HarnessIntegration] { integrations.filter { !Self.canCheck($0) } }

    /// Why a service cannot be switched on.
    static func reason(_ integration: HarnessIntegration) -> String {
        if case .connected = integration.state { return "No read-only tools" }
        return integration.stateLabel
    }

    static func subtitle(_ integration: HarnessIntegration) -> String {
        guard case .connected(let tools) = integration.state else { return integration.originLabel }
        return "\(integration.originLabel) · reads with \(integration.readOnlyTools.count) of \(tools) tools"
    }

    static func intervalTitle(_ minutes: Int) -> String {
        minutes == 60 ? "1 hour" : "\(minutes) minutes"
    }

    var modelTitle: String {
        guard let model = store.model else { return "Claude Code’s default" }
        return settings.claudeCatalog.first { $0.value == model }?.displayName ?? model
    }

    /// The line under the controls: what the last check did, and when.
    func statusLine(now: Date = Date()) -> (text: String, isProblem: Bool) {
        if runner.running { return ("Checking…", false) }
        guard let status = store.lastStatus else { return ("Not checked yet", false) }
        guard let at = store.lastAttempt else { return (status, store.lastFailed) }
        let formatter = DateFormatter()
        formatter.dateStyle = Calendar.current.isDate(at, inSameDayAs: now) ? .none : .short
        formatter.timeStyle = .short
        return ("\(formatter.string(from: at)) · \(status)", store.lastFailed)
    }
}

/// Settings → Features → To-do: the services To-do checks, the rule for each,
/// a prompt for adding one, and how often and with which model it checks.
// WHY: .project-docs/decisions/2026-11-30-todo-connectors.md
@MainActor
struct TodoConnectorsSection: View {
    @ObservedObject var model: TodoConnectorsModel
    var copyText: (String) -> Void = FeaturesEnvironment.copyToClipboard
    @State private var showsOthers = false

    static let switchTitle = "Check my services"
    static let switchSubtitle = "Your Claude Code reads the services you switch on and adds what needs you to To-do. It can only read them."
    static let footnote = "A check is one Claude Code request on your own plan: the text it reads goes to Claude Code and nowhere else. It may use only the tools a service marks as read-only, and To-do’s own. It never sends, answers, changes or deletes anything, and it never closes a task. To add a service or sign in to one, use Claude Code."
    static let ownText = "Describe the service. Your coding agent connects it to Claude Code, so it appears in the list above, or writes a script that adds tasks on its own schedule."
    static let rulePlaceholder = "Rule: what counts as a task here"

    private var store: TodoConnectorsStore { model.store }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Connectors")
            MacCard {
                MacRow(title: Self.switchTitle, subtitle: Self.switchSubtitle) {
                    MacSwitch(isOn: Binding(get: { store.enabled }, set: { store.enabled = $0 }),
                              label: Self.switchTitle)
                }
                if store.enabled {
                    MacRowSeparator()
                    list
                }
            }
            if store.enabled {
                Text(Self.footnote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.text3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6).padding(.top, 7)
            }
            CodingAgentPromptCard(title: "Add your own", text: Self.ownText,
                                  prompt: CodingAgentPrompt.todoConnector(), copy: copyText)
                .padding(.top, 18)
            if store.enabled {
                checking.padding(.top, 18)
            }
        }
        .task(id: store.enabled) {
            // Claude Code is started only once the user turns checking on.
            guard store.enabled else { return }
            await model.load()
            await model.settings.refreshClaudeCatalog()
        }
    }

    @ViewBuilder
    private var list: some View {
        if let error = model.error {
            note(error, problem: true)
        } else if !model.loaded {
            note("Reading Claude Code’s services…")
        } else if model.integrations.isEmpty {
            note("Claude Code has no services yet.")
        } else {
            if model.checkable.isEmpty { note("None of them can be checked right now.") }
            ForEach(Array(model.checkable.enumerated()), id: \.element.id) { index, integration in
                if index > 0 { MacRowSeparator() }
                TodoConnectorRow(integration: integration, subtitle: TodoConnectorsModel.subtitle(integration),
                                 isOn: store.isOn(integration.name), canSwitch: true,
                                 rule: Binding(get: { store.rule(for: integration.name) },
                                               set: { store.setRule($0, for: integration.name) }),
                                 set: { store.set($0, for: integration.name) })
            }
            if !model.others.isEmpty {
                if !model.checkable.isEmpty { MacRowSeparator() }
                othersToggle
                if showsOthers {
                    ForEach(model.others) { integration in
                        MacRowSeparator()
                        TodoConnectorRow(integration: integration,
                                         subtitle: "\(integration.originLabel) · \(TodoConnectorsModel.reason(integration))",
                                         isOn: false, canSwitch: false, rule: .constant(""), set: { _ in })
                    }
                }
            }
        }
        MacRowSeparator()
        HStack(spacing: 8) {
            if model.loading { ProgressView().controlSize(.mini) }
            Spacer(minLength: 8)
            MacButton(title: "Refresh") { Task { await model.load(force: true) } }
                .fixedSize()
                .disabled(model.loading)
                .accessibilityHint("Reads Claude Code’s services again")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    static func othersLine(_ count: Int) -> String {
        count == 1 ? "1 more can’t be checked" : "\(count) more can’t be checked"
    }

    private var othersToggle: some View {
        Button { showsOthers.toggle() } label: {
            HStack(spacing: 8) {
                Text(Self.othersLine(model.others.count))
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.text2)
                Spacer(minLength: 8)
                Text(showsOthers ? "Hide" : "Show")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.accent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.othersLine(model.others.count))
        .accessibilityHint(showsOthers ? "Hide them" : "Show them")
    }

    private var checking: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Checking")
            MacCard {
                MacRow(title: "Check every") {
                    MacMenu(title: TodoConnectorsModel.intervalTitle(store.intervalMinutes), minWidth: 110) {
                        ForEach(TodoConnectorsStore.intervals, id: \.self) { minutes in
                            Button(TodoConnectorsModel.intervalTitle(minutes)) { store.intervalMinutes = minutes }
                        }
                    }
                    .fixedSize()
                }
                MacRowSeparator()
                MacRow(title: "Harness", subtitle: "Only Claude Code can be held to reading.") {
                    Text("Claude Code")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MacSettingsTheme.text2)
                }
                MacRowSeparator()
                MacRow(title: "Model", subtitle: "Separate from the Agent’s model. A small fast one is enough.") {
                    MacMenu(title: model.modelTitle, minWidth: 150) {
                        Button("Claude Code’s default") { store.model = nil }
                        ForEach(model.settings.claudeCatalog.filter { !$0.isCLIDefault }) { option in
                            Button(option.displayName) { store.model = option.value }
                        }
                    }
                    .fixedSize()
                }
                MacRowSeparator()
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if model.runner.running { ProgressView().controlSize(.mini) }
                    let line = model.statusLine()
                    Text(line.text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(line.isProblem ? MacSettingsTheme.orange : MacSettingsTheme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    MacButton(title: "Check now") { Task { await model.runner.check(manual: true) } }
                        .fixedSize()
                        .disabled(model.runner.running || store.chosen.isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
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
private struct TodoConnectorRow: View {
    let integration: HarnessIntegration
    let subtitle: String
    let isOn: Bool
    let canSwitch: Bool
    @Binding var rule: String
    let set: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 11) {
                TodoSourceIcon(source: integration.title, size: 18)
                    .frame(width: 20, height: 20)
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
            if isOn {
                MacField(placeholder: TodoConnectorsSection.rulePlaceholder, text: $rule)
                    .padding(.leading, 31)
                    .accessibilityLabel("Rule for \(integration.title)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
