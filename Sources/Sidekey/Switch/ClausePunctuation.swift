import Foundation
import NaturalLanguage

/// Extra evidence for gaps a word-pair rule cannot resolve. The caller owns
/// one instance on the punctuation queue. It only returns *new* comma sites.
// WHY: docs/decisions/2026-12-29-type-helper-comma-window.md
final class ClausePunctuation {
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
    private let roles: [String: UInt16]
    private let tagger: NLTagger?
    private static let pronouns = ["я", "ты", "он", "она", "оно", "мы", "вы", "они"]
    private static let openers = ["если", "когда", "пока", "хотя", "поскольку"]
    private static let links = ["and", "but", "or", "so", "yet"]
    private static let conditions = ["if", "when", "unless", "although", "once", "while", "before", "after"]

    init(roles: [String: UInt16]) {
        self.roles = roles
        tagger = NLTagger.availableTagSchemes(for: .word, language: .english).contains(.lexicalClass)
            ? NLTagger(tagSchemes: [.lexicalClass]) : nil
    }

    /// Distances from the final word. Do not infer a second clause across an
    /// existing delimiter, a dangling identifier or a shared conditional.
    func confirmed(_ words: [String]) -> Set<Int> {
        let start = words.dropLast().lastIndex { $0.last.map(LayoutWriting.marks.contains) == true }
        let tail = words[(start.map { $0 + 1 } ?? 0)...]
        guard tail.count >= 3, tail.count < 12 else { return [] }
        let t = tail.map { $0.prefix(while: { $0.isLetter || $0.isNumber || $0 == "'" }).lowercased() }
        guard !t.contains(""), zip(t, tail).allSatisfy({ token, raw in
            raw.dropFirst(token.count).allSatisfy(LayoutWriting.marks.contains)
        }) else { return [] }
        if t[0].first?.isASCII == true {
            return english(t, raw: tail.joined(separator: " "))
        }
        if (3...4).contains(t.count), tail.first?.first?.isUppercase == true,
           SentencePunctuation.vocatives.contains(t[0]),
           role(t[t.count - 1]).contains(.imperative),
           t.dropFirst().dropLast().allSatisfy({ modifier($0) || ["сегодня", "завтра"].contains($0) }) {
            return [t.count - 1]
        }
        if t.count == 3, tail.first?.first?.isUppercase == true,
           SentencePunctuation.vocatives.contains(t[0]), role(t[1]).contains(.imperative) { return [2] }
        return russian(t)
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

    private func modifier(_ s: String) -> Bool {
        role(s).contains(.adverb) || ["не", "уже", "снова", "ещё", "еще", "тут", "же", "даже", "вдруг"].contains(s)
    }

    private func russian(_ t: [String]) -> Set<Int> {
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
        guard let j = t.lastIndex(of: "и"), j >= 2, (3...4).contains(t.count - j),
              !t[..<j].contains(where: { Self.openers.contains($0) || ["и", "или", "что", "чтобы", "как", "где", "пусть"].contains($0) })
        else { return [] }
        let verbs = t[..<j].indices.filter { role(t[$0]).contains(.verb) }
        guard verbs.count == 1, verbs[0] > 0, agrees(t[0], t[verbs[0]]) else { return [] }
        // Subject first ("и ты ответил") or an intransitive predicate
        // followed by its subject ("и открылось меню"). Object nouns after
        // a transitive verb cannot prove a new subject ("и открыл меню").
        let into = t[(j + 1)...]
        if Self.pronouns.contains(t[0]), into.count == 3,
           Self.pronouns.contains(t[j + 1]), ["его", "её", "ее", "меня", "тебя", "нас", "вас", "их", "ему", "ей", "мне"].contains(t[j + 2]),
           agrees(t[j + 1], t[last]) { return [t.count - j] }
        let right = into.filter { !modifier($0) }
        guard right.count == 2 else { return [] }
        let a = right[0], b = right[1]
        if a == "стало", Self.pronouns.contains(t[0]), t[0] != "оно",
           role(b).isSuperset(of: [.shortAdjective, .neuter]) { return [t.count - j] }
        let firstSubject = agrees(a, b)
        let lastSubject = agrees(b, a) && role(b).contains(.subject)
            && (role(a).contains(.intransitive) || role(b).contains(.notObject))
        return firstSubject || lastSubject ? [t.count - j] : []
    }

    private func english(_ t: [String], raw: String) -> Set<Int> {
        let condition = Self.conditions.contains(t[0])
        let last = t.count - 1
        guard let tagger, condition || t.suffix(4).contains(where: Self.links.contains),
              t.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } })
        else { return [] }
        tagger.string = raw
        defer { tagger.string = nil }
        tagger.setLanguage(.english, range: raw.startIndex..<raw.endIndex)
        let tags = tagger.tags(in: raw.startIndex..<raw.endIndex, unit: .word, scheme: .lexicalClass,
                               options: [.omitPunctuation, .omitWhitespace]).map { $0.0 }
        guard tags.count == t.count else { return [] }
        func predicate(_ i: Int) -> Bool {
            (tags[i] == .verb || ["will", "would", "can", "could", "should", "must"].contains(t[i]))
                && !t[i].hasSuffix("ing") && (i == 0 || t[i - 1] != "to")
        }
        func clause(_ part: Range<Int>) -> Bool {
            var i = part.lowerBound
            func more() -> Bool { i < part.upperBound }
            if more(), tags[i] == .adverb { i += 1 }
            guard more() else { return false }
            if ["i", "you", "we", "he", "she", "it", "they", "nobody", "everyone", "someone", "nothing"].contains(t[i])
                || (["this", "that"].contains(t[i]) && i + 1 < part.upperBound && tags[i + 1] == .adverb) {
                i += 1
            } else {
                if tags[i] == .determiner || ["my", "our", "your", "her", "his", "their", "its"].contains(t[i]) {
                    i += 1
                }
                guard more(), tags[i] == .noun else { return false }
                i += 1
            }
            if more(), tags[i] == .adverb { i += 1 }
            return more() && predicate(i)
        }
        if condition, last >= 3 {
            for i in max(3, last - 3)...last {
                let before = t[i - 1]
                let complete = ["finish", "finishes", "passes", "pass", "arrives", "works", "fails", "happens",
                                "starts", "ends", "opens", "closes"].contains(before)
                let passive = before.hasSuffix("ed") && ["is", "are", "was", "were", "been"].contains(t[i - 2])
                let gerund = ["after", "before", "while"].contains(t[0]) && t[1].hasSuffix("ing")
                    && tags[1] == .verb && tags[i - 1] == .noun
                guard clause(1..<i) || gerund || (complete && tags[i - 2] == .noun),
                      !t[1..<i].contains(where: Self.links.contains),
                      !["to", "that", "whether", "what", "how", "if", "will", "can", "could", "would", "not",
                        "never", "just", "only", "still", "very", "quite", "really"].contains(before),
                      tags[i - 1] != .preposition
                else { continue }
                // The subject of a complement in "if you think he is ready"
                // is still part of the condition. Nor can a bare object noun
                // ("if you need help") justify closing the clause.
                let personal = ["i", "you", "we", "they", "he", "she", "it"].contains(t[i])
                let nominal = ["the", "my", "your", "our", "their"].contains(t[i])
                let modal = i + 2 <= last && ["will", "can", "must", "should"].contains(t[i + 2])
                if (personal || nominal),
                   (tags[i - 1] != .verb || complete || (personal && (before.hasSuffix("ing") || passive))
                    || (nominal && modal && before.hasSuffix("s"))),
                   clause(i..<t.count) { return [t.count - i] }
                let imperatives = ["call", "send", "check", "let", "tell", "open", "close", "try", "keep", "ask",
                                   "make", "come", "click", "start", "email", "reply", "save", "run", "press", "use",
                                   "contact", "take", "bring", "give", "restart", "turn", "write", "leave"]
                guard i < last else { continue }
                if t[i] == "please", imperatives.contains(t[i + 1]),
                   !["you", "we", "i"].contains(before) { return [t.count - i] }
                let phrasal = t[i] == "turn" && ["off", "on"].contains(t[i + 1])
                if imperatives.contains(t[i]),
                   phrasal || ["me", "us", "it", "her", "him", "them", "the", "your", "my", "a", "here", "again"].contains(t[i + 1]),
                   tags[i - 1] == .noun || tags[i - 1] == .pronoun || tags[i - 1] == .number
                    || (tags[i - 1] == .adjective && tags[i - 2] == .determiner && t[i + 1] == "me")
                    || passive || (phrasal && tags[i - 1] == .verb && before.hasSuffix("s"))
                    || complete || ["ready", "offline", "time", "help", "otherwise"].contains(before)
                {
                    return [t.count - i]
                }
            }
        } else if let j = t.lastIndex(where: Self.links.contains), j >= 2, (3...4).contains(t.count - j),
                  !t[..<j].contains(where: { Self.conditions.contains($0) || ($0 == "and" && t[j] == "and")
                      || ["that", "whether", "because", "who", "which", "what", "how"].contains($0) }),
                  clause(0..<j) || (t[0] == "please" && tags[1] == .verb),
                  clause((j + 1)..<t.count) {
            let right = t[(j + 1)...]
            if t[j] == "so", right.first == "that" || right.contains(where: { ["can", "could", "may", "might", "would"].contains($0) }) {
                return [] // purpose, not necessarily consequence
            }
            if t[j] == "and" {
                if right.starts(with: ["i", "think"]) || right.starts(with: ["i", "believe"]) { return [] }
                // Avoid interpreting a recipient or a short, closely linked
                // pair as a demand for an extra comma.
                if tags[j - 2] == .preposition || ["to", "with"].contains(t[j - 2]) { return [] }
                if tags[j - 1] == .noun, !tags[..<j].contains(.verb) { return [] }
                if j <= 4, raw.last.map({ ".!?".contains($0) }) == true { return [] }
            }
            return [t.count - j]
        }
        return []
    }
}
