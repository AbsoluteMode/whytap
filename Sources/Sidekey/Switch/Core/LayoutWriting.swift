import Foundation

/// Optional writing corrections share Switch's physical-key boundary and
/// undo. Only the preceding word, in the same uninterrupted field, can
/// supply context.
// WHY: docs/decisions/2026-12-26-switch-writing.md
public struct LayoutWriting: Equatable, Sendable {
    public var typos: Bool
    public var punctuation: Bool

    public init(typos: Bool, punctuation: Bool) {
        self.typos = typos
        self.punctuation = punctuation
    }

    struct Edit {
        enum Rule: String {
            case spelling, spacing, comma, mark
        }

        let original: String
        let insert: String
        let rule: Rule
    }

    static let marks: Set<Character> = [",", ".", "!", "?", ":", ";", "…"]
    private static let separated: Set<String> = [",", ".", "!", "?", ":", ";", "...", "?!", "!?", "!!", "!!!", "??", "???"]

    func correction(of typed: String, mirror: String, after previous: String?, model: LayoutLanguageModel) -> Edit? {
        guard typos || punctuation, !typed.isEmpty, typed.utf8.count <= 64 else { return nil }
        if punctuation {
            if let previous, Self.separated.contains(typed), model.knows(previous.lowercased()) {
                return Edit(original: previous + " " + typed, insert: previous + typed, rule: .spacing)
            }
            if let edit = spacing(typed, after: previous, model: model) { return edit }
        }

        let letters = String(typed.prefix(while: \.isLetter))
        var marks = String(typed.dropFirst(letters.count))
        guard !letters.isEmpty, marks.allSatisfy(Self.marks.contains),
              letters.unicodeScalars.allSatisfy({ scalar in
                  model.script == .latin ? LayoutScript.latin.isLetter(scalar)
                    : (0x410...0x44F).contains(scalar.value) || scalar == "ё" || scalar == "Ё"
              }) else { return nil }

        var word = letters
        var rule: Edit.Rule?
        // A doubled vowel in "историию" is much better explained by
        // "историю" than by interpreting the final Ю as a period.
        if typos, word == "чт", let previous, Self.greetings.contains(previous.lowercased()) {
            // "чт" is a valid abbreviation for Thursday. Only expand it
            // with good evidence of a question.
            word = "что"
            rule = .spelling
        } else if typos, let corrected = LayoutSpelling.corrected(word, model: model) {
            word = corrected
            rule = .spelling
        } else if typos, let (first, second) = LayoutSpelling.missingSpace(word, model: model) {
            let separator = punctuation && Self.comma(after: first.lowercased(), before: second) ? ", " : " "
            word = first + separator + second
            rule = .spelling
        } else if punctuation, model.script == .native {
            if marks.isEmpty, let mark = wrongLayoutMark(letters, mirror: mirror, model: model) {
                word.removeLast(mark.count)
                marks = mark
                rule = .mark
            } else if let split = missingComma(letters, mirror: mirror, model: model) {
                return Edit(original: typed, insert: split + marks, rule: .mark)
            }
        }
        let result = word + marks
        if let previous {
            let left = previous.lowercased(), right = word.prefix(while: \.isLetter).lowercased()
            if typos, previous == "чт" || previous == "Чт",
               ["делаешь", "делаете", "думаешь", "думаете", "скажешь", "случилось", "происходит", "значит"].contains(right) {
                let fixed = previous == "Чт" ? "Что" : "что"
                return Edit(original: previous + " " + typed, insert: fixed + " " + result, rule: .spelling)
            }
            if typos, left == "evry", previous == "evry" || previous == "Evry",
               let reading = Self.everyOrVery(before: right) {
                let fixed = previous == "Evry" ? reading.capitalized : reading
                return Edit(original: previous + " " + typed, insert: fixed + " " + result, rule: .spelling)
            }
            if punctuation, Self.comma(after: left, before: right) {
                return Edit(original: previous + " " + typed, insert: previous + ", " + result, rule: .comma)
            }
        }
        guard let rule else { return nil }
        return Edit(original: typed, insert: result, rule: rule)
    }

    /// A literal mark between two known words. A dot could be part of a
    /// hostname or filename. Only a new Cyrillic sentence qualifies there.
    private func spacing(_ typed: String, after previous: String?, model: LayoutLanguageModel) -> Edit? {
        guard let index = typed.firstIndex(where: Self.marks.contains) else { return nil }
        let end = typed[index...].firstIndex(where: { !Self.marks.contains($0) }) ?? typed.endIndex
        guard end < typed.endIndex else { return nil }
        let last = typed[end...].prefix(while: \.isLetter)
        let marks = String(typed[index..<end])
        guard Self.separated.contains(marks), typed[last.endIndex...].allSatisfy(Self.marks.contains),
              !marks.contains(".") || (model.script == .native && last.first?.isUppercase == true),
              model.script == .native || (marks != ":" && marks != ";") else { return nil }
        let detached = typed.startIndex == index
        let first = detached ? previous ?? "" : String(typed[..<index])
        guard first.count >= 2, last.count >= 2, max(first.count, last.count) >= 3,
              first.allSatisfy(\.isLetter) else { return nil }
        let left = typos && !detached ? LayoutSpelling.corrected(first, model: model) ?? first : first
        let right = typos ? LayoutSpelling.corrected(String(last), model: model) ?? String(last) : String(last)
        guard let a = model.words[left.lowercased()], let b = model.words[right.lowercased()],
              min(a, b) >= -5.0 else { return nil }
        return Edit(original: detached ? first + " " + typed : typed,
                    insert: left + marks + " " + right + typed[last.endIndex...], rule: .spacing)
    }

    /// A comma pressed on the Б key with both words run together. Only
    /// split an unknown token where the words themselves call for a comma.
    private func missingComma(_ word: String, mirror: String, model: LayoutLanguageModel) -> String? {
        guard word.count >= 5, word.contains("б"), mirror.contains(","),
              !model.knows(word.lowercased()) else { return nil }
        for (offset, pair) in zip(word, mirror).enumerated() where pair == ("б", ",") {
            let left = String(word.prefix(offset)), right = String(word.dropFirst(offset + 1))
            if Self.comma(after: left.lowercased(), before: right.lowercased()) {
                return left + ", " + right
            }
        }
        return nil
    }

    /// Check what the physical key prints in the other layout. Never
    /// strip the end of an actual word such as "люблю".
    private func wrongLayoutMark(_ word: String, mirror: String, model: LayoutLanguageModel) -> String? {
        guard word.count >= 5, !model.knows(word.lowercased()),
              (word.last == "б" && mirror.last == ",") || (word.last == "ю" && mirror.last == "."),
              word.dropFirst().allSatisfy(\.isLowercase),
              model.hasUnseenSequence(in: word.lowercased()) else { return nil }
        let count = word.hasSuffix("ююю") && mirror.hasSuffix("...") ? 3 : 1
        let stem = word.dropLast(count).lowercased()
        guard let score = model.words[stem], score >= -4.5 else { return nil }
        return String(mirror.suffix(count))
    }

    private static func everyOrVery(before word: String) -> String? {
        switch word {
        case "day", "week", "month", "year", "hour", "minute", "time", "night", "morning", "evening", "single": return "every"
        case "good", "bad", "well", "much", "nice", "happy", "sorry", "important", "interesting",
             "soon", "hard", "easy", "fast", "slow", "long": return "very"
        default: return nil
        }
    }

    /// Short, specific constructions only. Do not invent sentence endings
    /// while the user could still be typing the next part of the sentence.
    private static let greetings: Set<String> = ["привет", "здравствуй", "здравствуйте"]

    private static func comma(after left: String, before right: String) -> Bool {
        if greetings.contains(left) {
            return ["как", "что", "ты", "вы", "я", "давай", "можешь", "можете", "подскажи", "скажи",
                    "брат", "друг", "ребята", "коллеги", "мир"].contains(right)
        }
        switch left {
        case "думаю", "знаю", "понимаю", "вижу", "помню", "считаю", "слышал", "понял", "похоже", "кажется",
             "уверен", "уверена", "надеюсь", "спасибо", "жаль", "рад", "рада", "получилось", "получается",
             "оказалось", "выяснилось", "понятно", "хорошо", "здорово", "сказать", "сказал", "сказала", "написал":
            return right == "что"
        case "хочу", "хотел", "хотела", "хотелось", "бы", "нужно", "важно", "главное", "надо", "прошу":
            return right == "чтобы"
        case "скажи", "скажите", "подскажи", "подскажите", "покажи", "объясни", "расскажи", "посмотри", "проверь":
            return ["как", "где", "когда", "почему", "зачем", "пожалуйста"].contains(right)
        case "сделай", "напиши", "отправь", "пришли", "дай", "помоги", "исправь", "добавь", "давай":
            return right == "пожалуйста"
        case "пожалуйста":
            return ["проверь", "покажи", "сделай", "посмотри", "скажи", "напиши", "объясни", "исправь", "добавь",
                    "как", "где", "когда", "почему", "зачем"].contains(right)
        case "кстати":
            return ["я", "мы", "ты", "вы", "он", "она", "они", "это", "как", "почему"].contains(right)
        case "hi", "hello", "hey":
            return ["how", "can", "could", "are", "i", "we", "world"].contains(right)
        default: return false
        }
    }
}
