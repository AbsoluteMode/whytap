import Foundation

enum CaseHistorySource: String, CaseIterable, Sendable {
    case codex, claude

    var title: String { self == .codex ? "Codex" : "Claude Code" }
    var folder: String { self == .codex ? ".codex/sessions" : ".claude/projects" }

    // Only read conversation text and tool output. Identifiers, paths, tool
    // arguments, instructions, reasoning and image data are not chat text.
    fileprivate func visit(_ record: [String: Any], text: (String) -> Void) {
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

    func inspect(_ line: Data, from source: CaseHistorySource, matches: inout Set<UUID>) {
        guard !isEmpty, !Task.isCancelled,
              let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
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
                        }
                    }
                }
            }
        }
    }
}
