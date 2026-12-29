import Foundation

/// Query text stays in the window. Use the displayed keys, not defaults
/// or a second list of bindings. A letter in a chord must be a whole key.
struct HelpSearch {
    private let terms: [String]
    private let isChord: Bool
    let toolMatches: [HoverTool]
    var isEmpty: Bool { terms.isEmpty }

    static func hasQuery(_ text: String) -> Bool {
        !tokens(text).isEmpty
    }

    init(_ text: String) {
        var words = Self.tokens(text)
        // "Right Command" names a modifier. "→" and "right arrow" name a key.
        if words.count == 1 || words.contains("arrow") || words.contains("стрелка"),
           let index = words.firstIndex(where: { Self.directions[$0] != nil }) {
            words[index] = Self.directions[words[index]] ?? words[index]
            words.removeAll { $0 == "arrow" || $0 == "стрелка" }
        }
        let meaningful = words.filter { !Self.filler.contains($0) }
        let hasModifier = words.contains(where: Self.modifiers.contains)
        terms = meaningful.isEmpty || hasModifier ? words : meaningful
        isChord = terms.count > 1 && hasModifier &&
            terms.allSatisfy { $0.count == 1 || Self.modifiers.contains($0) || Self.keyNames.contains($0) }
        toolMatches = !isChord && terms.allSatisfy { $0.count > 1 } && !terms.isEmpty
            ? IslandHoverToolSearch.results(for: terms.joined(separator: " ")) : []
    }

    func answers(in answers: [HelpAnswer]) -> [HelpAnswer] {
        guard !isChord, terms.allSatisfy({ $0.count > 1 }) else { return [] }
        var direct: [HelpAnswer] = []
        var related: [HelpAnswer] = []
        for answer in answers {
            let name = (answer.title + " " + answer.keywords).lowercased()
            if terms.allSatisfy(name.contains) {
                direct.append(answer)
            } else if matches(answer) {
                related.append(answer)
            }
        }
        return direct + related
    }

    private func matches(_ answer: HelpAnswer) -> Bool {
        let text = [answer.title, answer.detail, answer.keywords, answer.topic.rawValue,
                    answer.topic.keywords, answer.destination.label].joined(separator: " ").lowercased()
        return terms.allSatisfy(text.contains)
    }

    func shortcuts(in rows: [HelpHotkeyRowSpec]) -> (rows: [HelpHotkeyRowSpec], hasDirectMatch: Bool) {
        var exact: [HelpHotkeyRowSpec] = []
        var named: [HelpHotkeyRowSpec] = []
        var related: [HelpHotkeyRowSpec] = []
        for row in rows {
            let keys = row.contents.flatMap(Self.keys)
            if keys == terms {
                exact.append(row)
                continue
            }
            // A full chord must not match another shortcut with an extra modifier.
            // Multiple arrows on a single row stand for alternatives.
            if isChord {
                if terms.allSatisfy(keys.contains),
                   keys.allSatisfy({ terms.contains($0) || Self.arrows.contains($0) }) {
                    exact.append(row)
                }
                continue
            }
            let title = [row.title, row.displayTitle, Self.aliases(for: row)].joined(separator: " ").lowercased()
            func matches(_ text: String) -> Bool {
                terms.allSatisfy { keys.contains($0) || ($0.count > 1 && text.contains($0)) }
            }
            if matches(title) {
                named.append(row)
                continue
            }
            let topic = row.topic
            let body = [title, row.detail, row.prefix ?? "", topic.rawValue, topic.keywords]
                .joined(separator: " ").lowercased()
            if row.tool.map(toolMatches.contains) == true || matches(body) { related.append(row) }
        }
        return (exact + named + related, !exact.isEmpty || !named.isEmpty)
    }

    private static func aliases(for row: HelpHotkeyRowSpec) -> String {
        switch row.id {
        case "Drop — voice": return "диктовать диктовка диктовку голосом набрать текст начать остановить"
        case "Meeting record": return "recording записать запись встречу встречи звонок созвон начать остановить"
        case "Agent — text": return "вопрос агенту написать"
        case "Agent — voice": return "спросить агента голосом"
        case "History — paste": return "вставить вставка"
        case "History — select": return "выбрать отметить несколько"
        case "Meeting from a file": return "файл видео аудио расшифровать транскрипция"
        case "Screenshot — copy", "Screenshot — copy and close": return "скопировать копировать"
        case "Screenshot — download": return "сохранить скачать"
        case "Screenshot — undo": return "отменить"
        case "Screenshot — Redact", "Screenshot — Blur text and numbers": return "скрыть замазать размытие"
        case "Help": return "хелп справка помощь"
        case "Search Help": return "найти поиск помощь справка"
        case "Close Help": return "закрыть помощь справка"
        default: return ""
        }
    }

    private static func keys(_ key: KeycapContent) -> [String] {
        switch key {
        case .text(let text): return tokens(text)
        case .prefixedGlyph(let prefix, let glyph, _): return tokens(prefix + " " + glyph)
        case .symbol(let name, _):
            switch name {
            case "return": return ["return"]
            case HotkeyGlyph.chevronLeftSymbol: return ["←"]
            case HotkeyGlyph.chevronRightSymbol: return ["→"]
            case HotkeyGlyph.chevronUpSymbol: return ["↑"]
            case HotkeyGlyph.chevronDownSymbol: return ["↓"]
            default: return []
            }
        }
    }

    private static func tokens(_ text: String) -> [String] {
        let expanded = text.lowercased().reduce(into: "") { result, character in
            if let key = symbols[character] {
                result += " " + key + " "
            } else {
                result.append(character)
            }
        }
        return expanded.split { $0.isWhitespace || $0 == "+" }.map { word in
            switch word {
            case "cmd", "команда": return "command"
            case "opt", "alt", "альт": return "option"
            case "ctrl": return "control"
            case "enter", "ввод": return "return"
            case "escape": return "esc"
            case "пробел": return "space"
            case "вверх": return "↑"
            case "вниз": return "↓"
            case "влево": return "←"
            case "вправо": return "→"
            case "slash": return "/"
            case "period": return "."
            default: return String(word).trimmingCharacters(in: CharacterSet(charactersIn: "?？!"))
            }
        }.filter { !$0.isEmpty }
    }

    private static let filler: Set<String> = [
        "how", "why", "do", "does", "i", "a", "my", "the", "can", "to",
        "как", "где", "почему", "мне", "я", "с", "на", "в", "для"
    ]
    private static let modifiers: Set<String> = ["control", "option", "command", "shift"]

    private static let keyNames: Set<String> = [
        "left", "right", "space", "return", "esc", "tab", "delete", "backspace"
    ]
    private static let arrows: Set<String> = ["←", "→", "↑", "↓"]
    private static let directions = ["left": "←", "right": "→", "up": "↑", "down": "↓",
                                     "←": "←", "→": "→", "↑": "↑", "↓": "↓"]

    private static let symbols: [Character: String] = [
        Character(HotkeyGlyph.option): "option", Character(HotkeyGlyph.shift): "shift",
        Character(HotkeyGlyph.command): "command", Character(HotkeyGlyph.control): "control",
        "↩": "return", "⏎": "return", "⌫": "backspace", "⎋": "esc",
        "↑": "↑", "↓": "↓", "←": "←", "→": "→"
    ]
}
