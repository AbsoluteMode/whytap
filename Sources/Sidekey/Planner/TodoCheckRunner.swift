import AppKit
import Combine
import Foundation
import os.log

/// Runs To-do's check of the chosen services on the user's Claude Code or Codex: one
/// turn for all of them, every N minutes, reading only.
///
/// A check is skipped, not queued, while the screen is locked, a meeting is
/// being recorded, the Agent or a Drop is busy or the Mac saves power; the
/// next minute tries again. Two checks never overlap, and one that takes too
/// long is stopped. The reading window moves only after a check that worked.
// WHY: .project-docs/decisions/2026-11-30-todo-connectors.md
@MainActor
final class TodoCheckRunner: ObservableObject {
    static let shared = TodoCheckRunner()
    static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "todo.check")
    /// A turn that has not finished by then is stopped.
    static let timeout: TimeInterval = 240
    /// The list of Claude Code's integrations is read again after this long.
    static let integrationsLifetime: TimeInterval = 30 * 60

    enum Outcome: Equatable {
        case ok
        case failed(String)
    }

    @Published private(set) var running = false

    private let store: TodoConnectorsStore
    private let tasks: @MainActor () -> [PlannerTask]
    private let readIntegrations: (CLIProviderID) async throws -> [HarnessIntegration]
    private let whytapMCPCommand: () -> [String]?
    private let effort: @MainActor (CLIProviderID, String?) -> String?
    private let turn: (CLIProviderID, String, AgentRunOptions) async -> Outcome
    /// One turn whose answer is read (learning how to ask a service).
    private let ask: (CLIProviderID, String, AgentRunOptions) async -> String?
    /// One request Whytap makes to a server itself: launch, method, params as JSON.
    private let direct: (MCPLaunch, String, Data) async throws -> Data
    /// After a check that failed, found items wait this long before the next try.
    static let retryAfterFailure: TimeInterval = 10 * 60
    private var noCheckBefore: Date?
    /// A reason to wait, or nil when a check may start now.
    var busy: () -> String? = { nil }
    private let now: () -> Date

    private var timer: Timer?
    private var cached: (at: Date, harness: CLIProviderID, list: [HarnessIntegration])?

    init(store: TodoConnectorsStore = .shared,
         tasks: @escaping @MainActor () -> [PlannerTask] = { PlannerStore.shared.archive.tasks },
         readIntegrations: @escaping (CLIProviderID) async throws -> [HarnessIntegration] = HarnessIntegrationsModel.liveRead,
         whytapMCPCommand: @escaping () -> [String]? = { AgentHarnessFlags.bundledWhytapMCPCommand },
         effort: @escaping @MainActor (CLIProviderID, String?) -> String? = { TodoCheckRunner.lowEffort(harness: $0, model: $1) },
         turn: @escaping (CLIProviderID, String, AgentRunOptions) async -> Outcome = TodoCheckRunner.liveTurn,
         ask: @escaping (CLIProviderID, String, AgentRunOptions) async -> String? = TodoCheckRunner.liveAsk,
         direct: @escaping (MCPLaunch, String, Data) async throws -> Data = TodoCheckRunner.liveDirect,
         now: @escaping () -> Date = Date.init) {
        self.store = store
        self.tasks = tasks
        self.readIntegrations = readIntegrations
        self.whytapMCPCommand = whytapMCPCommand
        self.effort = effort
        self.turn = turn
        self.ask = ask
        self.direct = direct
        self.now = now
    }

    /// Looks once a minute whether a check is due.
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// A model check is due for the services Whytap cannot ask by itself.
    var isDue: Bool {
        guard store.enabled, store.chosen.contains(where: { $0.recipe == nil }) else { return false }
        return Self.due(store.lastAttempt, minutes: store.intervalMinutes, now: now())
    }

    static func due(_ last: Date?, minutes: Int, now: Date) -> Bool {
        guard let last else { return true }
        let passed = now.timeIntervalSince(last)
        return passed < 0 || passed >= TimeInterval(minutes * 60)
    }

    func tick() {
        guard !running, store.enabled, !store.chosen.isEmpty, busy() == nil else { return }
        Task { await pass() }
    }

    /// One look: learn how to ask the services not yet settled, ask the ones
    /// whose time has come (no model), then run a model check only for
    /// services with something new and, at the user's interval, for the
    /// ones only the harness can reach. `force` is the user's "Check now".
    // WHY: .project-docs/decisions/2026-11-30-todo-polling.md
    @discardableResult
    func pass(force: Bool = false) async -> Outcome? {
        guard !running, store.enabled || force else { return nil }
        let time = now()
        let chosen = store.chosen
        let unsettled = chosen.filter { !$0.isResolved }
        let toAsk = chosen.filter { $0.recipe != nil && (force || Self.due($0.lastPoll, minutes: $0.pollMinutes, now: time)) }
        guard force || !unsettled.isEmpty || !toAsk.isEmpty || isDue else { return nil }
        if !unsettled.isEmpty || !toAsk.isEmpty {
            running = true
            if let integrations = try? await integrationsList(store.harness, fresh: force, at: time) {
                for connector in unsettled { await settle(connector.name, integrations: integrations, at: time) }
                for connector in toAsk { await poll(connector.name, integrations: integrations, at: time) }
            }
            running = false
        }
        let modelDue = force || isDue
        var names = Set(store.chosen.filter { !$0.pending.isEmpty }.map(\.name))
        if let wait = noCheckBefore, time < wait, !modelDue { names = [] }
        if modelDue { names.formUnion(store.chosen.filter { force || $0.recipe == nil }.map(\.name)) }
        guard force || !names.isEmpty else { return nil }
        return await check(manual: force, only: force ? nil : names, movesWindow: modelDue)
    }

    private var harnessName: String { store.harness == .codex ? "Codex" : "Claude Code" }

    /// Decides how one service is watched: asked directly with a learned
    /// recipe, or left to the model with the reason why.
    private func settle(_ name: String, integrations: [HarnessIntegration], at time: Date) async {
        let harness = store.harness
        guard let integration = integrations.first(where: { $0.name == name }),
              TodoCheck.canCheck(integration, harness: harness) else { return }
        func leave(_ note: String) { store.update(name) { $0.pollNote = note } }
        guard let launch = integration.launch else {
            return leave("Only \(harnessName) can reach it, so each look needs a model.")
        }
        guard let list = try? await direct(launch, "tools/list", Data("{}".utf8)) else {
            return leave("Whytap couldn’t reach it directly.")
        }
        let tools = TodoPoll.readOnlyTools(inList: list)
        guard !tools.isEmpty else { return leave("It marks no tool as read-only.") }
        let base = TodoCheck.plan(harness: harness, chosen: [], integrations: integrations)
        guard base.blocker == nil else { return leave("Codex has a server Whytap can’t keep away.") }
        var options = AgentRunOptions(model: store.model, effort: effort(harness, store.model),
                                      allowActions: false, whytapMCPCommand: whytapMCPCommand())
        if harness == .codex {
            options.codexReadOnly = CodexReadOnlyRun(chosen: [], off: base.off)
        } else {
            options.onlyTools = Array(TodoCheck.todoTools.prefix(1))
        }
        os_log("todo poll: learning", log: Self.log, type: .default)
        guard let answer = await ask(harness, TodoPoll.learnPrompt(service: integration.title, tools: tools), options) else {
            return leave("\(harnessName) could not work out how to ask it.")
        }
        switch TodoPoll.learned(fromAnswer: answer, tools: tools) {
        case .none(let reason):
            leave(reason)
        case .recipe(let recipe):
            store.update(name) { $0.recipe = recipe }
            await poll(name, integrations: integrations, at: time)
            // A recipe whose first ask fails is not kept.
            if store.connector(name)?.pollFailed == true {
                store.update(name) { $0.recipe = nil; $0.pollFailed = false; $0.lastPoll = nil
                                     $0.pollNote = "Its answer to a trial ask was an error." }
            }
        }
    }

    /// Asks one service for its newest items and keeps the ones not seen before.
    private func poll(_ name: String, integrations: [HarnessIntegration], at time: Date) async {
        guard let connector = store.connector(name), let recipe = connector.recipe,
              let launch = integrations.first(where: { $0.name == name })?.launch else { return }
        let since = TodoCheck.windowStart(lastCheck: connector.polledOK, now: time).addingTimeInterval(-120)
        var answer: TodoPoll.Answer?
        if let arguments = TodoPoll.arguments(recipe, since: since, now: time),
           let params = try? JSONSerialization.data(withJSONObject: ["name": recipe.tool, "arguments": arguments]),
           let result = try? await direct(launch, "tools/call", params) {
            answer = TodoPoll.answer(inCall: result, idField: recipe.idField)
        }
        guard let answer else {
            store.update(name) { $0.lastPoll = time; $0.pollFailed = true }
            os_log("todo poll: failed", log: Self.log, type: .error)
            return
        }
        let compared = TodoPoll.compare(answer, seen: connector.seen)
        let found = compared.new.prefix(TodoPoll.maxNewItems).compactMap { answer.texts[$0] }
        store.update(name) {
            $0.lastPoll = time
            $0.polledOK = time
            $0.pollFailed = false
            $0.seen = compared.seen
            $0.pending = Array(($0.pending + found).suffix(TodoPoll.maxNewItems))
        }
        os_log("todo poll: items=%{public}d new=%{public}d", log: Self.log, type: .default,
               answer.ids.count, compared.new.count)
    }

    /// The live reasons to wait: nothing runs behind a locked screen, over a
    /// meeting or while the user talks to Whytap.
    static func liveBusy(appState: AppState) -> String? {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return "Low Power Mode" }
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
           session["CGSSessionScreenIsLocked"] as? Bool == true { return "screen locked" }
        if appState.meetingsCoordinator?.isRecording == true { return "meeting" }
        if appState.agentLiveActive || appState.agentPhase != .idle { return "Agent busy" }
        if appState.phase == .recording { return "dictation" }
        return nil
    }

    /// One model check now. `manual` is the user's "Check now": it reads the
    /// integrations afresh and does not wait for the interval. `only` narrows
    /// it to some services; `movesWindow` is false for a check that did not
    /// cover the services only the harness can reach.
    @discardableResult
    func check(manual: Bool = false, only: Set<String>? = nil, movesWindow: Bool = true) async -> Outcome {
        guard !running else { return .failed("A check is already running.") }
        let chosen = store.chosen.filter { only?.contains($0.name) ?? true }
        guard !chosen.isEmpty else {
            store.record(status: "Switch on a service to check.", failed: true, checkedFrom: nil)
            return .failed("no services")
        }
        running = true
        defer { running = false }
        let started = now()
        if movesWindow { store.recordAttempt(at: started) }
        let harness = store.harness

        guard let command = whytapMCPCommand() else {
            return fail("To Do can’t be reached from this build of Whytap.")
        }
        let integrations: [HarnessIntegration]
        do {
            integrations = try await integrationsList(harness, fresh: manual, at: started)
        } catch {
            return fail(HarnessIntegrationsModel.message(error, harness: harness))
        }
        var plan = TodoCheck.plan(harness: harness, chosen: chosen, integrations: integrations)
        plan.services = plan.services.map { service in
            var service = service
            service.found = store.connector(service.name)?.pending ?? []
            return service
        }
        if let blocker = plan.blocker {
            return fail("Codex has a server Whytap can’t keep away from a check: \(blocker). Rename it or switch it off in Codex.")
        }
        guard !plan.services.isEmpty else {
            cached = nil
            return fail("Nothing to check: " + plan.skipped.joined(separator: "; "))
        }

        let before = tasks()
        let since = TodoCheck.windowStart(lastCheck: store.lastCheck, now: started)
        var options = AgentRunOptions(model: store.model, effort: effort(harness, store.model),
                                      allowActions: false, whytapMCPCommand: command)
        if harness == .codex {
            options.codexReadOnly = CodexReadOnlyRun(chosen: plan.services.map(\.name), off: plan.off)
        } else {
            options.onlyTools = plan.tools
        }
        os_log("todo check: services=%{public}d tools=%{public}d manual=%{public}d", log: Self.log, type: .default,
               plan.services.count, plan.tools.count, manual ? 1 : 0)
        let outcome = await turn(harness, TodoCheck.prompt(plan: plan, since: since, now: started, tasks: before), options)
        switch outcome {
        case .ok:
            let changes = TodoCheck.changes(before: before, after: tasks())
            store.record(status: TodoCheck.status(added: changes.added, updated: changes.updated, skipped: plan.skipped),
                         failed: false, checkedFrom: movesWindow ? started : nil)
            for service in plan.services { store.update(service.name) { $0.pending = [] } }
            noCheckBefore = nil
            os_log("todo check: ok added=%{public}d updated=%{public}d", log: Self.log, type: .default,
                   changes.added, changes.updated)
        case .failed(let message):
            return fail(message)
        }
        return outcome
    }

    private func fail(_ message: String) -> Outcome {
        noCheckBefore = now().addingTimeInterval(Self.retryAfterFailure)
        store.record(status: message, failed: true, checkedFrom: nil)
        os_log("todo check: failed", log: Self.log, type: .error)
        return .failed(message)
    }

    private func integrationsList(_ harness: CLIProviderID, fresh: Bool, at date: Date) async throws -> [HarnessIntegration] {
        if !fresh, let cached, cached.harness == harness,
           date.timeIntervalSince(cached.at) < Self.integrationsLifetime { return cached.list }
        let list = try await readIntegrations(harness)
        cached = (date, harness, list)
        return list
    }

    /// `low` for a model that says it takes it; otherwise the harness's own choice.
    static func lowEffort(harness: CLIProviderID, model: String?) -> String? {
        let settings = AgentSettingsStore.shared
        if harness == .codex {
            guard let model, let option = settings.codexCatalog.first(where: { $0.model == model }) else { return nil }
            return option.efforts.contains("low") ? "low" : nil
        }
        let value = model ?? ClaudeModelCatalog.cliDefaultValue
        guard let option = settings.claudeCatalog.first(where: { $0.value == value }) else { return nil }
        return option.efforts.contains("low") ? "low" : nil
    }

    /// One turn of its own: a separate provider, so the Agent's conversation
    /// and its session are untouched.
    static func liveTurn(harness: CLIProviderID, prompt: String, options: AgentRunOptions) async -> Outcome {
        await liveRun(harness: harness, prompt: prompt, options: options).outcome
    }

    /// The same turn, for its answer.
    static func liveAsk(harness: CLIProviderID, prompt: String, options: AgentRunOptions) async -> String? {
        let run = await liveRun(harness: harness, prompt: prompt, options: options)
        return run.outcome == .ok ? run.answer : nil
    }

    /// Whytap's own request to a server, off the main thread.
    static func liveDirect(_ launch: MCPLaunch, method: String, params: Data) async throws -> Data {
        try await Task.detached(priority: .utility) {
            let object = (try? JSONSerialization.jsonObject(with: params)) as? [String: Any] ?? [:]
            return try MCPDirectClient.request(launch, method: method, params: object)
        }.value
    }

    private struct Run: Sendable {
        var outcome: Outcome
        var answer: String?
    }

    private static func liveRun(harness: CLIProviderID, prompt: String, options: AgentRunOptions) async -> Run {
        let provider: CLIProvider = harness == .codex ? CodexProvider() : ClaudeCodeProvider()
        let name = provider.displayName
        guard provider.discoverBinary() != nil else { return Run(outcome: .failed("\(name) isn’t on this Mac.")) }
        let work = Task { () -> Run in
            var done = false
            var failure: String?
            var answer: String?
            for await event in provider.run(prompt: prompt, resumeSessionID: nil, options: options) {
                switch event {
                case .done: done = true
                case .error(_, let message, _): failure = failure ?? message
                case .finalAnswer(let text): answer = text
                default: break
                }
            }
            if Task.isCancelled { return Run(outcome: .failed("The check took too long and was stopped.")) }
            if let failure { return Run(outcome: .failed(failure)) }
            return Run(outcome: done ? .ok : .failed("\(name) stopped before finishing the check."), answer: answer)
        }
        let watchdog = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if !Task.isCancelled { work.cancel() }
        }
        let outcome = await work.value
        watchdog.cancel()
        return outcome
    }
}
