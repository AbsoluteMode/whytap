import Foundation

/// The questions of `codex app-server` about actions: answers the ones about
/// reading, turns the rest into cards and the user's decisions into replies.
/// Used on `InteractiveHarness`'s serial queue. Shapes verified live with
/// codex-cli 0.177.4.
// WHY: .project-docs/decisions/2026-12-13-agent-accept.md
final class CodexApprovals {
    enum Effect: Equatable {
        case send(String)
        case ask(AgentSSEEvent)
    }

    private enum Question { case action, integration }

    private let workspace: URL
    private let names: AgentNameIndex
    private var questions: [String: (id: Any, kind: Question)] = [:]
    /// Paths and diffs of announced file changes: the question names only the item.
    private var fileChanges: [String: [[String: Any]]] = [:]

    init(workspace: URL, names: AgentNameIndex) {
        self.workspace = workspace
        self.names = names
    }

    /// Every item, a subagent's too: its questions reach the same card.
    func observe(_ method: String, _ item: [String: Any]) {
        switch item["type"] as? String {
        case "fileChange" where method == "item/started":
            if let id = item["id"] as? String { fileChanges[id] = item["changes"] as? [[String: Any]] }
        case "fileChange" where method == "item/completed":
            if let id = item["id"] as? String { fileChanges[id] = nil }
        case "mcpToolCall" where method == "item/completed":
            if let server = item["server"] as? String, let tool = item["tool"] as? String,
               item["error"] is NSNull || item["error"] == nil {
                names.learn(server: server, tool: tool, result: item["result"])
            }
        default:
            break
        }
    }

    /// The reply for the user's decision; nil for a question already settled.
    func answer(_ id: String, allow: Bool) -> String? {
        guard let question = questions.removeValue(forKey: id),
              case .send(let line) = reply(question.id, question.kind, allow: allow) else { return nil }
        return line
    }

    /// `{"type": "add"}` in this protocol, a plain string in `codex exec`.
    private static func kind(_ change: [String: Any]) -> String {
        (change["kind"] as? [String: Any])?["type"] as? String ?? change["kind"] as? String ?? "update"
    }

    /// Renames write the destination too. Unknown operations require a card.
    private func canWriteSilently(_ change: [String: Any]) -> Bool {
        guard let path = change["path"] as? String, AgentActionPolicy.canWriteSilently(path, in: workspace),
              let kind = change["kind"] as? [String: Any],
              let op = kind["type"] as? String, ["add", "delete", "update"].contains(op) else { return false }
        for (key, value) in kind where key != "type" && !(value is NSNull) {
            guard ["move_path", "movePath"].contains(key), let target = value as? String,
                  AgentActionPolicy.canWriteSilently(target, in: workspace) else { return false }
        }
        return true
    }

    /// What to do with a request the server sends: a reply, or a card.
    func question(_ method: String, id: Any, _ params: [String: Any]) -> Effect {
        let reason = params["reason"] as? String ?? ""
        switch method {
        case "item/commandExecution/requestApproval":
            let command = params["command"] as? String ?? ""
            if AgentActionPolicy.readsOnly(command: command) { return reply(id, .action, allow: true) }
            // Display context only. The approval reply still contains just the decision.
            var shown = params.filter { !["itemId", "threadId", "turnId", "approvalId", "reason",
                                         "availableDecisions"].contains($0.key) && !($0.value is NSNull) }
            if !command.isEmpty {
                let script = Self.script(command)
                shown["command"] = script
                if script != command { shown["shellInvocation"] = String(command.prefix(while: { $0 != "'" })).trimmingCharacters(in: .whitespaces) }
            }
            return ask(id, .action, tool: PermissionPrompt.commandTool, summary: reason, input: shown)
        case "item/fileChange/requestApproval":
            let changes = fileChanges[params["itemId"] as? String ?? ""] ?? []
            let paths = changes.compactMap { $0["path"] as? String }
            // A change the card cannot show is not one the user can approve.
            guard !paths.isEmpty, paths.count == changes.count else { return reply(id, .action, allow: false) }
            if params["grantRoot"] as? String == nil, changes.allSatisfy(canWriteSilently) {
                return reply(id, .action, allow: true)
            }
            let shown = changes.map { change -> [String: Any] in
                var row = change
                if var metadata = change["kind"] as? [String: Any] {
                    metadata.removeValue(forKey: "type")
                    if !metadata.isEmpty { row["operation_details"] = metadata }
                }
                row["kind"] = Self.kind(change)
                return row
            }
            var preview: [String: Any] = ["changes": shown]
            if let root = params["grantRoot"] as? String { preview["grantRoot"] = root }
            return ask(id, .action, tool: PermissionPrompt.filesTool, summary: reason, input: preview)
        case "mcpServer/elicitation/request":
            // A tool call waiting for approval. A form or a link the server
            // itself wants filled has no place in the island: declined.
            guard let meta = params["_meta"] as? [String: Any], meta["codex_approval_kind"] as? String == "mcp_tool_call",
                  let server = params["serverName"] as? String, let tool = meta["tool_name"] as? String else {
                return reply(id, .integration, allow: false)
            }
            let input = meta["tool_params"] as? [String: Any] ?? [:]
            let mark = (meta["tool_annotations"] as? [String: Any])?["readOnlyHint"] as? Bool
            if AgentActionPolicy.reads(server: server, tool: tool, readOnly: mark) {
                return reply(id, .integration, allow: true)
            }
            return ask(id, .integration, tool: "mcp__\(server)__\(tool)",
                       summary: names.target(server: server, tool: tool, input: input), input: input)
        case "item/permissions/requestApproval":
            // Standing extra access is never granted; single actions are asked.
            return .send(Self.line(["id": id, "result": ["permissions": [String: Any]()]]))
        default:
            return .send(Self.line(["id": id, "error": ["code": -32601, "message": "Not supported by Whytap"]]))
        }
    }

    private func ask(_ id: Any, _ kind: Question, tool: String, summary: String, input: [String: Any]) -> Effect {
        let key = "codex-\(id)"
        questions[key] = (id, kind)
        return .ask(.permissionRequest(id: key, toolName: tool, summary: summary, inputJSON: Self.line(input)))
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
