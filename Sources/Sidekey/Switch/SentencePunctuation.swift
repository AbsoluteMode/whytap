import Foundation
import NaturalLanguage

/// Looks only at the completed words supplied by WritingWindow. A decision is
/// either a high-confidence comma, a veto on a speculative new one, or deferral
/// to the existing scorer. Nothing here can move the cursor or submit text.
final class SentencePunctuation {
    // WHY: docs/decisions/2026-12-29-type-helper-comma-window.md
    // Access is confined to LocalWritingPredictor’s serial worker. No assets
    // are requested. Unsupported tags only disable the rules requiring them.
    private let tagger: NLTagger?

    init(useEnglishTags: Bool = true) {
        if useEnglishTags
            && NLTagger.availableTagSchemes(for: .word, language: .english).contains(.nameTypeOrLexicalClass)
        {
            tagger = NLTagger(tagSchemes: [.nameTypeOrLexicalClass])
            _ = tags("Hello everyone")
        } else {
            tagger = nil
        }
    }

    private func tags(_ text: String) -> [NLTag?] {
        guard let tagger else { return [] }
        tagger.string = text
        defer { tagger.string = nil }
        let range = text.startIndex..<text.endIndex
        tagger.setLanguage(.english, range: range)
        return tagger.tags(
            in: range, unit: .word, scheme: .nameTypeOrLexicalClass,
            options: [.omitPunctuation, .omitWhitespace]
        ).map { $0.0 }
    }

    private struct Word {
        let stem: String
        let low: String
        let end: Bool
        let plain: Bool
        let lexical: Bool
        let title: Bool
        let comma: Bool

        init(_ raw: String) {
            let token = raw.prefix { $0.isLetter || $0 == "-" || $0 == "'" }
            stem = String(token)
            low = stem.lowercased()
            plain = token.count == raw.count
            lexical =
                token.first?.isLetter == true && raw.dropFirst(token.count).allSatisfy(LayoutWriting.marks.contains)
            comma = raw.last == ","
            end = raw.last.map { ".!?…".contains($0) } == true
            title =
                token.first?.isUppercase == true && token.count > 1 && token.dropFirst().allSatisfy(\.isLowercase)
        }
    }

    // The spelling pass owns every letter, number and punctuation mark already
    // present. Only consider the two spaces immediately before the caret.
    func evaluate(_ words: [String], proposed: [String]?, lead: SentenceLead) -> WritingPrediction {
        var prediction = WritingPrediction(words: proposed)
        guard (2...4).contains(words.count), proposed == nil || proposed?.count == words.count else {
            return prediction
        }
        // Keep mixed alphanumeric identifiers opaque. The original classifier
        // retains sole ownership of any change to a spelling or abbreviation.
        let tokens = words.map(Word.init)
        var out = proposed ?? words
        let last = words.count - 1
        let from = (tokens.dropLast().lastIndex { $0.end }.map { $0 + 1 }) ?? 0
        let prefix: SentenceLead = from > 0 ? .start : lead
        guard from < last else { return prediction }
        let sentence = Array(tokens[from...])
        for i in max(from, last - 2)..<last {
            guard tokens[i].plain, tokens[i].lexical, tokens[i + 1].lexical,
                out[i] == words[i] || out[i] == words[i] + ","
            else { continue }
            let decision = decide(sentence, at: i - from, prefix: prefix)
            if let decision {
                out[i] = words[i] + (decision ? "," : "")
                if decision { prediction.required.insert(i) } else { prediction.vetoed.insert(i) }
            }
        }
        prediction.words = out == words ? nil : out
        return prediction
    }

    private static let hellos: Set<String> = [
        "hi", "hello", "hey", "thanks", "thank you", "good morning", "good afternoon", "good evening", "goodbye",
        "привет", "спасибо", "здравствуйте", "здравствуй", "доброе утро", "добрый день", "добрый вечер",
        "спокойной ночи", "до свидания", "большое спасибо", "огромное спасибо", "спасибо большое",
    ]
    private static let audience: Set<String> = [
        "everyone", "everybody", "team", "friends", "folks", "guys", "all",
        "коллеги", "ребята", "друзья", "мама", "папа", "друг", "брат", "девочки", "парни", "народ",
    ]
    private static let enSubjects: Set<String> = ["i", "you", "we", "they", "he", "she", "it"]
    private static let ruSubjects: Set<String> = ["я", "ты", "вы", "мы", "они", "он", "она", "это", "то"]
    private static let englishIntros: Set<String> = [
        "however", "unfortunately", "fortunately", "nevertheless", "nonetheless", "moreover", "furthermore",
        "therefore", "meanwhile", "consequently", "otherwise", "instead", "firstly", "secondly",
        "in fact", "for instance", "for example", "of course", "by the way", "in addition", "as a result",
    ]
    private static let russianIntros: Set<String> = [
        "во-первых", "во-вторых", "в-третьих", "по-моему", "по-твоему", "по-вашему", "по-видимому",
        "например", "конечно", "пожалуй", "кстати", "безусловно", "вероятно",
        "к сожалению", "к счастью", "впрочем", "на мой взгляд", "на наш взгляд", "как правило", "скорее всего",
    ]
    private static let commands: Set<String> = [
        "спроси", "ответь", "проверь", "позвони", "напиши", "отправь", "пришли", "открой", "закрой", "скажи",
        "посмотри", "покажи", "включи", "выключи", "удали", "оставь", "скинь", "принеси", "подожди", "убери",
        "проверьте", "напишите", "позвоните", "отправьте", "пришлите", "скажите", "посмотрите", "подскажите",
        "давай", "давайте", "сделай", "скрой", "нажми", "помоги", "передай", "сохрани", "добавь", "поменяй",
        "обнови", "запусти", "перезапусти", "попробуй", "расскажи", "поясни", "выбери", "объясни", "выведи",
    ]
    private static let noName: Set<String> = [
        "for", "to", "from", "again", "very", "so", "anyway", "there", "you", "kitty", "world", "and", "siri",
        "alexa",
        "за", "от", "из", "тебе", "вам", "ему", "ей", "им", "всем", "всеми", "всему", "мне", "тебя", "вас",
        "большое", "огромное", "ещё", "еще", "мой", "моя",
    ]
    private static let enCommands: Set<String> = [
        "send", "check", "tell", "call", "write", "let", "open", "close", "try", "ask", "save", "email", "keep",
        "take", "give", "make", "run", "read", "click", "use", "leave", "remember", "contact", "please", "bring",
    ]

    // The Russian system tagger often labels a first name as an adjective.
    // These nominative forms never match an indirect object like «Маше».
    // Keep the set deliberately narrow, excluding homographs like «Любовь».
    static let vocatives: Set<String> = Set(
        """
        александр александра саша саш вика виктор виктория владимир вова алексей лёша леша олег денис
        юля юлия андрей анна аня антон алёна алла артём артем борис вадим валера валерий ваня иван
        ирина ира даша дарья дима дмитрий егор евгений евгения женя екатерина катя кать костя константин
        лена елена лиза елизавета марина наталья наташа мария маша маш миша михаил максим макс пап мам
        николай коля ольга оля павел паша роман рома сергей серёжа сережа светлана света таня татьяна
        настя анастасия игорь кирилл ксения ксюша никита юра юрий степан гриша григорий глеб илья
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private func person(_ token: Word) -> Bool {
        guard token.title else { return false }
        if token.stem.first?.isASCII == false { return Self.vocatives.contains(token.low) }
        // Use a fixed neutral context. "Thanks Amy" can be tagged as a place.
        let tag = tags(token.stem + " please").first ?? nil
        return tag == .personalName
    }

    // Restrict salutations and introductory phrases to the actual start of
    // the sentence. A moving four-word window alone cannot establish it.
    private func opening(_ t: [Word], at i: Int) -> Bool? {
        let left = t[i]
        let right = t[i + 1]
        let a = left.low
        let b = right.low
        let c = i + 2 < t.count && t[i + 2].lexical ? t[i + 2].low : ""
        let phrase = t[...i].map(\.low).joined(separator: " ")
        if Self.hellos.contains(phrase) || phrase == "как дела" || phrase == "how are you" {
            if ["здравствуйте", "здравствуй", "добрый день", "добрый вечер", "доброе утро", "привет"].contains(
                phrase)
            {
                if [
                    "подскажите", "подскажи", "скажите", "помогите", "помоги", "посоветуйте", "объясните",
                    "уточните", "пожалуйста", "можете", "можешь", "хочу", "хотел", "хотела", "прошу",
                ].contains(b) {
                    return true
                }
                if b == "у" { return ["меня", "нас"].contains(c) }
                if ["здравствуйте", "здравствуй"].contains(phrase)
                    && ["я", "мы", "нужна", "нужен", "нужно"].contains(b)
                {
                    return true
                }
            }
            // "Спасибо мне" is an indirect object. A greeting can introduce
            // a new request ("Здравствуйте, мне нужна помощь").
            if !phrase.contains("спасибо") && ["мне", "нам", "вам"].contains(b) { return nil }
            if Self.noName.contains(b) { return false }
            if Self.audience.contains(b) { return true }
            if person(right) { return true }
            // A terminal mark disambiguates an unknown name from the start
            // of a title. Skip indirect objects after «спасибо».
            if ["mr", "mrs", "ms", "dr", "prof"].contains(b), right.title && right.end { return true }
            if right.end && right.title && !phrase.contains("спасибо") {
                if right.stem.first?.isASCII == false { return true }
                let tag = tags("Hello " + right.stem).last ?? nil
                if tag == .personalName || tag == .placeName { return true }
                return tags(right.stem + " please send").first == .personalName
            }
            if right.title { return false }
        }
        // "Пришли" can be a past-tense verb after a plural subject.
        if i == 0 && b == "пришли" && Self.audience.contains(a) { return false }
        if i == 0 && (b == "please" || Self.commands.contains(b)) && (Self.audience.contains(a) || person(left)) {
            return true
        }
        // "Taylor could help" has one subject. In "Taylor could you
        // help", the inverted pronoun supplies the subject of a question.
        if i == 0, ["can", "could", "would", "will", "do", "did", "are", "have"].contains(b),
           c == "you", person(left) || Self.audience.contains(a) {
            return true
        }
        // A bare English imperative after a name needs an object. Compare
        // “Emma open the window” with “Emma Open Golf Tournament”.
        if i == 0, left.title, right.plain, right.stem == b, Self.enCommands.contains(b),
           ["the", "a", "my", "your", "this", "that", "me", "us", "it", "them"].contains(c),
           tags(left.stem + " please " + b + " " + c).first == .personalName {
            return true
        }
        if i == 0 && left.title && b == "please" && !c.isEmpty && Self.enCommands.contains(c) {
            if tags(left.stem + " please " + c).first == .personalName { return true }
        }
        if Self.englishIntros.contains(phrase) {
            if phrase == "by the way" { return Self.enQuestions.contains(b) }
            if b == "of" && ["instead", "as a result"].contains(phrase) { return false }
            if phrase == "in addition" && b == "to" { return false }
            if phrase == "however" && ["much", "many", "hard", "long", "far", "often", "more", "less"].contains(b) {
                return false
            }
            if phrase == "however", ["you", "we", "they", "he", "she"].contains(b) {
                if c.isEmpty
                    || [
                        "like", "want", "look", "put", "do", "try", "feel", "get", "decide", "choose", "approach",
                        "see",
                    ].contains(c)
                {
                    return false
                }
            }
            let subject = b.split(separator: "'").first.map(String.init) ?? b
            if Self.enSubjects.contains(subject) || Self.enQuestions.contains(b)
                || ["the", "a", "an", "this", "that", "there", "these", "our", "my", "let's"].contains(b)
            {
                return true
            }
            // A leading modifier is not enough to decide ("However hard …").
            // Look for an actual subject followed by a predicate instead.
            if !c.isEmpty && phrase != "for example" && phrase != "as a result" {
                let ts = tags(right.stem + " " + c)
                if ts.count == 2 && ts[1] == .verb && (ts[0] == .personalName || ts[0] == .noun) { return true }
            }
            // A veto is narrower than a failed match. Leave an unrelated
            // construction to the model, including "However, having …".
            if phrase == "however", !["as", "when", "if", "after", "before"].contains(b),
                Self.enSubjects.contains(c) || ["that", "this", "these", "those", "the"].contains(c)
            {
                return false
            }
            if phrase == "for example", ["see", "read", "consult", "look", "check"].contains(c) {
                return false
            }
        }
        if phrase == "к слову" { return false }
        if phrase == "таким образом" { return false }
        if Self.russianIntros.contains(phrase) {
            if ["же", "ли", "бы", "и", "но", "а"].contains(b) { return false }
            // "К счастью" can be the object of the following verb.
            if phrase == "к счастью" {
                func takesObject(_ verb: String) -> Bool {
                    ["привык", "привыка", "стрем", "приближа"].contains(where: verb.hasPrefix)
                        || ["идти", "прийти", "идут", "пришли"].contains(verb)
                }
                if takesObject(b) { return false }
                if ["нужно", "надо", "следует", "стоит", "можно", "нельзя"].contains(b) {
                    return !c.isEmpty && !takesObject(c)
                }
            }
            if Self.ruSubjects.contains(b) || Self.commands.contains(b)
                || [
                    "можно", "надо", "нужно", "стоит", "сейчас", "уже", "так", "всё", "все", "лучше", "пока", "да",
                    "нет", "давай", "нам", "мне", "вам",
                ].contains(b)
            {
                return true
            }
            // A following possessive form can attach to "сожалению" itself.
            if phrase == "к сожалению", ["а", "я", "ей", "ого", "его", "ов"].contains(where: b.hasSuffix),
                !["сегодня", "завтра", "вчера"].contains(b)
            {
                return false
            }
            if [
                "во-первых", "во-вторых", "в-третьих", "к сожалению", "к счастью", "по-моему", "впрочем",
                "по-видимому",
            ].contains(phrase) {
                return right.end || !c.isEmpty
            }
        }
        return nil
    }

    private static let enQuestions: Set<String> = [
        "do", "did", "does", "are", "was", "were", "will", "can", "could", "would", "is", "have", "has", "how",
        "why", "when", "where", "what", "who", "should",
    ]
    /// True adds at a space, false vetoes only a fresh model proposal,
    /// and nil leaves the decision to the model. Never delete a typed mark.
    private func decide(_ t: [Word], at i: Int, prefix: SentenceLead) -> Bool? {
        let a = t[i].low
        let b = t[i + 1].low
        let c = i + 2 < t.count && t[i + 2].lexical ? t[i + 2].low : ""
        let prev = i > 0 ? t[i - 1].low : ""
        let initial = prefix == .start
        let lead: SentenceLead = initial ? .classify(t[0].stem) : prefix
        // The first comma can be either manual or automatic. The preceding
        // pronoun and a non-particle continuation are required to close it.
        if i > 0, t[i - 1].comma, Self.ruSubjects.contains(prev),
           ["конечно", "пожалуй", "наверное", "безусловно", "видимо"].contains(a),
           !["же", "ли", "ведь", "бы"].contains(b) { return true }
        if b == "of" && c == "course" && !Self.enSubjects.contains(a) { return false }
        if a == "course" && prev == "of" && (!initial || i > 1) { return false }
        if t[i + 1].end && ["а", "но"].contains(b)
            && ["произнеси", "произнести", "прочти", "прочитать", "повтори", "повторить"].contains(a)
        {
            return false
        }
        if (a == "слово" || a == "союз") && ["а", "но", "что", "как", "чтобы"].contains(b) { return false }
        if (a == "раз" || a == "раза") && ["а", "но"].contains(b) && ["два", "три", "один"].contains(prev) {
            return false
        }
        if initial, t[...i].allSatisfy({ $0.plain && !$0.low.isEmpty }),
            let result = opening(t, at: i)
        {
            return result
        }

        if i > 0, t[i - 1].comma,
            Self.hellos.contains(t[..<i].map(\.low).joined(separator: " ")) || Self.hellos.contains(prev),
            Self.audience.contains(a) || person(t[i]),
            Self.commands.contains(b) || Self.ruSubjects.contains(b)
                || ["как", "за", "please", "for", "can", "could"].contains(b)
        {
            return true
        }

        // A leading condition only suppresses early proposals. A short window
        // cannot safely distinguish a second subject from an embedded clause.
        if lead == .dependent && t[...i].allSatisfy(\.plain) {
            if b == "то" {
                // "Если это так, то …" is complete. Do not veto an existing
                // prediction just because the next word is not available.
                let expectsObject = ["нужно", "надо", "хочешь", "хотите", "сделать", "взять", "выбрать"].contains(a)
                if (expectsObject && c.isEmpty) || ["же", "самое", "что", "есть"].contains(c) { return false }
            }
            if a == "нет" && !Self.commands.contains(b) && !Self.ruSubjects.contains(b)
                && !["можно", "нужно", "надо"].contains(b)
            {
                return false
            }
        }
        return nil
    }
}
