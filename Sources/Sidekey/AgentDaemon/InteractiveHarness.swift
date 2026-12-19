import Foundation
import os.log

/// One local child per active conversation. Proposals and scheduled tasks never share it.
// WHY: .project-docs/decisions/2026-12-15-interactive-harness.md
final class InteractiveHarness: CLIProvider, @unchecked Sendable {
    typealias Launch = (URL, [String], URL?, [String: String], @escaping (String) -> Void,
                        @escaping (Int32) -> Void) -> ClaudeStdinWriting
    private typealias Output = AsyncStream<AgentSSEEvent>.Continuation
    private let base: any CLIProvider
    private let launch: Launch
    private let idle: TimeInterval
    private let softTimeout: TimeInterval
    private let hardTimeout: TimeInterval
    private let queue = DispatchQueue(label: "com.sidekey.agent.interactive", qos: .userInitiated)
    private var child: ClaudeStdinWriting?
    private var rpc: CodexConversation?
    /// Claude Code's questions, when this child may ask.
    private var gate: ClaudeActionGate?
    /// Cards still waiting, so a second press is not a second answer.
    private var cards: Set<String> = []
    private var options: AgentRunOptions?
    private var configurationDates: [Date?] = []
    private var conversationID: String?
    private var generation = UUID()
    private var expiry: DispatchWorkItem?
    private var watchdog: ProcessIdleWatchdog?
    private var active: Request?
    private var fallback: Task<Void, Never>?
    private let completed = NSLock()
    private var lastID: String?

    private final class Request: @unchecked Sendable {
        let id = UUID()
        let text: String
        let resume: String?
        let options: AgentRunOptions
        let output: Output
        let registry = ClaudeTaskRegistry()
        let receipt = AgentActionReceipt()
        var preview = ""
        var lastText = ""
        let started = ProcessInfo.processInfo.systemUptime
        var sawText = false
        init(_ text: String, _ resume: String?, _ options: AgentRunOptions, _ output: Output) {
            self.text = text
            self.resume = resume
            self.options = options
            self.output = output
        }
    }

    init(_ base: any CLIProvider, idle: TimeInterval = 15 * 60,
         softTimeout: TimeInterval = 45, hardTimeout: TimeInterval = 120,
         launch: @escaping Launch = ClaudeCodeProvider.launch) {
        self.base = base
        self.idle = idle
        self.softTimeout = softTimeout
        self.hardTimeout = hardTimeout
        self.launch = launch
    }

    var id: CLIProviderID { base.id }
    var displayName: String { base.displayName }
    var installURL: URL { base.installURL }
    var lastSessionID: String? { completed.withLock { lastID } }
    func discoverBinary() -> URL? { base.discoverBinary() }
    func probe() async -> ConnectOutcome { await base.probe() }

    func respondToPermission(requestId: String, decision: PermissionDecision) {
        queue.async {
            guard self.active != nil, self.cards.remove(requestId) != nil else { return }
            if let rpc = self.rpc {
                var allow = false
                if case .allow = decision { allow = true }
                guard rpc.decide(requestId, allow: allow) else { return }
            } else {
                self.child?.writeLine(ControlProtocol.controlResponse(requestId: requestId, decision: decision))
            }
            self.watchdog?.release()
        }
    }

    private func interactive(_ options: AgentRunOptions) -> Bool {
        options.onlyTools == nil && options.codexReadOnly == nil
    }

    /// The gesture may overlap process startup with dictation. No prompt or model call here.
    func prepare(_ options: AgentRunOptions, resume: String?) {
        queue.async {
            guard self.active == nil else { return }
            guard self.interactive(options) else { self.close(); return }
            if self.connect(options, resume) { self.expire(after: self.conversationID == nil ? 60 : self.idle) }
        }
    }

    /// Also covers cancellation before the controller starts iterating the stream.
    func cancelTurn() {
        queue.async {
            if self.active != nil { self.close() }
        }
    }

    func shutdownAndWait() {
        queue.sync { close() }
    }

    func shutdown() {
        queue.async { self.fail("Agent settings changed. Check any action before repeating it.") }
    }

    deinit { child?.terminate(); fallback?.cancel(); watchdog?.cancel() }

    func run(prompt: String, resumeSessionID: String?, options: AgentRunOptions) -> AsyncStream<AgentSSEEvent> {
        guard interactive(options) else {
            shutdown()
            return base.run(prompt: prompt, resumeSessionID: resumeSessionID, options: options)
        }
        return AsyncStream { output in
            let request = Request(prompt, resumeSessionID, options, output)
            output.onTermination = { [weak self, token = request.id] reason in
                guard case .cancelled = reason, let self else { return }
                self.queue.async {
                    if self.active?.id == token { self.close() }
                }
            }
            queue.async { self.start(request) }
        }
    }

    private func start(_ request: Request) {
        if active != nil { close() }
        completed.withLock { lastID = nil }
        guard connect(request.options, request.resume) else {
            active = request
            useOneShot(request)
            return
        }
        expiry?.cancel()
        active = request
        let token = request.id
        watchdog = ProcessIdleWatchdog(softTimeout: softTimeout, hardTimeout: hardTimeout, queue: queue, onSoft: { [weak self] in
            guard let self, self.active?.id == token, let pid = self.child?.processIdentifier else { return }
            os_log("agent watchdog soft %{public}@", log: ClaudeCodeProvider.log, type: .default,
                   AgentProcessDiagnostics.snapshot(pid: pid))
        }, onHard: { [weak self] in
            guard let self, self.active?.id == token else { return }
            self.fail(AgentHarnessMessages.stalled)
        })
        watchdog?.start()
        request.output.yield(.started(turnId: token.uuidString, requestId: "", sessionId: request.resume ?? ""))
        if let rpc {
            rpc.start(request.text)
            if !rpc.submitted {
                queue.asyncAfter(deadline: .now() + 15) { [weak self, weak request] in
                    guard let self, let request, self.active === request, self.rpc?.submitted == false else { return }
                    self.useOneShot(request)
                }
            }
        } else {
            child?.writeLine(ControlProtocol.userMessage(request.text))
        }
    }

    private func connect(_ settings: AgentRunOptions, _ resume: String?) -> Bool {
        // Observe configuration changes without reading credential contents.
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = id == .codex ? [".codex/config.toml", ".codex/auth.json"] : [".claude/settings.json"]
        let dates = paths.map { path in
            try? home.appendingPathComponent(path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        if child?.processIdentifier != nil, settings == options, conversationID == resume,
           configurationDates == dates { return true }
        close()
        guard let directory = settings.workingDirectory ?? (try? AgentDaemonWorkingDirectory.ensure()),
              let binary = discoverBinary() else { return false }
        options = settings
        configurationDates = dates
        conversationID = resume
        let key = generation
        let claude = id == .claude
        let args = claude ? ClaudeCodeProvider.arguments(settings, resumeSessionID: resume)
                          : CodexConversation.arguments(settings, directory: directory)
        let env = claude ? ClaudeCodeProvider.childEnvironment() : CodexProvider.childEnvironment(for: binary)
        child = launch(binary, args, directory, env, { [weak self] line in
            guard let self else { return }
            self.queue.async { if self.generation == key { self.receive(line) } }
        }, { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                guard self.generation == key else { return }
                if let request = self.active, self.rpc?.submitted == false { self.useOneShot(request) }
                else { self.fail("The Agent stopped. Check any action before repeating it.") }
            }
        })
        // A different session or configuration may use a different account.
        let names = AgentNameIndex()
        if claude, settings.asksBeforeActions { gate = ClaudeActionGate(workspace: directory, names: names) }
        if !claude {
            rpc = CodexConversation(options: settings, directory: directory, resume: resume, names: names) { [weak self] in
                self?.child?.writeLine($0)
            }
            rpc?.initialize()
        }
        return true
    }

    private func receive(_ line: String) {
        if let rpc {
            let events = rpc.receive(line)
            if events.contains(where: { if case .error = $0 { return true }; return false }), !rpc.submitted {
                // A turn that asks has no other way to run, so its own error is the answer.
                guard let active else { close(); return }
                if active.options.asksBeforeActions { events.forEach(deliver) } else { useOneShot(active) }
                return
            }
            guard active != nil else { return }
            conversationID = rpc.thread ?? conversationID
            watchdog?.kick()
            for event in events { deliver(event) }
        } else {
            if let effects = gate?.receive(controlResponse: line) { return perform(effects) }
            for event in StreamJSONParser.parse(line: line, receipt: active?.receipt) {
                gate?.observe(event)
                guard let active else {
                    if case .initSession = event { continue }
                    close()
                    return
                }
                watchdog?.kick()
                active.registry.observe(event)
                if let gate, case .permissionRequest(let id, let tool, let summary, let input) = event {
                    let effects = gate.request(id: id, tool: tool, summary: summary, inputJSON: input)
                    perform(effects)
                    if effects.contains(.send(ClaudeActionGate.statusRequest)) {
                        let key = generation
                        queue.asyncAfter(deadline: .now() + ClaudeActionGate.statusTimeout) { [weak self] in
                            guard let self, self.generation == key else { return }
                            self.perform(gate.statusTimedOut())
                        }
                    }
                    continue
                }
                switch event {
                case .initSession(let id): conversationID = id
                case .result(let id, let isError, _, let text):
                    conversationID = id ?? conversationID
                    let fallbackText = active.preview.isEmpty ? active.lastText : active.preview
                    if !isError, text?.isEmpty != false, !fallbackText.isEmpty {
                        if fallbackText.trimmingCharacters(in: .whitespacesAndNewlines) == AgentActionReceipt.marker {
                            deliver(.error(code: "action_unconfirmed", message: AgentActionReceipt.unconfirmedMessage, retryable: false))
                            continue
                        }
                        for value in ClaudeEventMapper.map(.result(sessionID: id, isError: false, costUSD: nil, text: fallbackText)) {
                            deliver(value)
                        }
                        continue
                    }
                case .errorCategory:
                    deliver(.statusNarration(text: "Retrying…"))
                    continue
                case .textDelta(let text):
                    active.preview += text
                    deliver(.answerPreview(text: active.preview))
                    continue
                case .assistantText(let text): active.lastText = text
                case .toolUse:
                    if !active.preview.isEmpty { active.lastText = active.preview }
                    active.preview = ""
                default: break
                }
                for mapped in ClaudeEventMapper.map(event, registry: active.registry) { deliver(active.receipt.resolve(mapped)) }
            }
        }
    }

    private func perform(_ effects: [ClaudeActionGate.Effect]) {
        for effect in effects {
            switch effect {
            case .send(let line): child?.writeLine(line)
            case .ask(let event): deliver(event)
            }
        }
    }

    private func deliver(_ event: AgentSSEEvent) {
        guard let active else { return }
        switch event {
        case .permissionRequest(let id, _, _, _):
            // The user may take longer than a stalled process is allowed to.
            cards.insert(id)
            watchdog?.hold()
            active.output.yield(event)
        case .done:
            cards = []
            completed.withLock { lastID = conversationID }
            self.active = nil
            watchdog?.cancel()
            watchdog = nil
            active.output.yield(event)
            active.output.finish()
            if conversationID == nil { close() } else { expire(after: idle) }
        case .error:
            completed.withLock { lastID = conversationID }
            active.output.yield(event)
            close()
        default:
            if case .answerPreview(let text) = event, !text.isEmpty, !active.sawText {
                active.sawText = true
                let ms = Int((ProcessInfo.processInfo.systemUptime - active.started) * 1000)
                os_log("agent first text ms=%{public}d", log: ClaudeCodeProvider.log, type: .default, ms)
            }
            active.output.yield(event)
        }
    }

    /// Compatibility path for an older app-server. Only before the prompt was sent.
    private func useOneShot(_ request: Request) {
        active = nil
        close()
        active = request
        fallback = Task { [weak self, base] in
            guard !Task.isCancelled else { return }
            let stream = base.run(prompt: request.text, resumeSessionID: request.resume, options: request.options)
            for await event in stream {
                guard !Task.isCancelled, let self else { return }
                self.queue.async {
                    guard self.active === request else { return }
                    if case .started = event { return }
                    if case .done = event { self.conversationID = self.base.lastSessionID }
                    self.deliver(event)
                }
            }
            guard let self else { return }
            self.queue.async {
                if self.active === request { self.fail("The Agent stopped before returning an answer.") }
            }
        }
    }

    private func expire(after seconds: TimeInterval) {
        expiry?.cancel()
        let key = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == key, self.active == nil else { return }
            self.close()
        }
        expiry = work
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func fail(_ message: String) {
        guard active != nil else { close(); return }
        deliver(.error(code: "agent_stopped", message: message, retryable: false))
    }

    private func close() {
        generation = UUID()
        watchdog?.cancel()
        watchdog = nil
        expiry?.cancel()
        expiry = nil
        fallback?.cancel()
        fallback = nil
        child?.terminate()
        child = nil
        rpc = nil
        gate = nil
        cards = []
        options = nil
        conversationID = nil
        active?.output.finish()
        active = nil
    }
}
