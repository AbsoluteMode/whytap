import Foundation

/// The same three categories describe what is enabled and what a particular
/// replacement actually did. A replacement can combine several of them.
public struct TypeHelperOptions: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let layout = Self(rawValue: 1)
    public static let typos = Self(rawValue: 2)
    public static let punctuation = Self(rawValue: 4)
    public static let all: Self = [.layout, .typos, .punctuation]

    var writing: LayoutWriting? {
        guard !isDisjoint(with: [.typos, .punctuation]) else { return nil }
        return LayoutWriting(typos: contains(.typos), punctuation: contains(.punctuation))
    }
}

/// Optional writing corrections share Switch's physical-key boundary and
/// undo. Spelling may use two preceding words in the same uninterrupted field.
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

            var correction: TypeHelperOptions { self == .spelling ? .typos : .punctuation }
        }

        let original: String
        let insert: String
        let rule: Rule
        let corrections: TypeHelperOptions
        let confirmedByPhrase: Bool

        init(original: String, insert: String, rule: Rule, including other: TypeHelperOptions = [],
             confirmedByPhrase: Bool = false) {
            self.original = original
            self.insert = insert
            self.rule = rule
            self.corrections = other.union(rule.correction)
            self.confirmedByPhrase = confirmedByPhrase
        }
    }

    static let marks: Set<Character> = [",", ".", "!", "?", ":", ";", "…"]
    static let deferredMarks: Set<String> = [",", ".", ":", ";", "..."]
    private static let separated: Set<String> = [",", ".", "!", "?", ":", ";", "...", "?!", "!?", "!!", "!!!", "??", "???"]

    /// "что то" may be the beginning of "что то, что ...". Wait for
    /// another word before deciding whether the particle needs a hyphen.
    private static let objectVerbs: Set<String> = [
        "знаю", "понимаю", "вижу", "помню", "слышал", "понял", "сказать", "сказал", "сказала", "написал"
    ]

    func context(_ word: String, after previous: String?, replacement: LayoutReplacement?,
                 model: LayoutLanguageModel) -> String {
        guard typos, let previous else { return word }
        // Carry the verb only for a comma we inserted ourselves. A comma
        // typed by the user or following a greeting must survive «что-то».
        if let replacement {
            if word == "что", replacement.corrections.contains(.punctuation),
               replacement.insert == previous + ", что", !replacement.original.contains(","),
               Self.objectVerbs.contains(previous.lowercased()) { return replacement.insert }
            return word
        }
        if word == "то", previous == "что" || previous == "Что" || previous.hasSuffix(", что") {
            return previous + " то"
        }
        if word == "нудно", ContextualSpelling.infinitive(previous, model: model) != nil {
            return previous + " нудно"
        }
        return word
    }

    func correction(of typed: String, mirror: String, after last: String?, model: LayoutLanguageModel,
                    earlier: String? = nil, submitting: Bool = false, rankSpelling: Bool = false) -> Edit? {
        guard typos || punctuation, !typed.isEmpty, typed.utf8.count <= 64 else { return nil }
        // Only the stricter phrase pass can revisit plain words on Return.
        let allowPrevious = !submitting || Self.deferredMarks.contains(typed) || typed.first == ","
            || typed.last == "?" || typed.last == "!" || last?.lowercased().hasSuffix("что то") == true
        let previous = allowPrevious ? last : nil
        if punctuation, let previous, Self.separated.contains(typed),
           model.acceptsSpelling(previous.lowercased())
            || (Self.deferredMarks.contains(typed) && previous.allSatisfy({ $0.isLetter || $0.isNumber })) {
            return Edit(original: previous + " " + typed, insert: previous + typed, rule: .spacing)
        }
        if let edit = spacing(typed, after: previous, model: model) { return edit }

        let apostrophe = model.script == .latin && typed.contains("'")
        let letters = String(typed.prefix { $0.isLetter || (apostrophe && $0 == "'") })
        var marks = String(typed.dropFirst(letters.count))
        guard !letters.isEmpty, marks.allSatisfy(Self.marks.contains),
              letters.unicodeScalars.allSatisfy({ scalar in
                  model.script == .latin ? LayoutScript.latin.isLetter(scalar) || scalar == "'"
                    : (0x410...0x44F).contains(scalar.value) || scalar == "ё" || scalar == "Ё"
              }) else { return nil }
        if apostrophe {
            guard letters.first != "'", letters.last != "'", letters.filter({ $0 == "'" }).count == 1 else { return nil }
        }

        var word = letters
        var rule: Edit.Rule?
        var extra: TypeHelperOptions = []
        var confirmed = false
        let ending = submitting || marks.contains { ".?!…".contains($0) }
        // A tie with context must not be broken by a less informed pass.
        let ranker = typos && rankSpelling ? model.spellingRanker : nil
        func assess(_ input: String, earlier: String?, left: String?, right: String? = nil) -> PhraseSpelling.Decision {
            let decision = PhraseSpelling.assess(input, model: model, earlier: earlier, after: left, before: right,
                                                 ending: ending, submitting: submitting)
            return ranker?.article(input, model: model, left: left, right: right,
                                   ending: ending, submitting: submitting, proposed: decision) ?? decision
        }
        lazy var phrase = assess(letters, earlier: earlier, left: last)
        lazy var ranked = ranker?.correction(letters, model: model, earlier: earlier, left: last,
                                              ending: ending, submitting: submitting)
        // A doubled vowel in "историию" is much better explained by
        // "историю" than by interpreting the final Ю as a period.
        if typos, let previous, Self.greetings.contains(previous.lowercased()), word == "чт" || word == "кк" {
            word = word == "чт" ? "что" : "как"
            rule = .spelling
        } else if typos, !apostrophe, let (first, second) = LayoutSpelling.missingSpace(word, model: model) {
            // Two confidently recognized words preserve every letter.
            // Don't turn a greeting like "какдела" into a rare noun.
            // After a modal a one-key infinitive can be a better reading
            // than a new discourse particle («нужно нуписать»).
            if first == "ну", let last, ["можно", "нужно", "надо"].contains(last.lowercased()),
               let ranked, ranked.hasSuffix("ть") {
                word = ranked
            } else {
                let separator = punctuation && Self.comma(after: first.lowercased(), before: second) ? ", " : " "
                if separator == ", " { extra.insert(.punctuation) }
                word = first + separator + second
            }
            rule = .spelling
        } else if typos, case let .replace(fixed) = phrase {
            word = fixed
            rule = .spelling
            confirmed = true
        } else if typos, !apostrophe, phrase != .ambiguous,
                  let corrected = LayoutSpelling.corrected(word, model: model, after: previous) {
            word = corrected
            rule = .spelling
        } else if punctuation, model.script == .native {
            if marks.isEmpty, let split = wrongLayoutMark(letters, mirror: mirror, model: model) {
                word = split.stem
                marks = split.mark
                if split.corrected { extra.insert(.typos) }
                rule = .mark
            } else if let split = missingComma(letters, mirror: mirror, model: model) {
                return Edit(original: typed, insert: split.text + marks, rule: .mark,
                            including: split.corrected ? .typos : [])
            }
        }
        if rule == nil, ranker != nil, !apostrophe, phrase == .noEvidence, let ranked {
            word = ranked
            rule = .spelling
            confirmed = submitting && last.map { model.spellingContext?.pair($0.lowercased(), ranked).observed == true } == true
        }
        let result = word + marks
        let edit = rule.map { Edit(original: typed, insert: result, rule: $0, including: extra,
                                   confirmedByPhrase: confirmed) }
        var priorDecision = PhraseSpelling.Decision.noEvidence
        if typos, let last, last.allSatisfy({ $0.isLetter || $0 == "'" }),
           !submitting || edit == nil || confirmed || LayoutSpelling.isCommonSlip(letters) {
            let right = word.lowercased()
            if model.knows(right) {
                priorDecision = assess(last, earlier: nil, left: earlier, right: right)
                if priorDecision == .noEvidence, let ranker,
                   let fixed = ranker.correction(last, model: model, left: earlier, right: right,
                                                 ending: ending, submitting: submitting) {
                    priorDecision = .replace(fixed)
                }
            }
            if case let .replace(fixed) = priorDecision {
                let comma = punctuation && Self.comma(after: fixed.lowercased(), before: right)
                let insert = fixed + (comma ? ", " : " ") + result
                var corrections = edit?.corrections ?? []
                if comma { corrections.insert(.punctuation) }
                return Edit(original: last + " " + typed, insert: insert, rule: .spelling,
                            including: corrections, confirmedByPhrase: true)
            }
        }
        if let previous {
            let corrections = edit?.corrections ?? []
            let left = previous.lowercased(), right = word.prefix(while: \.isLetter).lowercased()
            if typos, punctuation, previous.hasSuffix(", что то"), let comma = previous.lastIndex(of: ","),
               let fixed = Self.expanded("что то", before: right) {
                return Edit(original: previous + " " + typed, insert: previous[..<comma] + " " + fixed + " " + result,
                            rule: .spelling, including: corrections.union(.punctuation))
            }
            if typos, let fixed = Self.expanded(previous, before: right) {
                return Edit(original: previous + " " + typed, insert: fixed + " " + result,
                            rule: .spelling, including: corrections)
            }
            // «Нудно» is itself a valid word. Require both an unfinished
            // verb and a following preposition that supports «нужно».
            if typos, previous.hasSuffix(" нудно"), ["в", "на", "для", "к", "с"].contains(right),
               model.pairCount("нужно", right) >= 4, model.pairCount("нудно", right) == 0,
               let verb = ContextualSpelling.infinitive(String(previous.dropLast(" нудно".count)), model: model) {
                return Edit(original: previous + " " + typed, insert: verb + " нужно " + result,
                            rule: .spelling, including: corrections)
            }
            if typos, ["нужно", "можно", "надо"].contains(right),
               let verb = ContextualSpelling.infinitive(previous, model: model) {
                return Edit(original: previous + " " + typed, insert: verb + " " + result,
                            rule: .spelling, including: corrections)
            }
            if typos, priorDecision != .ambiguous, !apostrophe, model.knows(right), previous.allSatisfy(\.isLetter),
               let fixed = ContextualSpelling.correction(previous, model: model, before: right) {
                return Edit(original: previous + " " + typed, insert: fixed + " " + result,
                            rule: .spelling, including: corrections)
            }
            // A single broken-off Э can form a demonstrative. Preserve
            // genuine pairs of words ("по тому", "а том") and initials.
            if typos, previous == "э" || previous == "Э", word == right,
               ["то", "тот", "та", "ти", "ту", "того", "тому", "том", "той", "тим", "тих", "тими"].contains(right),
               model.knows(left + right) {
                return Edit(original: previous + " " + typed, insert: previous + result,
                            rule: .spelling, including: corrections)
            }
            // Preserve the conventional title of a first programming example.
            let title = previous == "Hello" && word == "World"
            if punctuation, !title, !(word.lowercased().hasPrefix("что-") && Self.objectVerbs.contains(left)),
               Self.comma(after: left, before: right)
                || (result == "а?" && ["дела", "думаешь", "скажешь", "согласен", "согласна", "правда"].contains(left)) {
                return Edit(original: previous + " " + typed, insert: previous + ", " + result,
                            rule: .comma, including: corrections, confirmedByPhrase: confirmed)
            }
        }
        return edit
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
        guard punctuation || (marks == "," && !detached && model.russianForms != nil) else { return nil }
        let first = detached ? previous ?? "" : String(typed[..<index])
        func eligible(_ word: String) -> Bool {
            if word.count >= 2 { return true }
            guard marks == "," else { return false }
            return model.script == .latin ? word == "I" : ["я", "а", "и", "в", "с", "к", "о", "у"].contains(word.lowercased())
        }
        guard eligible(first), eligible(String(last)), max(first.count, last.count) >= 3,
              first.allSatisfy(\.isLetter) else { return nil }
        let left = typos && !detached ? LayoutSpelling.corrected(first, model: model) ?? first : first
        let right = typos ? LayoutSpelling.corrected(String(last), model: model) ?? String(last) : String(last)
        let a = left.lowercased(), b = right.lowercased()
        // A rare inflection beside a familiar word can still be prose.
        // Keep the existing frequency check on both sides of technical separators.
        let commonLeft = (model.words[a] ?? -.infinity) >= -5
        let commonRight = (model.words[b] ?? -.infinity) >= -5
        let salutation = Self.greetings.contains(a) || ["hello", "hi", "hey"].contains(a)
        let name = marks == "," && (detached || salutation) && commonLeft
            && right.count >= 2 && right.first?.isUppercase == true && right.dropFirst().allSatisfy(\.isLowercase)
        if !name && (!commonLeft || !commonRight) {
            guard marks == ",", commonLeft || commonRight, let forms = model.russianForms,
                  forms.contains(commonLeft ? b : a) else { return nil }
        }
        if !punctuation {
            guard left != first || right != last else { return nil }
            return Edit(original: typed, insert: left + marks + right + typed[last.endIndex...], rule: .spelling)
        }
        return Edit(original: detached ? first + " " + typed : typed,
                    insert: left + marks + " " + right + typed[last.endIndex...], rule: .spacing,
                    including: left != first || right != last ? .typos : [])
    }

    /// A comma pressed on the Б key with both words run together. Only
    /// split an unknown token where the words themselves call for a comma.
    private func missingComma(_ word: String, mirror: String, model: LayoutLanguageModel) -> (text: String, corrected: Bool)? {
        guard word.count >= 5, word.contains("б"), mirror.contains(","),
              !model.acceptsSpelling(word.lowercased()) else { return nil }
        for (offset, pair) in zip(word, mirror).enumerated() where pair == ("б", ",") {
            let left = String(word.prefix(offset)), right = String(word.dropFirst(offset + 1))
            let a = typos ? LayoutSpelling.corrected(left, model: model) ?? left : left
            let b = typos ? LayoutSpelling.corrected(right, model: model) ?? right : right
            if Self.comma(after: a.lowercased(), before: b.lowercased()) {
                return (a + ", " + b, a != left || b != right)
            }
        }
        return nil
    }

    /// Check what the physical key prints in the other layout. Never
    /// strip the end of an actual word such as "люблю".
    private func wrongLayoutMark(_ word: String, mirror: String,
                                 model: LayoutLanguageModel) -> (stem: String, mark: String, corrected: Bool)? {
        guard word.count >= 5, !model.acceptsSpelling(word.lowercased()),
              (word.last == "б" && mirror.last == ",") || (word.last == "ю" && mirror.last == "."),
              word.dropFirst().allSatisfy(\.isLowercase) else { return nil }
        let count = word.hasSuffix("ююю") && mirror.hasSuffix("...") ? 3 : 1
        let stem = String(word.dropLast(count))
        guard model.rarestSequenceCount(in: word.lowercased()) == 0
            || (typos && LayoutSpelling.isCommonSlip(stem)) else { return nil }
        let fixed = typos ? LayoutSpelling.corrected(stem, model: model) ?? stem : stem
        guard let score = model.words[fixed.lowercased()], score >= -4.5 else { return nil }
        // «скмью» could mean «семью» or «скамью». A repair that still
        // forms a word with the final letter cannot justify deleting it.
        if fixed != stem, model.acceptsSpelling(fixed.lowercased() + word.suffix(count)) { return nil }
        return (fixed, String(mirror.suffix(count)), fixed != stem)
    }

    /// Short words can be abbreviations. Wait for an actual question
    /// or a word which disambiguates the two English readings.
    private static func expanded(_ previous: String, before word: String) -> String? {
        let reading: String
        switch previous {
        case "чт", "Чт":
            guard ["делаешь", "делаете", "думаешь", "думаете", "скажешь", "случилось", "происходит", "значит"]
                .contains(word) else { return nil }
            reading = "что"
        case "кк", "Кк":
            guard ["дела", "жизнь", "ты", "вы", "сам", "сама", "быть", "сделать", "работает", "думаешь", "думаете"]
                .contains(word) else { return nil }
            reading = "как"
        case "что то", "Что то":
            guard ["вообще", "опять", "вдруг", "случилось", "пошло", "происходит", "странное", "интересное",
                   "новое", "сделать", "сказать", "ещё", "еще", "подобное", "похожее"].contains(word) else { return nil }
            reading = "что-то"
        case "evry", "Evry":
            guard let expansion = everyOrVery(before: word) else { return nil }
            reading = expansion
        default: return nil
        }
        return previous.first?.isUppercase == true ? reading.prefix(1).uppercased() + reading.dropFirst() : reading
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
