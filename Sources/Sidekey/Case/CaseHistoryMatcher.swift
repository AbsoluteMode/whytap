import Foundation

private extension CaseHistorySource {
    // Only read conversation text and tool output. Identifiers, paths, tool
    // arguments, instructions, reasoning and image data are not chat text.
    func visit(_ record: [String: Any], text: (String) -> Void) {
        func content(_ value: Any?, toolResults: Bool = false) {
            if let string = value as? String { text(string) }
            guard let blocks = value as? [[String: Any]] else { return }
            for block in blocks {
                guard !Task.isCancelled else { return }
                switch block["type"] as? String {
                case "text", "input_text", "output_text":
                    if let string = block["text"] as? String { text(string) }
                case "tool_result" where toolResults:
                    content(block["content"])
                default: break
                }
            }
        }

        let type = record["type"] as? String
        switch self {
        case .codex:
            guard let item = record["payload"] as? [String: Any] else { return }
            switch (type, item["type"] as? String) {
            case ("response_item", "message"):
                guard let role = item["role"] as? String, role == "user" || role == "assistant" else { return }
                content(item["content"])
            case ("response_item", "function_call_output"), ("response_item", "custom_tool_call_output"):
                content(item["output"])
            case ("event_msg", "user_message"), ("event_msg", "agent_message"):
                content(item["message"])
            case ("event_msg", "exec_command_end"):
                for key in ["stdout", "stderr", "aggregated_output"] { content(item[key]) }
            default: break
            }
        case .claude:
            guard type == "user" || type == "assistant",
                  let message = record["message"] as? [String: Any] else { return }
            content(message["content"], toolResults: true)
        case .cursor, .pi:
            guard let message = record["message"] as? [String: Any],
                  let role = (record["role"] ?? message["role"]) as? String else { return }
            if self == .pi, type != "message" { return }
            switch role {
            case "user", "assistant": content(message["content"], toolResults: true)
            case "tool", "toolResult": content(message["content"])
            default: break
            }
        case .antigravity:
            switch (record["source"] as? String, type) {
            case ("USER_EXPLICIT", "USER_INPUT"):
                guard var request = record["content"] as? String else { return }
                // Synthetic context follows the request in the same string.
                if let opening = request.range(of: "<USER_REQUEST>") {
                    request = String(request[opening.upperBound...])
                }
                for tag in ["</USER_REQUEST>", "<ADDITIONAL_METADATA>", "<USER_SETTINGS_CHANGE>",
                            "<SYSTEM_MESSAGE>", "<EPHEMERAL_MESSAGE>", "<CONTEXT_SUMMARY>"] {
                    if let boundary = request.range(of: tag) { request.removeSubrange(boundary.lowerBound...) }
                }
                text(request)
            case ("MODEL", "PLANNER_RESPONSE"), ("MODEL", "GENERIC"): content(record["content"])
            default: break
            }
        case .opencode:
            guard record["synthetic"] as? Bool != true, record["ignored"] as? Bool != true else { return }
            switch type {
            case "text", "user": content(record["text"])
            case "tool":
                guard let state = record["state"] as? [String: Any] else { return }
                content(state["output"])
                content(state["content"])
                content(state["error"])
            case "shell":
                content(record["output"])
                if let output = record["output"] as? [String: Any] {
                    content(output["stdout"])
                    content(output["stderr"])
                }
            default: break
            }
        case .gemini:
            guard type == "user" || type == "gemini" else { return }
            func parts(_ value: Any?) {
                let items = value as? [Any] ?? [value as Any]
                for item in items {
                    if let string = item as? String { text(string) }
                    guard let part = item as? [String: Any], part["thought"] as? Bool != true else { continue }
                    content(part["text"])
                    if let function = part["functionResponse"] as? [String: Any],
                       let response = function["response"] as? [String: Any] {
                        content(response["output"])
                        content(response["error"])
                    }
                }
            }
            parts(record["content"])
            for call in record["toolCalls"] as? [[String: Any]] ?? [] {
                parts(call["result"])
                content(call["resultDisplay"])
            }
        case .copilot:
            guard let data = record["data"] as? [String: Any] else { return }
            switch type {
            case "user.message", "assistant.message": content(data["content"])
            case "tool.execution_complete":
                if let result = data["result"] as? [String: Any] { content(result["content"]) }
                if let error = data["error"] as? [String: Any] { content(error["message"]) }
            default: break
            }
        case .vscode:
            if let message = record["message"] as? [String: Any] { content(message["text"]) }
            for item in record["response"] as? [Any] ?? [] {
                if let string = item as? String { text(string) }
                guard let part = item as? [String: Any] else { continue }
                switch part["kind"] as? String {
                case nil, "markdownContent": content(part["value"])
                case "toolInvocationSerialized":
                    let details = part["resultDetails"] as? [String: Any]
                    content(details?["output"])
                default: break
                }
            }
        case .cline, .roo:
            guard let role = record["role"] as? String, role == "user" || role == "assistant" else { return }
            content(record["content"], toolResults: true)
        }
    }
}

/// One in-memory index per unlocked scan. Check every possible ending in
/// linear time even with many keys. A suffix alone is never a match.
struct CaseHistoryMatcher {
    private struct Key {
        let id: UUID
        let bytes: Data
    }

    private var endings: [UInt64: [Key]] = [:]
    var isEmpty: Bool { endings.isEmpty }

    init(_ payload: CaseVaultPayload) {
        let names = Set(payload.secrets.map { $0.name.lowercased() })
        let common: Set<String> = ["[case:hidden]", "localhost", "undefined", "password",
                                   "changeme", "development", "production", "disabled"]
        for item in payload.values {
            guard !Task.isCancelled else { break }
            let trimmed = item.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard trimmed.utf8.count >= 8, !names.contains(trimmed), !common.contains(trimmed),
                  Set(trimmed.utf8).count > 1 else { continue }
            let bytes = Data(item.value.utf8)
            guard bytes.count >= 8 else { continue }
            let end = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: $0.count - 8, as: UInt64.self) }
            endings[end, default: []].append(Key(id: item.secretID, bytes: bytes))
        }
    }

    func inspect(_ record: [String: Any], from source: CaseHistorySource, match: (UUID, String) -> Void) {
        guard !isEmpty, !Task.isCancelled else { return }
        var matches: Set<UUID> = []
        source.visit(record) { string in
            var text = string
            text.withUTF8 { bytes in
                guard bytes.count >= 8 else { return }
                let buffer = UnsafeRawBufferPointer(bytes)
                for end in 8...bytes.count {
                    if end.isMultiple(of: 4096), Task.isCancelled { return }
                    let word = buffer.loadUnaligned(fromByteOffset: end - 8, as: UInt64.self)
                    guard let candidates = endings[word] else { continue }
                    for key in candidates where end >= key.bytes.count && !matches.contains(key.id) {
                        let start = end - key.bytes.count
                        if key.bytes.withUnsafeBytes({ memcmp(buffer.baseAddress! + start, $0.baseAddress!, $0.count) == 0 }) {
                            matches.insert(key.id)
                            match(key.id, string)
                        }
                    }
                }
            }
        }
    }
}
