import Combine
import SwiftUI

/// The services of the user's Claude Code, as To-do's connectors list shows them.
// WHY: .project-docs/decisions/2026-11-30-todo-connectors.md
@MainActor
final class TodoConnectorsModel: ObservableObject {
    let store: TodoConnectorsStore
    let runner: TodoCheckRunner
    let settings: AgentSettingsStore
    private struct ServiceList {
        let harness: CLIProviderID
        let items: [HarnessIntegration]
        let error: String?
    }

    @Published private var list: ServiceList?
    @Published private var request: UUID?
    var loaded: Bool { list?.harness == harness }
    var loading: Bool { request != nil }
    var integrations: [HarnessIntegration] { loaded ? list?.items ?? [] : [] }
    var error: String? { loaded ? list?.error : nil }

    private let read: (CLIProviderID) async throws -> [HarnessIntegration]
    private var forwarding: [AnyCancellable] = []

    init(store: TodoConnectorsStore = .shared, runner: TodoCheckRunner = .shared,
         settings: AgentSettingsStore = .shared,
         read: @escaping (CLIProviderID) async throws -> [HarnessIntegration] = HarnessIntegrationsModel.liveRead) {
        self.store = store
        self.runner = runner
        self.settings = settings
        self.read = read
        forwarding = [store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                      runner.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                      settings.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }]
    }

    var harness: CLIProviderID { store.harness }
    var harnessName: String { HarnessIntegrationsModel.name(harness) }

    /// A slow client can finish after switching to another one and back.
    /// Hide the previous list immediately and only publish the latest request.
    func load(force: Bool = false) async {
        guard !Task.isCancelled, force || !loaded else { return }
        let client = harness
        let id = UUID()
        request = id
        list = nil
        defer { if request == id { request = nil } }
        let result: ServiceList
        do {
            let services = try await read(client)
            result = ServiceList(harness: client, items: HarnessIntegrationsModel.sorted(services), error: nil)
        } catch {
            result = ServiceList(harness: client, items: [], error: HarnessIntegrationsModel.message(error, harness: client))
        }
        guard !Task.isCancelled, request == id, harness == client else { return }
        list = result
    }

    var checkable: [HarnessIntegration] { integrations.filter { TodoCheck.canCheck($0, harness: harness) } }
    var others: [HarnessIntegration] { integrations.filter { !TodoCheck.canCheck($0, harness: harness) } }

    func reason(_ integration: HarnessIntegration) -> String { TodoCheck.reason(integration, harness: harness) }

    static func subtitle(_ integration: HarnessIntegration) -> String {
        guard case .connected(let tools) = integration.state else {
            return "\(integration.originLabel) · reads with its read-only tools"
        }
        return "\(integration.originLabel) · reads with \(integration.readOnlyTools.count) of \(tools) tools"
    }

    struct ModelChoice: Identifiable, Equatable {
        let id: String
        let title: String
    }

    /// The chosen harness's models, without its "default" entry.
    var models: [ModelChoice] {
        if harness == .codex { return settings.codexCatalog.map { ModelChoice(id: $0.model, title: $0.label) } }
        return settings.claudeCatalog.filter { !$0.isCLIDefault }.map { ModelChoice(id: $0.value, title: $0.displayName) }
    }

    var defaultModelTitle: String { "\(harnessName)’s default" }

    func refreshModels() async {
        if harness == .codex { await settings.refreshCodexCatalog() } else { await settings.refreshClaudeCatalog() }
    }

    /// How one switched-on service is watched, in a person's words.
    func watchLine(_ name: String) -> (text: String, asksItself: Bool, isProblem: Bool) {
        guard let connector = store.connector(name) else { return ("", false, false) }
        if let recipe = connector.recipe {
            if connector.pollFailed { return ("Whytap’s last ask with \(recipe.tool) failed; it tries again", true, true) }
            return ("Whytap asks it itself with \(recipe.tool); a model only when something is new", true, false)
        }
        if let note = connector.pollNote { return (note, false, false) }
        return ("Working out how to ask it…", false, false)
    }

    static func pollTitle(_ minutes: Int) -> String {
        minutes == 1 ? "Every minute" : (minutes == 60 ? "Every hour" : "Every \(minutes) min")
    }

    static func intervalTitle(_ minutes: Int) -> String {
        minutes == 60 ? "1 hour" : "\(minutes) minutes"
    }

    var modelTitle: String {
        guard let model = store.model else { return defaultModelTitle }
        return models.first { $0.id == model }?.title ?? model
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

/// Settings → Integrations → To Do: the services To Do checks, the rule for each,
/// a prompt for adding one, and how often and with which model it checks.
// WHY: .project-docs/decisions/2026-11-30-todo-connectors.md
@MainActor
struct TodoConnectorsSection: View {
    @ObservedObject var model: TodoConnectorsModel
    var copyText: (String) -> Void = FeaturesEnvironment.copyToClipboard
    @State private var showsOthers = false
    @FocusState private var othersFocused: Bool

    static let switchTitle = "Check my services"
    static let switchSubtitle = "Claude Code or Codex checks the services you enable and adds items that need your attention to To Do. It only reads those services."
    static func footnote(_ name: String) -> String {
        "Where Whytap can reach a service the way \(name) does, it asks the service itself for new items, with one read-only tool and no model, and \(name) is called only when something new came in. For that it reads how \(name) starts the server (its command, environment and headers) and keeps that in memory only. A check is one \(name) request on your own plan: the text it reads goes to \(name) and nowhere else. It may use only the tools a service marks as read-only and the four To Do tools. It never sends, answers, changes or deletes anything, and it never closes a task. To add a service or sign in to one, use \(name)."
    }
    static let ownText = "Ask your coding agent to connect a service or write a script that adds tasks. Turn on “Check my services” to see the list and refresh it."
    static let codexNote = "Codex runs a check without its plugins and apps: only servers from your Codex configuration can be read."
    static let rulePlaceholder = "Rule: what counts as a task here"

    private var store: TodoConnectorsStore { model.store }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Task services")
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
                Text(Self.footnote(model.harnessName) + (model.harness == .codex ? " " + Self.codexNote : ""))
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.text3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6).padding(.top, 7)
            }
            CodingAgentPromptCard(title: "Add your own", text: Self.ownText,
                                  prompt: CodingAgentPrompt.todoConnector(harness: model.harness), copy: copyText)
                .padding(.top, 18)
            if store.enabled {
                checking.padding(.top, 18)
            }
        }
        .task(id: LoadKey(enabled: store.enabled, harness: model.harness)) {
            // The harness is started only once the user turns checking on.
            guard store.enabled else { return }
            let client = model.harness
            await model.load()
            guard !Task.isCancelled, store.enabled, client == model.harness else { return }
            await model.refreshModels()
        }
    }

    private struct LoadKey: Equatable {
        let enabled: Bool
        let harness: CLIProviderID
    }

    @ViewBuilder
    private var list: some View {
        if let error = model.error {
            note(error, problem: true)
        } else if !model.loaded {
            note("Reading \(model.harnessName)’s services…")
        } else if model.integrations.isEmpty {
            note("\(model.harnessName) has no services yet.")
        } else {
            if model.checkable.isEmpty { note("None of them can be checked right now.") }
            ForEach(Array(model.checkable.enumerated()), id: \.element.id) { index, integration in
                if index > 0 { MacRowSeparator() }
                TodoConnectorRow(integration: integration, subtitle: TodoConnectorsModel.subtitle(integration),
                                 isOn: store.isOn(integration.name), canSwitch: true,
                                 watch: model.watchLine(integration.name),
                                 pollMinutes: store.connector(integration.name)?.pollMinutes ?? TodoPoll.defaultInterval,
                                 setPollMinutes: { store.setPollMinutes($0, for: integration.name) },
                                 learnAgain: { store.forgetRecipe(for: integration.name) },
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
                                         subtitle: "\(integration.originLabel) · \(model.reason(integration))",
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
                .accessibilityHint("Reads the services again")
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
        .buttonStyle(MacButtonInteractionStyle(focused: othersFocused))
        .focused($othersFocused)
        .accessibilityLabel(Self.othersLine(model.others.count))
        .accessibilityHint(showsOthers ? "Hide them" : "Show them")
    }

    private var checking: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Checking")
            MacCard {
                MacRow(title: "Check every", subtitle: "For services only the harness can reach. The others have their own pace above.") {
                    MacMenu(title: TodoConnectorsModel.intervalTitle(store.intervalMinutes), minWidth: 110) {
                        ForEach(TodoConnectorsStore.intervals, id: \.self) { minutes in
                            Button(TodoConnectorsModel.intervalTitle(minutes)) { store.intervalMinutes = minutes }
                        }
                    }
                    .fixedSize()
                }
                MacRowSeparator()
                MacRow(title: "Harness", subtitle: "Each coding tool has its own services.") {
                    MacMenu(title: model.harnessName, minWidth: 110) {
                        ForEach([CLIProviderID.claude, .codex], id: \.self) { id in
                            Button(HarnessIntegrationsModel.name(id)) { store.harness = id }
                        }
                    }
                    .fixedSize()
                }
                MacRowSeparator()
                MacRow(title: "Model", subtitle: "Separate from the Agent’s model. A small fast one is enough.") {
                    MacMenu(title: model.modelTitle, minWidth: 150) {
                        Button(model.defaultModelTitle) { store.model = nil }
                        ForEach(model.models) { option in
                            Button(option.title) { store.model = option.id }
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
                    MacButton(title: "Check now") { Task { await model.runner.pass(force: true) } }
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
    var watch: (text: String, asksItself: Bool, isProblem: Bool) = ("", false, false)
    var pollMinutes = TodoPoll.defaultInterval
    var setPollMinutes: (Int) -> Void = { _ in }
    var learnAgain: () -> Void = {}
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
                    .modifier(ConnectorFieldFeedback())
                    .switchLayoutOnTyping()
                    .padding(.leading, 31)
                    .accessibilityLabel("Rule for \(integration.title)")
                HStack(spacing: 8) {
                    Text(watch.text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(watch.isProblem ? MacSettingsTheme.orange : MacSettingsTheme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if watch.asksItself {
                        MacMenu(title: TodoConnectorsModel.pollTitle(pollMinutes), minWidth: 96) {
                            ForEach(TodoPoll.intervals, id: \.self) { minutes in
                                Button(TodoConnectorsModel.pollTitle(minutes)) { setPollMinutes(minutes) }
                            }
                            Divider()
                            Button("Learn again how to ask it") { learnAgain() }
                        }
                        .fixedSize()
                        .accessibilityLabel("How often Whytap asks \(integration.title)")
                    } else if !watch.text.hasSuffix("…") {
                        MacButton(title: "Try again") { learnAgain() }
                            .fixedSize()
                            .accessibilityHint("Works out again how to ask \(integration.title) without a model")
                    }
                }
                .padding(.leading, 31)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
