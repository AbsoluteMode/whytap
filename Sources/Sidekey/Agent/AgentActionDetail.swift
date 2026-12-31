import Foundation
import WhytapCaseKit

/// Built only from successful, verified application-control responses.
/// A tool label, the model's prose and an approval are never receipts.
// WHY: .project-docs/decisions/2026-12-19-agent-action-check.md
struct AgentActionDetail: Equatable, Sendable {
    let tool: HoverTool
    let line: String
    let label: String

    var symbol: String { HoverToolRegistry.info(for: tool).sfSymbol }
    var history: String { "✓ " + NativeAgentAppControl.markdownLiteral(line) }

    /// Leave a mixed result or shortcut side effect in the readable answer.
    static func saved(_ operation: String, line: String, data: AppControlValue,
                      expected: AppControlValue?) -> Self? {
        guard let fields = data.object else { return nil }
        let tool: HoverTool
        let label: String
        switch operation {
        case "vocab_add", "vocab_remove", "filler_add", "filler_remove":
            let effect = operation.hasSuffix("_remove") ? "removed" : "added"
            guard let terms = fields["terms"]?.array, !terms.isEmpty,
                  terms.allSatisfy({ $0.object?["result"] == .string(effect) && $0.object?["term"]?.string != nil })
            else { return nil }
            tool = operation.hasPrefix("vocab_") ? .vocab : .filler
            label = String(line.drop(while: { !$0.isWhitespace }).dropFirst())
        case "todo_add":
            guard let tasks = fields["tasks"]?.array, !tasks.isEmpty,
                  tasks.allSatisfy({ $0.object?["result"] == .string("added") && $0.object?["title"]?.string != nil })
            else { return nil }
            tool = .tasks
            label = "+ " + (tasks.count == 1 ? tasks[0].object?["title"]?.string ?? "" : String(tasks.count))
        case "hotkey_set":
            guard fields["typesInTextFields"] == nil, fields["takenEverywhere"] == nil else { return nil }
            tool = .hotkeys
            label = line
        case "toolbox_set":
            guard let id = fields["tool"]?.string, let tile = HoverTool(rawValue: id) else { return nil }
            tool = tile
            label = line
        case "set_model", "set_provider", "set_setting":
            guard let saved = fields[operation == "set_setting" ? "value" : "route"],
                  let expected, saved != expected else { return nil }
            tool = .settings
            label = line
        default: return nil
        }
        return Self(tool: tool, line: line, label: label)
    }

    /// Only remove a complete echo. If the reply contains even one more
    /// clause, a warning, a number or a question, it remains an answer.
    static func isAcknowledgement(_ answer: String, detail: Self?) -> Bool {
        var text = answer.lowercased()
        if let last = text.last, ".!".contains(last) { text.removeLast() }
        if ["готово", "done", "✓", "✔", "✅"].contains(text) { return true }
        guard let detail else { return false }
        if text == detail.line.lowercased() { return true }
        let adding = detail.label.hasPrefix("+ ")
        guard adding || detail.label.hasPrefix("− ") else { return false }
        let terms = String(detail.label.dropFirst(2)).lowercased()
        let verbs = adding ? ["добавил", "добавила", "добавлено", "added"] : ["убрал", "убрала", "удалил", "удалила", "удалено", "removed"]
        guard let verb = verbs.first(where: { text == $0 || text.hasPrefix($0 + " ") }) else { return false }
        if text == verb { return true }
        let rest = text.dropFirst(verb.count + 1)
        let list = HoverToolRegistry.info(for: detail.tool).title.lowercased()
        let suffix = (verb == "added" || verb == "removed")
            ? (adding ? " to " : " from ") : (adding ? " в " : " из ")
        return [terms, "«\(terms)»", "\"\(terms)\"", "“\(terms)”", "`\(terms)`"].contains { value in
            rest == value || rest == value + suffix + list
        }
    }

    /// A request for a result takes precedence over an acknowledgement.
    func requestsAnswer(_ prompt: String) -> Bool {
        var request = (prompt.components(separatedBy: NativeAgentQuickRequest.userPrefix).last ?? prompt).lowercased()
        if request.contains("?") { return true }
        // “Add Why to Vocab” and “Add milk to my to-do list” are commands.
        // Exclude only a whole saved value once, leaving any other question intact.
        if label.hasPrefix("+ ") || label.hasPrefix("− "),
           let range = request.range(of: label.dropFirst(2).lowercased(), options: .backwards),
           request[..<range.lowerBound].last?.isLetter == false,
           request[range.upperBound...].first?.isLetter != true {
            request.removeSubrange(range)
        }
        let words = request.replacingOccurrences(of: "to-do list", with: "todo").split { !$0.isLetter }
        let reply: Set<Substring> = [
            "покажи", "скажи", "расскажи", "объясни", "ответь", "уточни", "подтверди", "сообщи", "перечисли",
            "что", "зачем", "почему", "где", "когда", "сколько", "какой", "какие",
            "show", "tell", "explain", "answer", "report", "confirm", "list", "what", "which", "where", "why", "how"
        ]
        return words.contains(where: reply.contains)
    }
}
