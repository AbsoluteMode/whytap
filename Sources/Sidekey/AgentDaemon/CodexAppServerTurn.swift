import Foundation

/// One Agent turn over `codex app-server`, the only Codex interface that can
/// stop and wait for an answer (`codex exec` never asks). It speaks JSON-RPC
/// line by line on stdio and keeps the conversation in the same Codex thread
/// files, so a thread moves freely between this and `codex exec`.
///
/// No I/O here: lines go in, effects come out, and the provider performs them.
/// Lines arrive on the output queue and answers on the session queue, hence
/// the lock. Shapes verified live with codex-cli 0.177.4.
// WHY: .project-docs/decisions/2026-12-13-agent-accept.md
final class CodexAppServerTurn: @unchecked Sendable {
    enum Effect: Equatable {
        case send(String)
        case event(CodexStreamEvent)
        case ask(id: String, toolName: String, summary: String, inputJSON: String)
        /// The turn is over; the server itself would stay open.
        case finished
    }

    private enum Question { case action, integration }

    private let prompt: String
    private let threadID: String?
    private let workspace: URL
    private let model: String?
    private let effort: String?
    private let names: AgentNameIndex
    private let lock = NSLock()
    private var questions: [String: (id: Any, kind: Question)] = [:]
    /// Paths and diffs of announced file changes: the question names only the item.
    private var fileChanges: [String: [[String: Any]]] = [:]
    private var over = false

    init(prompt: String, threadID: String?, workspace: URL, model: String?, effort: String?, names: AgentNameIndex) {
        self.prompt = prompt
        self.threadID = threadID
        self.workspace = workspace
        self.model = model
        self.effort = effort
        self.names = names
    }

    func start() -> [Effect] {
        [.send(Self.line(["id": 0, "method": "initialize", "params": [
            "clientInfo": ["name": "whytap", "title": "Whytap", "version": "1.0"]]]))]
    }

    func receive(_ line: String) -> [Effect] {
        guard let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard !over else { return [] }
        let params = message["params"] as? [String: Any] ?? [:]
        if let method = message["method"] as? String {
            if let id = message["id"] { return question(method, id: id, params) }
            return notification(method, params)
        }
        guard let id = message["id"] as? Int else { return [] }
        if let error = message["error"] as? [String: Any] {
            return fail(error["message"] as? String)
        }
        return answered(id, message["result"] as? [String: Any] ?? [:])
    }

    /// The user's decision for an `ask`. Empty for a question already settled.
    func answer(_ id: String, allow: Bool) -> [Effect] {
        lock.lock()
        defer { lock.unlock() }
        guard !over, let question = questions.removeValue(forKey: id) else { return [] }
        return [reply(question.id, question.kind, allow: allow)]
    }

    // MARK: - Handshake

    private func answered(_ id: Int, _ result: [String: Any]) -> [Effect] {
        switch id {
        case 0:
            var thread: [String: Any] = [
                "cwd": workspace.path, "sandbox": "workspace-write",
                "approvalPolicy": "on-request", "approvalsReviewer": "user",
            ]
            if let model { thread["model"] = model }
            if let threadID { thread["threadId"] = threadID; thread["excludeTurns"] = true }
            return [.send(Self.line(["method": "initialized", "params": [String: Any]()])),
                    .send(Self.line(["id": 1, "method": threadID == nil ? "thread/start" : "thread/resume", "params": thread]))]
        case 1:
            guard let thread = (result["thread"] as? [String: Any])?["id"] as? String else { return fail(nil) }
            var turn: [String: Any] = ["threadId": thread, "input": [["type": "text", "text": prompt]]]
            if let effort { turn["effort"] = effort }
            return [.event(.threadStarted(threadID: thread)),
                    .send(Self.line(["id": 2, "method": "turn/start", "params": turn]))]
        default:
            return []
        }
    }

    private func fail(_ message: String?) -> [Effect] {
        over = true
        return [.event(CodexStreamJSONParser.streamError(fromWrapped: message) ?? .streamError("Codex turn failed")), .finished]
    }

    // MARK: - Progress

    private func notification(_ method: String, _ params: [String: Any]) -> [Effect] {
        switch method {
        case "item/started", "item/completed":
            guard let item = params["item"] as? [String: Any] else { return [] }
            return self.item(item, started: method == "item/started")
        case "turn/plan/updated":
            let items = (params["plan"] as? [[String: Any]] ?? []).compactMap { step -> CodexTodoItem? in
                (step["step"] as? String).map { CodexTodoItem(text: $0, completed: step["status"] as? String == "completed") }
            }
            return items.isEmpty ? [] : [.event(.todoListUpdated(items: items))]
        case "turn/completed":
            guard let turn = params["turn"] as? [String: Any] else { return fail(nil) }
            if turn["status"] as? String == "failed" {
                return fail((turn["error"] as? [String: Any])?["message"] as? String)
            }
            over = true
            return [.event(.turnCompleted), .finished]
        default:
            // `error` is either retried by Codex or repeated in turn/completed.
            return []
        }
    }

    private func item(_ item: [String: Any], started: Bool) -> [Effect] {
        switch item["type"] as? String {
        case "agentMessage":
            guard !started, let text = item["text"] as? String, !text.isEmpty else { return [] }
            return [.event(.agentMessage(text: text))]
        case "commandExecution":
            guard started, let command = item["command"] as? String else { return [] }
            return [.event(.commandStarted(command: command))]
        case "fileChange":
            guard started, let id = item["id"] as? String, let changes = item["changes"] as? [[String: Any]] else { return [] }
            fileChanges[id] = changes
            let paths = changes.compactMap { $0["path"] as? String }
            return paths.isEmpty ? [] : [.event(.fileChangeStarted(paths: paths, kind: changes.first.map(Self.kind) ?? "update"))]
        case "mcpToolCall":
            if !started, let server = item["server"] as? String { names.learn(server: server, result: item["result"]) }
            return []
        default:
            return []
        }
    }

    /// `{"type": "add"}` in this protocol, a plain string in `codex exec`.
    private static func kind(_ change: [String: Any]) -> String {
        (change["kind"] as? [String: Any])?["type"] as? String ?? change["kind"] as? String ?? "update"
    }

    // MARK: - Questions

    private func question(_ method: String, id: Any, _ params: [String: Any]) -> [Effect] {
        let reason = params["reason"] as? String ?? ""
        switch method {
        case "item/commandExecution/requestApproval":
            let command = params["command"] as? String ?? ""
            if AgentActionPolicy.readsOnly(command: command) { return [reply(id, .action, allow: true)] }
            return [ask(id, .action, tool: PermissionPrompt.commandTool, summary: reason,
                        input: ["command": command.isEmpty ? reason : Self.script(command)])]
        case "item/fileChange/requestApproval":
            let changes = fileChanges[params["itemId"] as? String ?? ""] ?? []
            let paths = changes.compactMap { $0["path"] as? String }
            if !paths.isEmpty, paths.allSatisfy({ AgentActionPolicy.isInside($0, workspace) }) {
                return [reply(id, .action, allow: true)]
            }
            let shown = changes.map { ["path": $0["path"] as? String ?? "", "kind": Self.kind($0), "diff": $0["diff"] as? String ?? ""] }
            return [ask(id, .action, tool: PermissionPrompt.filesTool, summary: reason, input: ["changes": shown])]
        case "mcpServer/elicitation/request":
            // A tool call waiting for approval. A form or a link the server
            // itself wants filled has no place in the island: declined.
            guard let meta = params["_meta"] as? [String: Any], meta["codex_approval_kind"] as? String == "mcp_tool_call",
                  let server = params["serverName"] as? String, let tool = meta["tool_name"] as? String else {
                return [reply(id, .integration, allow: false)]
            }
            let input = meta["tool_params"] as? [String: Any] ?? [:]
            let mark = (meta["tool_annotations"] as? [String: Any])?["readOnlyHint"] as? Bool
            if AgentActionPolicy.reads(server: server, tool: tool, readOnly: mark) {
                return [reply(id, .integration, allow: true)]
            }
            return [ask(id, .integration, tool: "mcp__\(server)__\(tool)",
                        summary: names.target(server: server, input: input), input: input)]
        case "item/permissions/requestApproval":
            // Standing extra access is never granted; single actions are asked.
            return [.send(Self.line(["id": id, "result": ["permissions": [String: Any]()]]))]
        default:
            return [.send(Self.line(["id": id, "error": ["code": -32601, "message": "Not supported by Whytap"]]))]
        }
    }

    private func ask(_ id: Any, _ kind: Question, tool: String, summary: String, input: [String: Any]) -> Effect {
        let key = "codex-\(id)"
        questions[key] = (id, kind)
        return .ask(id: key, toolName: tool, summary: summary, inputJSON: Self.line(input))
    }

    private func reply(_ id: Any, _ kind: Question, allow: Bool) -> Effect {
        let result: [String: Any]
        switch kind {
        case .action: result = ["decision": allow ? "accept" : "decline"]
        case .integration: result = allow ? ["action": "accept", "content": [String: Any]()] : ["action": "decline"]
        }
        return .send(Self.line(["id": id, "result": result]))
    }

    /// The script inside Codex's `/bin/zsh -lc '…'`, when it can be read back.
    private static func script(_ command: String) -> String {
        for shell in ["/bin/zsh", "/bin/bash", "/bin/sh"] {
            let prefix = "\(shell) -lc '"
            if command.hasPrefix(prefix), command.hasSuffix("'"), command.count > prefix.count {
                let inner = command.dropFirst(prefix.count).dropLast()
                if !inner.contains("'") { return String(inner) }
            }
        }
        return command
    }

    private static func line(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
