import AppKit
import Combine
import Foundation
import os.log

/// Runs To-do's check of the chosen services on the user's Claude Code: one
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
    private let readIntegrations: () async throws -> [HarnessIntegration]
    private let whytapMCPCommand: () -> [String]?
    private let effort: @MainActor (String?) -> String?
    private let turn: (String, AgentRunOptions) async -> Outcome
    /// A reason to wait, or nil when a check may start now.
    var busy: () -> String? = { nil }
    private let now: () -> Date

    private var timer: Timer?
    private var cached: (at: Date, list: [HarnessIntegration])?

    init(store: TodoConnectorsStore = .shared,
         tasks: @escaping @MainActor () -> [PlannerTask] = { PlannerStore.shared.archive.tasks },
         readIntegrations: @escaping () async throws -> [HarnessIntegration] = { try await ClaudeIntegrationsReader().read() },
         whytapMCPCommand: @escaping () -> [String]? = { AgentHarnessFlags.bundledWhytapMCPCommand },
         effort: @escaping @MainActor (String?) -> String? = { TodoCheckRunner.lowEffort(for: $0) },
         turn: @escaping (String, AgentRunOptions) async -> Outcome = TodoCheckRunner.claudeTurn,
         now: @escaping () -> Date = Date.init) {
        self.store = store
        self.tasks = tasks
        self.readIntegrations = readIntegrations
        self.whytapMCPCommand = whytapMCPCommand
        self.effort = effort
        self.turn = turn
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

    var isDue: Bool {
        guard store.enabled, !store.chosen.isEmpty else { return false }
        guard let last = store.lastAttempt else { return true }
        let passed = now().timeIntervalSince(last)
        return passed < 0 || passed >= TimeInterval(store.intervalMinutes * 60)
    }

    func tick() {
        guard !running, isDue, busy() == nil else { return }
        Task { await check() }
    }

    /// The live reasons to wait: nothing runs behind a locked screen, over a
    /// meeting or while the user talks to Whytap.
    static func liveBusy(appState: AppState) -> String? {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return "Low Power Mode" }
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
           session["CGSSessionScreenIsLocked"] as? Bool == true { return "screen locked" }
        if appState.meetingsCoordinator?.isRecording == true { return "meeting" }
        if appState.agentPhase != .idle { return "Agent busy" }
        if appState.phase == .recording { return "dictation" }
        return nil
    }

    /// One check now. `manual` is the user's "Check now": it reads the
    /// integrations afresh and does not wait for the interval.
    @discardableResult
    func check(manual: Bool = false) async -> Outcome {
        guard !running else { return .failed("A check is already running.") }
        let chosen = store.chosen
        guard !chosen.isEmpty else {
            store.record(status: "Switch on a service to check.", failed: true, checkedFrom: nil)
            return .failed("no services")
        }
        running = true
        defer { running = false }
        let started = now()
        store.recordAttempt(at: started)

        guard let command = whytapMCPCommand() else {
            return fail("To-do can’t be reached from this build of Whytap.")
        }
        let integrations: [HarnessIntegration]
        do {
            integrations = try await integrationsList(fresh: manual, at: started)
        } catch {
            return fail(HarnessIntegrationsModel.message(error, harness: .claude))
        }
        let plan = TodoCheck.plan(chosen: chosen, integrations: integrations)
        guard !plan.services.isEmpty else {
            cached = nil
            return fail("Nothing to check: " + plan.skipped.joined(separator: "; "))
        }

        let before = tasks()
        let since = TodoCheck.windowStart(lastCheck: store.lastCheck, now: started)
        var options = AgentRunOptions(model: store.model, effort: effort(store.model),
                                      allowActions: false, whytapMCPCommand: command)
        options.onlyTools = plan.tools
        os_log("todo check: services=%{public}d tools=%{public}d manual=%{public}d", log: Self.log, type: .default,
               plan.services.count, plan.tools.count, manual ? 1 : 0)
        let outcome = await turn(TodoCheck.prompt(plan: plan, since: since, now: started, tasks: before), options)
        switch outcome {
        case .ok:
            let changes = TodoCheck.changes(before: before, after: tasks())
            store.record(status: TodoCheck.status(added: changes.added, updated: changes.updated, skipped: plan.skipped),
                         failed: false, checkedFrom: started)
            os_log("todo check: ok added=%{public}d updated=%{public}d", log: Self.log, type: .default,
                   changes.added, changes.updated)
        case .failed(let message):
            return fail(message)
        }
        return outcome
    }

    private func fail(_ message: String) -> Outcome {
        store.record(status: message, failed: true, checkedFrom: nil)
        os_log("todo check: failed", log: Self.log, type: .error)
        return .failed(message)
    }

    private func integrationsList(fresh: Bool, at date: Date) async throws -> [HarnessIntegration] {
        if !fresh, let cached, date.timeIntervalSince(cached.at) < Self.integrationsLifetime { return cached.list }
        let list = try await readIntegrations()
        cached = (date, list)
        return list
    }

    /// `low` for a model that says it takes it; otherwise Claude Code's own choice.
    static func lowEffort(for model: String?) -> String? {
        let settings = AgentSettingsStore.shared
        let value = model ?? ClaudeModelCatalog.cliDefaultValue
        guard let option = settings.claudeCatalog.first(where: { $0.value == value }) else { return nil }
        return option.efforts.contains("low") ? "low" : nil
    }

    /// One Claude Code turn of its own: a separate provider, so the Agent's
    /// conversation and its session are untouched.
    static func claudeTurn(prompt: String, options: AgentRunOptions) async -> Outcome {
        let provider = ClaudeCodeProvider()
        guard provider.discoverBinary() != nil else { return .failed("Claude Code isn’t on this Mac.") }
        let work = Task { () -> Outcome in
            var done = false
            var failure: String?
            for await event in provider.run(prompt: prompt, resumeSessionID: nil, options: options) {
                switch event {
                case .done: done = true
                case .error(_, let message, _): failure = failure ?? message
                default: break
                }
            }
            if Task.isCancelled { return .failed("The check took too long and was stopped.") }
            if let failure { return .failed(failure) }
            return done ? .ok : .failed("Claude Code stopped before finishing the check.")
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
