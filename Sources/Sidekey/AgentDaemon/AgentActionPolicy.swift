import Foundation

/// Decides which of the agent's actions need the user's Yes. Reading never
/// does: the card is only for sending, changing, deleting and running
/// something, so that each card is worth reading.
///
/// The harness asks first (`AgentHarnessFlags`); this drops the questions that
/// are about reading. Whatever it does not recognise stays a question.
// WHY: .project-docs/decisions/2026-12-13-agent-accept.md
enum AgentActionPolicy {
    enum Verdict: Equatable {
        case allow
        case ask
        /// Refused without a card: there is nothing for the user to decide.
        case refuse(String)
    }

    // MARK: Integrations

    /// Words that turn a tool which starts like a read into a write
    /// ("find_and_replace", "get_or_create").
    private static let mixedWords: Set<String> = ["and", "or", "replace", "clear", "reset", "forward", "copy",
                                                  "duplicate", "restore", "import", "rewrite"]
    private static let readWords = SourceToolClassifier.readVerbs.union(["retrieve", "whoami"])

    /// `readOnly` is the server's own mark; nil when the harness does not
    /// pass it on. Without a mark the name decides, and only a clear reading
    /// verb counts.
    static func reads(server: String, tool: String, readOnly: Bool? = nil) -> Bool {
        if readOnly == true { return true }
        let words = SourceToolClassifier.words(tool)
        // Whytap's own tools change only Whytap, on the user's request, and
        // meeting access has its own question. Settings still ask.
        if HarnessIntegration.isWhytap(server) { return !words.contains("set") }
        // The screen, on the server Whytap adds for interactive turns.
        if server == AgentHarnessFlags.screenServerName { return tool == AgentHarnessFlags.screenTool }
        guard readOnly == nil, SourceToolClassifier.nameRule(tool) == nil,
              mixedWords.isDisjoint(with: words) else { return false }
        return words.prefix(2).contains(where: readWords.contains)
    }

    /// "mcp__telegram__send_message" → ("telegram", "send_message").
    static func integrationTool(_ name: String) -> (server: String, tool: String)? {
        guard name.hasPrefix("mcp__") else { return nil }
        let rest = name.dropFirst("mcp__".count)
        guard let split = rest.range(of: "__") else { return nil }
        return (String(rest[..<split.lowerBound]), String(rest[split.upperBound...]))
    }

    // MARK: Claude Code

    /// Tools that start no action themselves; what a subagent or a skill then
    /// does is asked about on its own.
    private static let claudeQuiet: Set<String> = ["Read", "Grep", "Glob", "LS", "NotebookRead", "WebSearch", "WebFetch",
                                                   "ToolSearch", "TodoWrite", "TaskCreate", "TaskUpdate", "TaskGet",
                                                   "TaskList", "TaskOutput", "Task", "Agent", "Skill",
                                                   "ListMcpResourcesTool", "ReadMcpResourceTool"]

    static func claude(tool: String, input: [String: Any], workspace: URL, readOnlyTools: Set<String> = []) -> Verdict {
        if claudeQuiet.contains(tool) { return .allow }
        if let (server, name) = integrationTool(tool) {
            return reads(server: server, tool: name, readOnly: readOnlyTools.contains(tool) ? true : nil) ? .allow : .ask
        }
        switch tool {
        case "Bash":
            return (input["command"] as? String).map(readsOnly(command:)) == true ? .allow : .ask
        case "Write", "Edit", "NotebookEdit":
            let path = input["file_path"] as? String ?? input["notebook_path"] as? String
            return path.map { isInside($0, workspace) } == true ? .allow : .ask
        case "AskUserQuestion", "ExitPlanMode":
            return .refuse("Ask the user in your answer instead.")
        default:
            return .ask
        }
    }

    /// The Agent's own folder holds its memory and drafts, nothing of the
    /// user's. Links are resolved first, so a link out of it does not count.
    static func isInside(_ path: String, _ folder: URL) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let root = resolved(folder).pathComponents
        let file = resolved(URL(fileURLWithPath: path)).pathComponents
        return file.count > root.count && Array(file.prefix(root.count)) == root
    }

    /// `resolvingSymlinksInPath` stops at a missing file, so the closest
    /// existing parent is resolved and the rest is added back.
    private static func resolved(_ url: URL) -> URL {
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while existing.path != "/", (try? FileManager.default.attributesOfItem(atPath: existing.path)) == nil {
            missing.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        return missing.reduce(existing.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }
    }

    // MARK: Commands

    /// True only for a few commands that fetch or filter text, with options
    /// known to be harmless. The harness already runs local reading commands
    /// itself; this covers the ones it stops because they use the network.
    static func readsOnly(command: String) -> Bool {
        guard var stages = pipeline(command) else { return false }
        // Codex wraps the script: /bin/zsh -lc '<script>'.
        if stages.count == 1, stages[0].count == 3, ["/bin/zsh", "/bin/bash", "/bin/sh", "bash", "zsh", "sh"].contains(stages[0][0]),
           ["-lc", "-c"].contains(stages[0][1]) {
            guard let inner = pipeline(stages[0][2]) else { return false }
            stages = inner
        }
        guard let first = stages.first, fetches(first) else { return false }
        return stages.dropFirst().allSatisfy { stage in
            stage.first.map(["head", "tail", "wc", "grep", "jq", "cut"].contains) == true
        }
    }

    private static func fetches(_ words: [String]) -> Bool {
        switch words.first {
        case "curl":
            let flags: Set<String> = ["-s", "-S", "-L", "-f", "-I", "-i", "-sS", "-sL", "-sSL", "-fsSL", "-fsS", "-sf", "-sI",
                                      "--silent", "--show-error", "--location", "--fail", "--head", "--compressed"]
            let rest = words.dropFirst()
            let addresses = rest.filter { !flags.contains($0) }
            return addresses.count == 1 && addresses.allSatisfy { $0.hasPrefix("https://") }
        case "gh":
            guard words.count >= 3, !words.contains("--web"), !words.contains("-w") else { return false }
            if words[1] == "search" { return true }
            return ["pr", "issue", "run", "release", "repo", "workflow"].contains(words[1])
                && ["list", "view", "status", "diff", "checks"].contains(words[2])
        default:
            return false
        }
    }

    /// Splits `a 'b c' | d` into words per stage. Nil for anything that could
    /// do more than that: redirects, several commands, substitutions,
    /// variables, globs, escapes, an open quote.
    static func pipeline(_ command: String) -> [[String]]? {
        var stages: [[String]] = [[]]
        var word: String?
        var quote: Character?
        func flush() {
            if let done = word { stages[stages.count - 1].append(done) }
            word = nil
        }
        for character in command.trimmingCharacters(in: .whitespacesAndNewlines) {
            if let open = quote {
                if character == open { quote = nil; continue }
                if open == "\"", "$`\\".contains(character) { return nil }
                word = (word ?? "") + String(character)
                continue
            }
            switch character {
            case "'", "\"": quote = character; word = word ?? ""
            case " ", "\t": flush()
            case "|":
                flush()
                guard stages.last?.isEmpty == false else { return nil }   // "||" too
                stages.append([])
            case "\n", "\r", "\r\n", ";", "&", "<", ">", "$", "`", "\\", "(", ")", "{", "}", "*", "~", "#", "!", "[", "]":
                return nil
            case "?" where word?.hasPrefix("https://") != true:
                return nil
            default: word = (word ?? "") + String(character)
            }
        }
        guard quote == nil else { return nil }
        flush()
        return stages.allSatisfy { !$0.isEmpty } ? stages : nil
    }
}

/// Names the agent has already seen next to an identifier in an integration's
/// answers ({"id": 12345, "name": "Ирина"}), so the card can say who a message
/// goes to instead of showing a number. In memory only, per integration.
final class AgentNameIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String: String] = [:]
    private static let limit = 5_000

    func learn(server: String, result: Any?) {
        guard let result else { return }
        lock.lock()
        defer { lock.unlock() }
        if names.count > Self.limit { names.removeAll() }
        visit(result, server: server, depth: 0)
    }

    func name(server: String, id: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return names[server + "\n" + id]
    }

    private func visit(_ value: Any, server: String, depth: Int) {
        guard depth < 8 else { return }
        if let list = value as? [Any] {
            for item in list.prefix(1_000) { visit(item, server: server, depth: depth + 1) }
        } else if let object = value as? [String: Any] {
            // A tool's answer as text blocks, each one JSON.
            if object["type"] as? String == "text", let text = object["text"] as? String {
                if depth <= 2, text.utf8.count < 2_000_000, "[{".contains(text.first ?? " "),
                   let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)) {
                    visit(parsed, server: server, depth: depth + 1)
                }
                return
            }
            if let id = Self.scalar(object["id"]),
               let name = ["name", "title", "display_name", "displayName"].lazy.compactMap({ object[$0] as? String })
                   .first(where: { !$0.isEmpty }) {
                let line = String(name.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(120))
                let handle = object["username"] as? String ?? object["email"] as? String
                names[server + "\n" + id] = line + "\n" + (handle.map { String($0.prefix(80)) } ?? "ID \(id)")
            }
            for child in object.values where child is [Any] || child is [String: Any] {
                visit(child, server: server, depth: depth + 1)
            }
        }
    }

    static func scalar(_ value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty || text.count > 200 ? nil : text }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.stringValue }
        return nil
    }

    /// The person or place in a call's arguments, as two lines: the name the
    /// index knows (with its handle), or the argument itself. Empty if none.
    static let targetKeys = ["chat", "chat_id", "chatId", "to", "recipient", "recipients", "channel", "channel_id",
                             "channelId", "user", "user_id", "userId", "email", "conversation_id", "thread_id"]

    static func targetKey(in input: [String: Any]) -> String? {
        targetKeys.first { key in
            if let list = input[key] as? [Any] { return !list.isEmpty && list.allSatisfy { scalar($0) != nil } }
            return scalar(input[key]) != nil
        }
    }

    func target(server: String, input: [String: Any]) -> String {
        guard let key = Self.targetKey(in: input) else { return "" }
        let values = ((input[key] as? [Any]) ?? [input[key] as Any]).compactMap(Self.scalar)
        if values.count == 1 { return name(server: server, id: values[0]) ?? values[0] }
        return values.map { name(server: server, id: $0)?.split(separator: "\n").first.map(String.init) ?? $0 }
            .joined(separator: ", ")
    }
}
