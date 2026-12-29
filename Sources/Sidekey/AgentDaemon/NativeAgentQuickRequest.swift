import Foundation
import WhytapCaseKit

/// Only a complete, standalone user command can skip the model. In particular
/// never search a prompt for a command inside evidence or a quoted example.
/// WHY: .project-docs/decisions/2026-12-26-agent-local-requests.md
struct NativeAgentQuickRequest {
    enum Intent: Equatable {
        case addKey(String, name: String?, several: Bool)
        case keys(String)
        case projects
        case tasks
        case hotkeys(String?)
        case whichProject
    }

    let intent: Intent
    let russian: Bool

    static let userPrefix = "User request:\n"

    init?(prompt: String) {
        guard prompt.hasPrefix(Self.userPrefix) else { return nil }
        self.init(request: String(prompt.dropFirst(Self.userPrefix.count)))
    }

    init?(request: String) {
        guard request.utf8.count <= 512 else { return nil }
        var text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isNewline) else { return nil }
        if let last = text.last, ".?!".contains(last) { text.removeLast() }
        russian = text.first.map { ("а"..."я").contains($0.lowercased()) } ?? false
        guard let parsed = Self.parse(text) else { return nil }
        intent = parsed
    }

    // Compile once. Match entire commands, never fragments from a larger prompt.
    private struct Pattern {
        let regex: NSRegularExpression?
        init(_ pattern: String) {
            regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        }

        func match(_ text: String) -> (range: Range<String.Index>, groups: [String])? {
            guard let match = regex?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range, in: text) else { return nil }
            let groups = (1..<match.numberOfRanges).compactMap { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) }
            }
            return (range, groups)
        }

        func removingMatch(from text: String) -> String {
            guard let found = match(text) else { return text }
            return text.replacingCharacters(in: found.range, with: "")
        }
    }

    // Project names with spaces must be delimited. Preserve spelling and
    // case. Case's fixed General project is the only built-in name.
    private static let project = #"([\p{L}\p{N}][\p{L}\p{N}_-]{0,47}|"[\p{L}\p{N}_ -]{1,48}"|«[\p{L}\p{N}_ -]{1,48}»|“[\p{L}\p{N}_ -]{1,48}”)"#
    private static let place = #"(?:в проекте?(?: Case)?|(?:in|to|for) (?:the )?(?:Case )?project) "# + project
    private static let projectLast = Pattern(#" (?:\#(place)|(?:in|to|for) (?:the )?\#(project) (?:Case )?project)(?: (?:в|in) (?:Whytap )?Case)?$"#)
    private static let projectFirst = Pattern("^" + place + " ")
    private static let polite = Pattern(#"^(?:(?:ты )?можешь |(?:can|could|would) you )?(?:please |пожалуйста,? )?"#)
    private static let quantity = #"(?:a |an |one |один |несколько |два |три |several |some |multiple |two |three |[1-9][0-9]? )?"#
    private static let add = Pattern(#"^(?:создай|добавь|создать|добавить|add|create) (?:мне |me )?\#(quantity)(?:(?:Whytap )?Case |API[- ])?(ключ|ключа|ключи|ключей|keys?)(?: (?:named |с именем )?([A-Z][A-Z0-9_]{0,63}))?(?: for me)?$"#)
    private static let caseSuffix = Pattern(#" (?:в|in|to) (?:Whytap )?Case$"#)
    private static let show = Pattern(#"^(?:покажи|показать|перечисли|show|list)(?: мне| me)? (?:мои |my |the )?"#)
    private static let shortcut = Pattern(#"^(?:what(?:'s| is) the (?:hotkey|shortcut) for|какая (?:горячая клавиша|комбинация клавиш) (?:у|для)|какое сочетание клавиш (?:у|для)) ([\p{L}0-9-]+(?: [\p{L}0-9-]+){0,2})$"#)

    private static func parse(_ text: String) -> Intent? {
        let body = polite.removingMatch(from: text)
        let reading = show.removingMatch(from: body)
        if reading != body {
            switch reading.lowercased() {
            case "задачи", "задачи в whytap", "tasks", "whytap tasks", "tasks in whytap": return .tasks
            case "горячие клавиши", "сочетания клавиш", "hotkeys", "keyboard shortcuts", "whytap hotkeys":
                return .hotkeys(nil)
            case "проекты case", "проекты в case", "проекты в whytap case", "case projects", "whytap case projects":
                return .projects
            default: break
            }
        }
        if let title = shortcut.match(body)?.groups.first { return .hotkeys(title) }

        var command = reading
        let match = projectLast.match(command) ?? projectFirst.match(command)
        var location = match?.groups.first
        if let match { command.removeSubrange(match.range) }
        if let raw = location, let first = raw.first, "\"«“".contains(first) {
            location = String(raw.dropFirst().dropLast())
        }
        if location?.caseInsensitiveCompare(CaseProject.generalName) == .orderedSame {
            location = CaseProject.generalName
        }
        if reading != body {
            guard let location, CaseProjectInfo.mcpName(location) == location,
                  ["ключи", "ключи case", "keys", "case keys", "api keys"].contains(command.lowercased()) else { return nil }
            return .keys(location)
        }
        let caseOnly = caseSuffix.removingMatch(from: command)
        guard let parts = add.match(caseOnly)?.groups, let noun = parts.first else { return nil }
        guard let location else {
            return caseOnly != command || caseOnly.lowercased().contains("case ") ? .whichProject : nil
        }
        guard caseOnly == command else { return nil }
        let name = parts.count == 2 ? parts[1] : nil
        let several = !["ключ", "key"].contains(noun.lowercased())
        guard !several || name == nil, CaseKeyDraft(project: location, name: name).isValid else { return nil }
        return .addKey(location, name: name, several: several)
    }
}

extension NativeAgentQuickRequest {
    var operation: String {
        switch intent {
        case .addKey: return "case_open_key_form"
        case .keys: return "case_list_keys"
        case .projects, .whichProject: return "case_list_projects"
        case .tasks: return "whytap_todo_list"
        case .hotkeys: return "whytap_hotkeys_get"
        }
    }

    var arguments: [String: AppControlValue] {
        switch intent {
        case .addKey(let project, let name, _):
            var fields = ["project": AppControlValue.string(project)]
            if let name { fields["name"] = .string(name) }
            return fields
        case .keys(let project): return ["project": .string(project)]
        default: return [:]
        }
    }

    var unavailable: String {
        russian ? "Не удалось выполнить запрос в Whytap." : "Whytap couldn’t complete this request."
    }

    var declined: String {
        russian ? "Действие не разрешено. Ничего не изменилось." : "Action not allowed. Nothing changed."
    }

    private func failure(_ code: String?) -> String {
        switch code.flatMap(CaseDenyReason.init(rawValue:)) {
        case .notRegistered, .unknownAIApp:
            return russian ? "Подключите Whytap Agent в Case → Connect." : "Connect Whytap Agent in Case → Connect."
        case .keyFormUnavailable:
            return russian ? "Форма Case занята или недоступна. Сохраните или отмените текущий черновик."
                : "The Case form is busy or unavailable. Save or cancel the current draft first."
        case .unknownProject:
            return russian ? "Не удалось определить доступный проект Case. Как он называется в точности?"
                : "I couldn’t identify one accessible Case project with that name. What’s the exact project name?"
        case .vaultUnavailable:
            return russian ? "Case недоступен. Проверьте подключение в Case → Connect."
                : "Case is unavailable. Check Case → Connect."
        case .userDeclined, .touchIDFailed, .timedOut:
            return russian ? "Case не подтвердил доступ." : "Case didn’t grant access."
        default: return unavailable
        }
    }

    @MainActor
    func answer(_ response: AppControlResponse) -> String {
        guard let data = response.data.object else { return unavailable }
        guard response.ok else { return failure(data["code"]?.string) }
        switch intent {
        case .addKey(let project, let name, let several):
            if several {
                let next = Self.literal(IslandCaseAddKeyRow.title(projectName: project))
                return russian
                    ? "В Case введите имя и значение первого ключа. Нажмите **Add Key**, затем **\(next)**."
                    : "Enter the first key’s name and value in Case. Click **Add Key**, then **\(next)**."
            }
            let fields = name == nil ? (russian ? "имя и значение" : "name and value") : (russian ? "значение" : "value")
            return russian
                ? "В Case → \(Self.literal(project)) введите \(fields) ключа и нажмите **Add Key**."
                : "In Case → \(Self.literal(project)), enter the key’s \(fields) and click **Add Key**."
        case .keys, .projects, .whichProject:
            guard let names = data["names"]?.array else { return unavailable }
            let rows = names.compactMap { $0.string.map(Self.literal) }
            guard rows.count == names.count else { return unavailable }
            if case .keys(let project) = intent {
                let project = Self.literal(project)
                if rows.isEmpty { return russian ? "В проекте \(project) нет доступных ключей." : "No visible keys in \(project)." }
                return list(rows, title: russian ? "Ключи в проекте \(project)" : "Key names in \(project)")
            }
            if rows.isEmpty { return russian ? "Нет доступных проектов Case." : "No Case projects are visible." }
            let question = russian ? "В какой проект Case добавить ключ?" : "Which Case project should I add the key to?"
            return list(rows, title: intent == .whichProject ? question : (russian ? "Проекты Case" : "Case projects"))
        case .tasks:
            guard let tasks = data["tasks"]?.array else { return unavailable }
            if tasks.isEmpty { return russian ? "Нет активных задач." : "No active tasks." }
            let rows = tasks.compactMap { item -> String? in
                guard let title = item.object?["title"]?.string else { return nil }
                let group = item.object?["project"]?.string.map { $0 + " · " } ?? ""
                return Self.literal(group + title)
            }
            guard rows.count == tasks.count else { return unavailable }
            return list(rows, title: russian ? "Активные задачи" : "Active tasks")
        case .hotkeys(let target):
            guard let hotkeys = data["hotkeys"]?.array else { return unavailable }
            let rows = hotkeys.compactMap { item -> String? in
                guard let row = item.object, let title = row["title"]?.string else { return nil }
                if let target {
                    guard title.caseInsensitiveCompare(target) == .orderedSame else { return nil }
                } else if row["display"]?.string == nil { return nil }
                let keys = row["display"]?.string ?? (russian ? "не назначено" : "not assigned")
                return Self.literal(title + " — " + keys)
            }
            if target != nil {
                return rows.count == 1 ? rows[0] : (russian ? "Как действие называется в Settings → Hotkeys?"
                    : "What’s the action called in Settings → Hotkeys?")
            }
            return list(rows, title: russian ? "Сочетания клавиш" : "Hotkeys")
        }
    }

    private static func literal(_ text: String) -> String {
        NativeAgentAppControl.markdownLiteral(text.components(separatedBy: .newlines).joined(separator: " "))
    }

    private func list(_ rows: [String], title: String) -> String {
        var text = title + "\n"
        var count = text.count
        for row in rows {
            count += row.count + 3
            if count > NativeAgentAppControl.resultLimit - 32 {
                return text + (russian ? "\nСписок сокращён." : "\nList shortened.")
            }
            text += "\n- " + row
        }
        return text
    }
}
