import Foundation

/// RU morphology is local to the punctuation worker. Gaps are counted from the caret.
// WHY: docs/decisions/2026-12-29-type-helper-comma-window.md
struct RussianClauses {
    private struct Role: OptionSet {
        let rawValue: UInt16
        static let subject = Self(rawValue: 1)
        static let verb = Self(rawValue: 2)
        static let intransitive = Self(rawValue: 4)
        static let first = Self(rawValue: 8)
        static let second = Self(rawValue: 16)
        static let third = Self(rawValue: 32)
        static let plural = Self(rawValue: 64)
        static let masculine = Self(rawValue: 128)
        static let feminine = Self(rawValue: 256)
        static let neuter = Self(rawValue: 512)
        static let notObject = Self(rawValue: 1024)
        static let imperative = Self(rawValue: 2048)
        static let adverb = Self(rawValue: 4096)
        static let shortAdjective = Self(rawValue: 8192)
        static let genders: Self = [.masculine, .feminine, .neuter]
    }
    let roles: [String: UInt16]
    private static let pronouns = ["я", "ты", "он", "она", "оно", "мы", "вы", "они"]
    private static let openers = ["если", "когда", "пока", "хотя", "поскольку"]

    // «Надо узнать, он пришёл или она ушла». Both alternatives belong
    // to the same question, even if the comma has already split the input.
    static func sharedQuestion(_ words: [String], at link: Int) -> Bool {
        guard link >= 3, words[link].lowercased() == "или" else { return false }
        for i in 0..<(link - 2) where pronouns.contains(words[i + 1].lowercased()) {
            let word = words[i].lowercased()
            let verb = word.hasSuffix(",") ? String(word.dropLast()) : word
            guard ["узнать", "решить", "выяснить", "понять", "уточнить", "проверить", "спросить"].contains(verb)
            else { continue }
            return !words[(i + 1)..<link].contains {
                $0.lowercased() == "ли" || $0.last.map(LayoutWriting.marks.contains) == true
            }
        }
        return false
    }

    private func role(_ word: String) -> Role { Role(rawValue: roles[word] ?? 0) }

    private func agrees(_ subject: String, _ verb: String) -> Bool {
        let v = role(verb)
        guard v.contains(.verb) else { return false }
        if Self.pronouns.contains(subject) {
            guard v.contains(.plural) == ["мы", "вы", "они"].contains(subject) else { return false }
            if v.contains(.first) { return ["я", "мы"].contains(subject) }
            if v.contains(.second) { return ["ты", "вы"].contains(subject) }
            if v.contains(.third) { return ["он", "она", "оно", "они"].contains(subject) }
            return true
        }
        let n = role(subject)
        guard n.contains(.subject), v.isDisjoint(with: [.first, .second]) else { return false }
        if v.contains(.plural) { return n.contains(.plural) }
        return v.isDisjoint(with: .genders) || !v.intersection(.genders).isDisjoint(with: n)
    }

    // The role table omits forms with multiple readings (e.g. «мы
    // опоздаем»). Use endings only next to a first-person pronoun.
    private func firstPerson(_ subject: String, _ verb: String) -> Bool {
        // «Я ему» and «мы им» still lack a predicate.
        guard role(verb).isEmpty, !Self.objects.contains(verb), !Self.prepositions.contains(verb) else { return false }
        switch subject {
        case "мы": return ["ем", "ём", "им"].contains(where: verb.hasSuffix)
        case "я": return verb.hasSuffix("у") || verb.hasSuffix("ю")
        default: return false
        }
    }

    private func modifier(_ s: String) -> Bool {
        role(s).contains(.adverb) || ["не", "уже", "снова", "ещё", "еще", "тут", "же", "даже", "вдруг"].contains(s)
    }

    func confirmed(_ t: [String], title: Bool, shared: Bool, ending: Character?, scores: [Float]) -> Set<Int> {
        if (3...4).contains(t.count), title,
           SentencePunctuation.vocatives.contains(t[0]),
           role(t[t.count - 1]).contains(.imperative),
           t.dropFirst().dropLast().allSatisfy({ modifier($0) || ["сегодня", "завтра"].contains($0) }) {
            return [t.count - 1]
        }
        if t.count == 3, title,
           SentencePunctuation.vocatives.contains(t[0]), role(t[1]).contains(.imperative) { return [2] }
        let last = t.count - 1
        if ["конечно", "пожалуй", "наверное", "безусловно", "видимо"].contains(t[last - 1]),
           Self.pronouns.contains(t[last - 2]),
           agrees(t[last - 2], t[last]) || role(t[last]).contains(.shortAdjective) {
            return [2, 1]
        }
        if let j = t.lastIndex(of: "потому"), j >= 2, t.count - j >= 3, t.count - j <= 4,
           t[j + 1] == "что", t[..<j].contains(where: { role($0).contains(.verb) }),
           !["не", "только", "именно", "лишь", "ещё", "еще", "особенно", "и", "а"].contains(t[j - 1]) {
            return [t.count - j]
        }
        if Self.openers.contains(t[0]), t.count >= 4 {
            // Two predicates must be visible. Never split a compound predicate,
            // a list of actions or an embedded question merely at its subject.
            for i in max(2, last - 2)...last {
                let prefix = t[1..<i]
                guard prefix.filter({ role($0).contains(.verb) }).count == 1,
                      !prefix.contains(where: { ["и", "что", "как", "где", "чтобы", "или", "ли"].contains($0) }),
                      !["не", "и", "но", "в", "на", "к", "за", "у", "до", "с"].contains(t[i - 1])
                else { continue }
                let gap = t.count - i + (t[i - 1] == "то" && t[0] == "если" ? 1 : 0)
                if i == last, role(t[i]).contains(.imperative) { return [gap] }
                if i < last, Self.pronouns.contains(t[i]), agrees(t[i], t[last]),
                   t[(i + 1)..<last].allSatisfy(modifier) { return [gap] }
            }
        }
        return coordination(t, shared: shared, ending: ending, scores: scores)
    }

    private static let subordinate: Set<String> = [
        "что", "чтобы", "если", "когда", "как", "где", "куда", "откуда", "кто", "пока", "хотя", "поскольку",
        "почему", "зачем", "пусть", "какой", "который", "которая", "которое", "которые", "словно", "будто",
    ]
    private static let timeOrPlace: Set<String> = [
        "сегодня", "вчера", "завтра", "иногда", "утром", "вечером", "ночью", "днём", "днем", "вдруг", "скоро",
        "теперь", "сейчас", "там", "тут", "здесь", "тогда", "всегда", "однажды", "вместе", "раньше",
    ]
    private static let objects: Set<String> = [
        "его", "её", "ее", "меня", "тебя", "нас", "вас", "их", "ему", "ей", "мне", "тебе", "нам", "вам", "им",
    ]
    private static let prepositions: Set<String> = [
        "к", "в", "на", "за", "без", "о", "от", "до", "у", "со", "с", "по", "для", "про", "из", "под", "во",
        "после", "через", "при", "над", "перед", "из-за", "около", "среди", "об", "обо",
    ]

    /// «И хлеб принёс» can still share the previous actor. Look for an
    /// independent clause, a repeated conjunction or a command with a consequence.
    private func coordination(
        _ t: [String], shared: Bool, ending: Character?, scores: [Float]
    ) -> Set<Int> {
        guard let j = t.lastIndex(where: { $0 == "и" || $0 == "или" }), j > 0,
              (2...CommaReview.linkReach).contains(t.count - j) else { return [] }
        let gap = t.count - j
        let before = t[..<j], after = t[(j + 1)...]
        let signal = gap <= scores.count ? scores[gap - 1] : 0
        if let first = before.lastIndex(of: t[j]) {
            return parallel(t, first: first, second: j, signal: signal) ? [gap] : []
        }
        let alternative = t[j] == "или"
        let paired = alternative && before.contains("ли")
        // An initial «но» or «а» can precede the shared setting of both clauses.
        let opening = before.drop(while: { $0 == "но" || $0 == "а" })
        guard let first = opening.first, let start = after.first, let end = after.last,
              paired || (ending != "?" && !before.contains("ли")),
              !shared, !Self.timeOrPlace.contains(first), !Self.prepositions.contains(first),
              !["да", "потому"].contains(t[j - 1])
        else { return [] }
        if let k = before.firstIndex(where: Self.subordinate.contains) {
            // «Я только что открыл» is a time expression. Require independent
            // clause evidence on both sides, even when the score is high.
            guard !alternative, k >= 2, k + 1 < j, t[k] == "что", t[k - 1] == "только",
                  !before[(k + 1)...].contains(where: Self.subordinate.contains),
                  Self.pronouns.contains(t[k - 2]), agrees(t[k - 2], t[k + 1]) else { return [] }
            return rightClause(after, left: t[k - 2]) ? [gap] : []
        }
        let personal = Self.pronouns.contains(start)
        let event = role(end).contains(.verb)
        let command = opening.prefix(2).contains { role($0).contains(.imperative) }
        // «Пора выходить или я заеду вечером?» is still one question.
        let finalStatement = ending == "." || ending == "!"
        let warning = alternative && finalStatement && ["пора", "надо", "нужно"].contains(first)
            && opening.contains { $0.hasSuffix("ть") }
        if alternative, !paired, finalStatement,
           completedWarning(first, hasWarningLead: command || expressesNeed(opening), after: after) { return [gap] }
        // «Выберите вариант или я выберу сам?» remains a single
        // question until its final mark. Other commands keep their timing.
        if alternative, command, first.hasSuffix("те"), personal, !finalStatement { return [] }
        if command || warning {
            // Wait for a predicate even in «или мы …». Some first-person
            // forms are ambiguous and absent from the role dictionary.
            let simple = after.dropFirst().dropLast().allSatisfy(modifier)
            let inferred = simple && after.count >= 2 && firstPerson(start, end)
            if alternative, (event || inferred), !after.contains(where: Self.prepositions.contains) { return [gap] }
            if personal && agrees(start, end) && simple { return [gap] }
        }
        // Until a question has been ruled out, a second verb by itself is
        // not sufficient evidence after a single «или».
        if alternative && !paired && !finalStatement { return [] }
        guard after.count >= 2 else { return [] }
        if !alternative, signal >= 0.77 || (signal >= 0.56 && (personal || event)) { return [gap] }
        guard let verb = before.lastIndex(where: { role($0).contains(.verb) }) else { return [] }
        // «для брата и сестры будет…» can have one preposition for both nouns.
        if role(start).contains(.subject),
           before.suffix(3).contains(where: Self.prepositions.contains),
           !before.suffix(2).contains(where: { role($0).contains(.verb) }),
           !role(start).contains(.notObject) && !role(end).contains(.intransitive) { return [] }
        let actor = before[..<verb].indices.last { i in
            // A prepositional phrase or a duration may contain an
            // ambiguous noun, e.g. «на территории» or «долгие годы».
            guard agrees(t[i], t[verb]) else { return false }
            if i > 0 && Self.prepositions.contains(t[i - 1]) { return false }
            if i > 0, ["годы", "дни", "часы", "недели", "месяцы", "время"].contains(t[i]),
               ["долгие", "долгое", "целые", "многие", "последние", "всё", "все"].contains(t[i - 1]) {
                return false
            }
            return true
        }.map { t[$0] }
        let inverse = before[(verb + 1)...].first { agrees($0, t[verb]) && role($0).contains(.subject) }
        return rightClause(after, left: actor ?? inverse) ? [gap] : []
    }

    // «Мне нужно уйти, или я опоздаю». Wait for the sentence ending
    // and a second predicate. «Мне нужно уйти или остаться?» is a choice.
    private func expressesNeed(_ part: ArraySlice<String>) -> Bool {
        guard part.count >= 3 else { return false }
        let i = part.startIndex
        let who = part[i], modal = part[i + 1], action = part[i + 2]
        let dative = ["мне", "тебе", "нам", "вам", "ему", "ей", "им"].contains(who)
            && ["нужно", "надо", "пора"].contains(modal)
        let obligation = Self.pronouns.contains(who) && ["должен", "должна", "должны"].contains(modal)
        guard dative || obligation,
              ["ть", "ти", "чь", "ться", "тись", "чься"].contains(where: action.hasSuffix)
        else { return false }
        return !part.dropFirst(3).contains { Self.pronouns.contains($0) || role($0).contains(.verb) }
    }

    // «Поспешите» can be a request or a future-tense verb. Accept this
    // extra reading only after a full stop or exclamation mark and an
    // independent predicate. Do not split «оплатите счёт или подписку».
    private func completedWarning(_ first: String, hasWarningLead: Bool, after: ArraySlice<String>) -> Bool {
        guard after.count >= 2, let subject = after.first, let end = after.last else { return false }
        let polite = first.hasSuffix("те") && role(first).isEmpty
            && role(String(first.dropLast(2))).contains(.imperative)
        guard polite || hasWarningLead else { return false }
        if Self.pronouns.contains(subject) {
            // «мы его удалим» can have both an object and a verb omitted
            // from the role table. The object cannot itself be the verb.
            for word in after.dropFirst() {
                if modifier(word) || Self.objects.contains(word) { continue }
                return agrees(subject, word) || firstPerson(subject, word)
            }
            return false
        }
        return polite && after.count == 2 && role(subject).contains(.subject)
            && role(end).contains(.intransitive) && agrees(subject, end)
    }

    private func parallel(_ t: [String], first: Int, second: Int, signal: Float) -> Bool {
        guard first + 1 < second else { return false }
        let a = t[first + 1], b = t[second + 1]
        if a == b && Self.prepositions.contains(a) && t.count > second + 2 { return true }
        if t[second] == "или" {
            if first == 0 { return t.count < 12 }
            // The subject can govern both alternatives in «они или работают,
            // или спят». In «он или она закажет сок или воду» it is itself
            // part of a choice. Keep the two choices separate.
            if first == 1, Self.pronouns.contains(t[0]) || t[0] == "это",
               !Self.pronouns.contains(a), signal >= 0.77 { return true }
            // A verb governing both alternatives is outside the pair,
            // e.g. «возьми или чай, или кофе».
            if b == "же" && t.count > second + 2 { return true }
            let i = first - 1
            if !role(t[i]).isDisjoint(with: [.verb, .imperative]) { return true }
            guard i > 0 else { return false }
            return firstPerson(t[i - 1], t[i])
                || (Self.objects.contains(t[i]) && role(t[i - 1]).contains(.imperative))
        }
        if second == first + 2 {
            if ["днём ночью", "днем ночью", "стар млад", "так сяк", "так этак", "смех грех", "туда сюда",
                "зимой летом", "там тут", "там сям", "день ночь"].contains(a + " " + b) { return false }
            if first == 0 && Self.pronouns.contains(a) && Self.pronouns.contains(b) { return true }
            if first > 0 && role(t[first - 1]).contains(.verb),
               (Self.objects.contains(a) && Self.objects.contains(b))
                || (!modifier(a) && !modifier(b) && !role(a).contains(.verb) && role(b).contains(.subject)) {
                return true
            }
            if first == 0 || Self.timeOrPlace.contains(t[first - 1]),
               role(a).contains(.subject), role(b).contains(.subject) { return true }
        }
        // Two occurrences need not be a pair. A clause can begin
        // with «и» and contain another conjunction of its own.
        if Self.prepositions.contains(a) && Self.prepositions.contains(b) { return false }
        if first > 0, t[..<first].contains(where: Self.subordinate.contains),
           !role(t[first - 1]).contains(.verb), b == "это" || Self.pronouns.contains(b) { return false }
        // Short lists may end after the first word on the right. Require
        // the usual second-gap threshold until another word arrives.
        return signal >= 0.90 || (signal >= 0.62 && t.count > second + 2)
    }

    private func describesNoun(_ word: String) -> Bool {
        if ["все", "мой", "моя", "моё", "мои", "твой", "твоя", "твои", "наш", "наша",
            "наши", "ваш", "ваша", "ваши", "этот", "эта", "эти", "их"].contains(word) { return true }
        return ["ый", "ий", "ой", "ая", "яя", "ое", "ее", "ые", "ие"].contains(where: word.hasSuffix)
    }

    private func rightClause(_ part: ArraySlice<String>, left: String?) -> Bool {
        let terms = part.filter { !modifier($0) || $0 == "все" }
        guard let v = terms.last, terms.count >= 2, v == part.last else { return false }
        let start = terms[0]
        if start == "стало" && role(v).isSuperset(of: [.shortAdjective, .neuter]) && left != "оно" { return true }
        if terms.count == 2 && (start == "это" || start == "всё") {
            return role(v).contains(.verb) && role(v).isDisjoint(with: [.plural, .first, .second, .masculine, .feminine])
        }
        if terms.count == 2 && Self.objects.contains(start) {
            return ["пришлось", "придётся", "придется", "удалось", "стало", "нужно"].contains(v)
        }
        if terms.count == 3 {
            if Self.pronouns.contains(start), Self.objects.contains(terms[1]) { return agrees(start, v) }
            if Self.objects.contains(start) {
                return agrees(v, terms[1]) && (role(v).contains(.notObject) || role(terms[1]).contains(.intransitive))
            }
            if role(terms[1]).contains(.subject), agrees(terms[1], v), !Self.prepositions.contains(start),
               role(start).isDisjoint(with: [.verb, .subject, .shortAdjective]),
               describesNoun(start),
               role(terms[1]).contains(.notObject) || role(v).contains(.intransitive) { return true }
            // In «играли и смеялись маленькие дети» the final noun
            // belongs to both verbs. Require a separate actor on the left.
            if left != nil, role(start).isSuperset(of: [.verb, .intransitive]),
               role(v).contains(.subject), agrees(v, start),
               !Self.prepositions.contains(terms[1]) && !role(terms[1]).contains(.verb) { return true }
            return false
        }
        guard terms.count == 2 else { return false }
        if Self.pronouns.contains(start) { return agrees(start, v) }
        guard let left else { return false }
        // A duration or an expression such as «нос к носу» can follow
        // an intransitive verb without introducing a new actor.
        if agrees(left, start), ["час", "день", "месяц", "год", "век", "нос", "бок", "глаз"].contains(v) {
            return false
        }
        // An inanimate noun can be an object before or after a verb.
        for (noun, verb) in [(start, v), (v, start)] where role(noun).contains(.subject) && agrees(noun, verb) {
            // A likely nominative plural is weak evidence after a singular
            // transitive predicate that already agrees with the first actor.
            // «Он покупает и продаёт изделия» still has one subject.
            if role(noun).contains(.plural), role(verb).isDisjoint(with: [.plural, .intransitive]),
               agrees(left, verb) { continue }
            if role(noun).contains(.notObject) || role(verb).contains(.intransitive) || !agrees(left, verb) {
                return true
            }
        }
        return false
    }
}
