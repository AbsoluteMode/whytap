import Foundation

/// Only a complete command from the interactive composer or voice transcript
/// can create this request. Neither model tools nor links accept one.
/// WHY: .project-docs/decisions/2026-12-26-agent-panel-navigation.md
struct AgentPanelRequest: Equatable, Sendable {
    enum Destination: String, Sendable {
        case edge = "Edge", caseVault = "Case", history = "History", tasks = "Tasks", display = "Display"
        case settings = "Settings", features = "Features", models = "Keys & models", hotkeys = "Hotkeys"
        case permissions = "Permissions", general = "General", agent = "Agent"
    }

    enum Outcome { case shown, busy, unavailable, declined, unconfirmed }
    typealias Handler = @MainActor (Destination) async throws -> Outcome

    let destination: Destination
    let russian: Bool

    init?(_ input: String) {
        guard input.utf8.count <= 256 else { return nil }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.rangeOfCharacter(from: .newlines) == nil else { return nil }
        let command = text.last == "." || text.last == "!" ? text.dropLast() : text[...]
        var words = command.lowercased().split(whereSeparator: \.isWhitespace)
        if words.first == "please" || words.first == "пожалуйста," { words.removeFirst() }
        guard let verb = words.first, ["открой", "открыть", "покажи", "open", "show"].contains(verb) else { return nil }
        russian = verb != "open" && verb != "show"
        let show = verb == "покажи" || verb == "show"
        words.removeFirst()
        if words.first == "мне" || words.first == "me" { words.removeFirst() }
        if words.first == "the" { words.removeFirst() }
        if words.first == "whytap" { words.removeFirst() }
        if words.suffix(2) == ["в", "whytap"] || words.suffix(2) == ["in", "whytap"] { words.removeLast(2) }
        switch words.joined(separator: " ") {
        case "edge", "меню edge", "edge menu": destination = .edge
        case "case", "кейс", "панель case", "case panel": destination = .caseVault
        case "history", "историю", "историю буфера обмена", "панель history", "history panel": destination = .history
        case "панель задач", "панель tasks", "tasks panel": destination = .tasks
        case "tasks", "задачи":
            guard !show else { return nil } // “Show tasks” asks for the list.
            destination = .tasks
        case "display", "дисплей", "яркость", "панель display", "display panel": destination = .display
        case "settings", "настройки", "настройки whytap", "whytap settings": destination = .settings
        case "features", "функции", "settings features": destination = .features
        case "keys & models", "keys and models", "ключи и модели", "настройки моделей": destination = .models
        case "hotkeys", "горячие клавиши", "сочетания клавиш":
            guard !show else { return nil }
            destination = .hotkeys
        case "hotkey settings", "настройки горячих клавиш": destination = .hotkeys
        case "permissions", "разрешения", "настройки разрешений": destination = .permissions
        case "general settings", "общие настройки", "settings general": destination = .general
        case "agent settings", "настройки агента", "настройки agent": destination = .agent
        default: return nil
        }
    }

    func reply(_ outcome: Outcome) -> String {
        switch outcome {
        case .shown:
            if destination == .agent { return russian ? "Открыл настройки Agent." : "Opened Agent settings." }
            if destination == .caseVault { return russian ? "Открыл панель Case." : "Opened the Case panel." }
            return russian ? "Открыл \(destination.rawValue)." : "Opened \(destination.rawValue)."
        case .busy:
            return russian ? "Whytap сейчас занят." : "Whytap is busy."
        case .declined:
            return russian ? "Действие не разрешено." : "Action declined or disabled."
        case .unavailable:
            return russian ? "Панель недоступна." : "Panel unavailable."
        case .unconfirmed:
            return russian ? "Не удалось подтвердить открытие." : "Couldn’t confirm the panel opened."
        }
    }
}
