import Foundation

/// A single app-server thread. All interaction is on InteractiveHarness's serial queue.
/// Never resubmit after turn/start, even if the server disappears before acknowledging it.
final class CodexConversation {
    typealias Object = [String: Any]
    private let options: AgentRunOptions
    private let directory: URL
    private let resume: String?
    private let write: (String) -> Void
    /// Nil when this conversation may not ask (Bypass mode, reading only).
    private let approvals: CodexApprovals?
    private var requestID = 0
    private var pending: String?
    private var prompt: String?
    private(set) var thread: String?
    private var turn: String?
    private var message: String?
    private var answer = ""
    private var lastMessage = ""
    private var preview = ""
    private var receipt = AgentActionReceipt()
    private var initialized = false
    private(set) var submitted = false

    init(options: AgentRunOptions, directory: URL, resume: String?, names: AgentNameIndex = AgentNameIndex(),
         write: @escaping (String) -> Void) {
        self.options = options
        self.directory = directory
        self.resume = resume
        self.write = write
        approvals = options.asksBeforeActions ? CodexApprovals(workspace: directory, names: names) : nil
    }

    static func arguments(_ options: AgentRunOptions, directory: URL,
                          configured: @autoclosure () -> Set<String> = CodexIntegrationsReader.configuredServers()) -> [String] {
        let configured = options.asksBeforeActions || !options.disabledIntegrations.isEmpty ? configured() : []
        var args = ["app-server"] + AgentHarnessFlags.codexWorkspace(directory) + AgentHarnessFlags.codexMemory
            + (options.asksBeforeActions ? AgentHarnessFlags.codexAsking(configured: configured)
                                         : AgentHarnessFlags.codex(allowActions: options.allowActions))
        if let command = options.whytapMCPCommand {
            args += AgentHarnessFlags.codexMCPConfig(command: command, includeScreen: options.includeScreenTool)
        }
        if !options.disabledIntegrations.isEmpty {
            args += AgentHarnessFlags.codexDisabledIntegrations(options.disabledIntegrations,
                                                               configured: configured)
        }
        return args
    }

    func initialize() {
        send("initialize", ["clientInfo": ["name": "whytap", "title": "Whytap", "version": "1.0"]])
    }

    func start(_ text: String) {
        prompt = text
        receipt = AgentActionReceipt()
        answer = ""
        lastMessage = ""
        message = nil
        preview = ""
        submitted = false
        turn = nil
        advance()
    }

    private var reviewer: String { approvals == nil ? "auto_review" : "user" }

    private func advance() {
        guard initialized, let prompt, pending == nil else { return }
        let actions = options.allowActions
        var params: Object = ["approvalPolicy": actions ? "on-request" : "never"]
        if actions { params["approvalsReviewer"] = reviewer }
        params["model"] = options.model
        params["serviceTier"] = options.serviceTier
        if let thread {
            params["threadId"] = thread
            params["input"] = [["type": "text", "text": prompt]]
            params["effort"] = options.effort
            self.prompt = nil
            submitted = true
            send("turn/start", params)
        } else {
            params["cwd"] = directory.path
            params["sandbox"] = actions ? "workspace-write" : "read-only"
            params["threadId"] = resume
            if resume != nil { params["excludeTurns"] = true }
            send(resume == nil ? "thread/start" : "thread/resume", params)
        }
    }

    private func send(_ method: String, _ params: Object, notification: Bool = false) {
        var object: Object = ["method": method, "params": params]
        if !notification {
            pending = method
            requestID += 1
            object["id"] = requestID
        }
        if let data = try? JSONSerialization.data(withJSONObject: object) {
            write(String(decoding: data, as: UTF8.self))
        }
    }

    private var failure: [AgentSSEEvent] {
        [.error(code: "codex_error", message: submitted
                ? "Codex couldn't finish. Check any action before repeating it."
                : "Codex couldn't prepare the conversation.", retryable: false)]
    }

    private func providerError(_ details: Object?) -> [AgentSSEEvent] {
        guard let message = details?["message"] as? String, !message.isEmpty else { return failure }
        return [.error(code: "codex_error", message: CodexStreamJSONParser.unwrapMessage(message), retryable: false)]
    }

    func receive(_ line: String) -> [AgentSSEEvent] {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Object else { return [] }
        if let method = obj["method"] as? String {
            let params = obj["params"] as? Object ?? [:]
            if let item = params["item"] as? Object { approvals?.observe(method, item) }
            // Only reading is accepted without the user.
            if let id = obj["id"], let approvals, submitted {
                switch approvals.question(method, id: id, params) {
                case .send(let reply): write(reply); return []
                case .ask(let event): return [event]
                }
            }
            if let id = obj["id"] {
                let response: Object
                switch method {
                case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
                    response = ["id": id, "result": ["decision": "decline"]]
                default:
                    response = ["id": id, "error": ["code": -32601, "message": "Unsupported client request"]]
                }
                if let data = try? JSONSerialization.data(withJSONObject: response) {
                    write(String(decoding: data, as: UTF8.self))
                }
                return []
            }
            guard let thread, params["threadId"] as? String == thread, submitted else { return [] }
            return notification(method, params)
        }
        guard let method = pending, obj["id"] as? Int == requestID else { return [] }
        pending = nil
        guard let result = obj["result"] as? Object else { return providerError(obj["error"] as? Object) }
        switch method {
        case "initialize":
            initialized = true
            send("initialized", [:], notification: true)
        case "thread/start", "thread/resume":
            let actions = options.allowActions
            guard let id = (result["thread"] as? Object)?["id"] as? String, !id.isEmpty,
                  resume == nil || id == resume,
                  (result["sandbox"] as? Object)?["type"] as? String == (actions ? "workspaceWrite" : "readOnly"),
                  result["approvalPolicy"] as? String == (actions ? "on-request" : "never"),
                  !actions || result["approvalsReviewer"] as? String == reviewer
            else { return failure }
            thread = id
        case "turn/start":
            guard let id = (result["turn"] as? Object)?["id"] as? String, !id.isEmpty,
                  turn == nil || turn == id else { return failure }
            turn = id
        default: return failure
        }
        advance()
        return []
    }

    /// False for a question that is already settled.
    func decide(_ id: String, allow: Bool) -> Bool {
        guard let reply = approvals?.answer(id, allow: allow) else { return false }
        write(reply)
        return true
    }

    private func notification(_ method: String, _ params: Object) -> [AgentSSEEvent] {
        let info = params["turn"] as? Object
        if method == "turn/started", turn == nil, pending == "turn/start" {
            turn = info?["id"] as? String
        }
        guard let turn, (params["turnId"] as? String ?? info?["id"] as? String) == turn else { return [] }
        let item = params["item"] as? Object
        let kind = item?["type"] as? String
        if let item, method == "item/started" || method == "item/completed" {
            receipt.codex(item, completed: method == "item/completed")
        }
        switch method {
        case "item/started":
            switch kind {
            case "agentMessage":
                message = item?["phase"] as? String == "commentary" ? nil : item?["id"] as? String
                preview = ""
            case "commandExecution":
                return CodexEventMapper.map(.commandStarted(command: item?["command"] as? String ?? ""))
            case "fileChange": return [.toolExecuting(tool: "Files", label: "Editing files")]
            case "mcpToolCall", "dynamicToolCall":
                return [.toolExecuting(tool: "Integration", label: "Using integration")]
            case "webSearch": return [.toolExecuting(tool: "Search", label: "Searching the web")]
            default: break
            }
        case "item/agentMessage/delta":
            guard let message, params["itemId"] as? String == message,
                  let delta = params["delta"] as? String else { return [] }
            preview += delta
            return [.answerPreview(text: preview)]
        case "item/completed" where kind == "agentMessage":
            guard let text = item?["text"] as? String else { return [] }
            lastMessage = text
            guard item?["phase"] as? String != "commentary" else { return [] }
            answer = text
            return [.answerPreview(text: text)]
        case "turn/completed":
            guard info?["status"] as? String == "completed" else { return providerError(info?["error"] as? Object) }
            if answer.isEmpty, lastMessage.trimmingCharacters(in: .whitespacesAndNewlines) != AgentActionReceipt.marker {
                answer = lastMessage
            }
            if answer.isEmpty { answer = "Codex completed without a text reply." }
            submitted = false
            pending = nil
            self.turn = nil
            return CodexEventMapper.map(.agentMessage(text: answer)).map(receipt.resolve) + [.done(sources: [])]
        case "error" where params["willRetry"] as? Bool != true: return providerError(params["error"] as? Object)
        default: break
        }
        return []
    }
}
