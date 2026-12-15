import Foundation

/// Only the user's own command is parsed. Selection and tool output can never define a skill.
struct AgentShortcuts {
    enum Route: Equatable {
        case local(String)
        case harness(String)
    }

    private let defaults: UserDefaults
    private let key = "agent.userSkills.v1"
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    static func historyTitle(_ text: String) -> String {
        if text.split(maxSplits: 1, whereSeparator: \.isWhitespace).first?.lowercased() == "/save-skill" {
            return "/save-skill"
        }
        return text
    }

    /// Avoid the synthetic Cmd+C and its settle delay for standalone local commands.
    static func needsSelection(_ input: String) -> Bool {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = query.split(maxSplits: 1, whereSeparator: \.isWhitespace).first?.lowercased() ?? ""
        if ["/skills", "/save-skill", "/forget-skill", "/screen"].contains(command) { return false }
        return arithmetic(query) == nil
    }

    func route(_ input: String, selection: String?, mode: HistoryQueryMode) -> Route {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let result = Self.arithmetic(query) { return .local(result) }
        let parts = query.split(maxSplits: 2, whereSeparator: \.isWhitespace).map(String.init)
        guard let command = parts.first?.lowercased() else { return .harness(input) }
        switch command {
        case "/words", "/chars":
            guard parts.count == 1 else { return .harness(input) }
            guard let selection, !selection.isEmpty else { return .local("Select some text first.") }
            let count = command == "/chars" ? selection.count : selection.split(whereSeparator: \.isWhitespace).count
            return .local(String(count))
        case "/screen":
            let question = query.dropFirst(command.count).trimmingCharacters(in: .whitespacesAndNewlines)
            return .harness("Capture my screen once with the \(AgentHarnessFlags.screenTool) tool, then answer from that image: "
                            + (question.isEmpty ? "Describe my screen." : question))
        case "/skills", "/save-skill", "/forget-skill", "/skill":
            break
        default: return .harness(input)
        }
        var skills = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        if command == "/skills" {
            let names = skills.keys.sorted().map { "/skill " + $0 }.joined(separator: "\n")
            return .local("""
            /screen [question] — share one screen image with the selected model
            /words · /chars — count selected text
            /save-skill name instructions — save locally
            /skill name — use with a new selection
            /forget-skill name — remove
            \(names)
            """)
        }
        guard parts.count >= 2, parts[1].range(of: #"^[\p{L}\p{N}_-]{1,40}$"#, options: .regularExpression) != nil
        else { return .local("Use a short name without spaces. Type /skills for examples.") }
        let name = parts[1].lowercased()
        if command == "/skill" {
            guard let instruction = skills[name] else { return .local("Unknown skill. Type /skills to see saved names.") }
            // One expansion only. The normal harness, selection, tool permissions and approval cards still apply.
            return .harness(instruction + (parts.count == 3 ? "\n" + parts[2] : ""))
        }
        guard mode == .text else { return .local("Type this command to change saved skills.") }
        if command == "/forget-skill" {
            guard parts.count == 2, skills.removeValue(forKey: name) != nil else {
                return .local("Use /forget-skill with one saved name.")
            }
            defaults.set(skills, forKey: key)
            return .local("Removed \(name).")
        }
        guard parts.count == 3, !parts[2].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              parts[2].utf8.count <= 4096, skills.count < 64 else {
            return .local("Use /save-skill name instructions. Limit 64 skills, 4 KB each.")
        }
        guard skills[name] == nil else { return .local("Already saved. Remove it first with /forget-skill \(name).") }
        skills[name] = parts[2]
        defaults.set(skills, forKey: key)
        return .local("Saved locally. Type /skill \(name) to use it.")
    }

    /// Deliberately narrow grammar. No expression evaluator, shell, dates or units.
    static func arithmetic(_ query: String) -> String? {
        guard query.utf8.count <= 120 else { return nil }
        var text = query.lowercased()
        if text.hasPrefix("/calc ") {
            text = text.dropFirst(6).replacingOccurrences(of: "/", with: " ÷ ")
                .replacingOccurrences(of: "-", with: " минус ")
        }
        let pattern = #"^(?:(?:сколько будет|сколько|what is)\s+)?([0-9]{1,12})\s*(\+|×|\*|÷|умножить на|разделить на|плюс|минус|\s[-/]\s)\s*([0-9]{1,12})[?\.]?$"#
        guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        func part(_ i: Int) -> String { (text as NSString).substring(with: match.range(at: i)) }
        guard let left = Decimal(string: part(1)), let right = Decimal(string: part(3)) else { return nil }
        let result: Decimal
        switch part(2).trimmingCharacters(in: .whitespaces) {
        case "+", "плюс": result = left + right
        case "-", "минус": result = left - right
        case "×", "*", "умножить на": result = left * right
        default:
            guard right != 0 else { return nil }
            result = left / right
        }
        return NSDecimalNumber(decimal: result).stringValue
    }
}
