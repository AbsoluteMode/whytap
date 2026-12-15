import AppKit

/// One action the agent wants to take, as the card shows it. Everything the
/// action will do must be readable here: an argument is either in the title or
/// in the details, never dropped.
struct PermissionPrompt: Equatable, Identifiable {
    /// Codex has no tool names for its own actions; these stand for them.
    static let commandTool = "Bash"
    static let filesTool = "Files"

    let id: String          // == the harness's request id
    let toolName: String
    /// Who an integration's action is aimed at ("Ирина\n@irina"), or the
    /// agent's own words about a command.
    let summary: String
    let inputJSON: String    // echoed on allow

    enum Kind: Equatable { case message, integration, command, files }

    private var input: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(inputJSON.utf8))) as? [String: Any] ?? [:]
    }
    private var integration: (server: String, tool: String)? { AgentActionPolicy.integrationTool(toolName) }

    private static let sendingWords: Set<String> = ["send", "reply", "post", "forward", "message", "email", "comment"]
    private static let bodyKeys = ["text", "message", "body", "content", "caption", "comment"]
    private static let fileTools: Set<String> = [filesTool, "Write", "Edit", "NotebookEdit"]

    var kind: Kind {
        if let integration {
            let words = SourceToolClassifier.words(integration.tool)
            return !summary.isEmpty && words.contains(where: Self.sendingWords.contains) ? .message : .integration
        }
        return Self.fileTools.contains(toolName) ? .files : .command
    }

    /// "Telegram · Send message", "Run command", "Edit file".
    var heading: String {
        if let integration { return Self.service(integration.server) + " · " + Self.sentence(integration.tool) }
        switch toolName {
        case Self.commandTool: return "Run command"
        case Self.filesTool:
            let kinds = Set(changes.map(\.kind))
            let verb = kinds == ["add"] ? "Create" : kinds == ["delete"] ? "Delete" : "Edit"
            return changes.count > 1 ? "\(verb) \(changes.count) files" : "\(verb) file"
        case "Write": return "Write file"
        case "Edit", "NotebookEdit": return "Edit file"
        default: return Self.sentence(toolName)
        }
    }

    /// What ⌥Y does, for VoiceOver.
    var verb: String {
        switch kind {
        case .message: return "Send"
        case .command: return toolName == Self.commandTool ? "Run" : "Allow"
        case .files: return "Save"
        case .integration: return "Allow"
        }
    }

    var icon: String {
        switch kind {
        case .message: return "paperplane.fill"
        case .integration: return "puzzlepiece.extension.fill"
        case .command: return "terminal.fill"
        case .files: return "doc.text.fill"
        }
    }

    /// The large line, and a quieter one under it.
    var title: String {
        switch kind {
        case .files: return paths.count == 1 ? (paths[0] as NSString).lastPathComponent : ""
        case .command: return ""
        case .message, .integration:
            return summary.split(separator: "\n").first.map(String.init) ?? titleKey.flatMap { input[$0] as? String } ?? ""
        }
    }
    /// What an action without a recipient is about: an event's or a task's title.
    private var titleKey: String? {
        guard summary.isEmpty else { return nil }
        return ["title", "subject", "name"].first { (input[$0] as? String).map { !$0.isEmpty && $0.count <= 120 } == true }
    }
    var subtitle: String {
        guard integration != nil else { return "" }
        let lines = summary.split(separator: "\n", maxSplits: 1)
        return lines.count == 2 ? String(lines[1]) : ""
    }

    /// A file the message carries: its folder is shown muted, its name bold.
    var attachmentPath: String? {
        guard kind == .message, let path = input["path"] as? String else { return nil }
        return path
    }

    var detailIsProse: Bool { kind == .message }

    var detail: String {
        switch kind {
        case .command:
            guard toolName == Self.commandTool, let command = input["command"] as? String else { return Self.pretty(input) }
            return summary.isEmpty || summary == command ? command : command + "\n\n" + "Agent’s note: " + summary
        case .files:
            if toolName == Self.filesTool {
                return changes.isEmpty ? (summary.isEmpty ? Self.pretty(input) : summary)
                    : changes.map { $0.path + ($0.diff.isEmpty ? "" : "\n" + $0.diff) }.joined(separator: "\n\n")
            }
            guard let path = paths.first else { return Self.pretty(input) }
            if let text = input["content"] as? String { return path + "\n\n" + text }
            if let old = input["old_string"] as? String, let new = input["new_string"] as? String {
                return path + "\n\n" + Self.marked(old, "- ") + "\n" + Self.marked(new, "+ ")
            }
            return Self.pretty(input)
        case .message, .integration:
            var rest = input
            // Shown as the title already.
            if !summary.isEmpty, let key = AgentNameIndex.targetKey(in: rest) { rest[key] = nil }
            if let titleKey { rest[titleKey] = nil }
            if attachmentPath != nil { rest["path"] = nil }
            let bodyKey = Self.bodyKeys.first { rest[$0] is String }
            let body = bodyKey.flatMap { rest.removeValue(forKey: $0) as? String }
            let lines = rest.keys.sorted().map { "\(Self.sentence($0)): \(Self.plain(rest[$0] as Any))" }
            return ([lines.joined(separator: "\n")] + [body ?? ""]).filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
    }

    // MARK: Pieces

    private var changes: [(path: String, kind: String, diff: String)] {
        (input["changes"] as? [[String: Any]] ?? []).map {
            ($0["path"] as? String ?? "", $0["kind"] as? String ?? "", $0["diff"] as? String ?? "")
        }
    }
    private var paths: [String] {
        if toolName == Self.filesTool { return changes.map(\.path) }
        return (input["file_path"] as? String ?? input["notebook_path"] as? String).map { [$0] } ?? []
    }

    /// "claude_ai_Google_Drive" → "Google Drive", "plugin_slack_slack" → "Slack".
    static func service(_ server: String) -> String {
        var name = server
        for prefix in ["claude_ai_", "claude.ai "] where name.hasPrefix(prefix) { name.removeFirst(prefix.count) }
        if name.hasPrefix("plugin_") || name.hasPrefix("plugin:") {
            name = name.split(whereSeparator: { $0 == "_" || $0 == ":" }).last.map(String.init) ?? name
        }
        name = name.replacingOccurrences(of: "_", with: " ")
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// "send_message" → "Send message".
    static func sentence(_ name: String) -> String {
        let text = SourceToolClassifier.words(name).joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private static func marked(_ text: String, _ mark: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { mark + $0 }.joined(separator: "\n")
    }

    private static func plain(_ value: Any) -> String {
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "yes" : "no" }
        if let scalar = value as? String { return scalar }
        if let number = value as? NSNumber { return number.stringValue }
        return pretty(value)
    }

    private static func pretty(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Arm on presentation. Pressing or releasing Option is part of the chord
/// and must not restart the delay or cancel a valid decision.
@MainActor
final class AgentApprovalKeys {
    private var presented = ContinuousClock.now

    func reset() { presented = .now }

    /// A Yes typed just as the card appears was meant for something else.
    func accepts(_ allow: Bool) -> Bool {
        !allow || presented.duration(to: .now) >= .milliseconds(500)
    }

    func handle(keyCode: UInt32, flags: NSEvent.ModifierFlags, repeating: Bool,
                decide: (Bool) -> Void) -> Bool {
        guard let allow = HotkeyConfiguration.agentDecision(keyCode: keyCode, flags: flags) else { return false }
        guard !repeating, accepts(allow) else { return true }
        decide(allow)
        return true
    }
}

/// ⌥Y and ⌥N while a card is on screen. They work from any app, so the card
/// never takes the keyboard away from what the user is typing.
// WHY: .project-docs/decisions/2026-12-13-agent-accept.md
@MainActor
final class AgentApprovalHotkeys {
    private var monitors: [CarbonHotkeyMonitor] = []

    /// False when macOS refused a shortcut (another app holds it).
    func start(_ decide: @escaping @MainActor (Bool) -> Void) -> Bool {
        stop()
        let pairs = [(HotkeyConfiguration.agentAccept, CarbonHotkeyMonitor.agentAcceptHotKeyID, true),
                     (HotkeyConfiguration.agentDecline, CarbonHotkeyMonitor.agentDeclineHotKeyID, false)]
        for (combo, id, allow) in pairs {
            let monitor = CarbonHotkeyMonitor(keyCode: combo.keyCode, modifiers: combo.modifiers, hotKeyIDValue: id,
                                              onHotkey: { MainActor.assumeIsolated { decide(allow) } })
            do { try monitor.start() } catch { stop(); return false }
            monitors.append(monitor)
        }
        return true
    }

    func stop() {
        monitors.forEach { $0.stop() }
        monitors = []
    }
}
