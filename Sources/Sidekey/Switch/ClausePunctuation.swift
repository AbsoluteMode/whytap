import Foundation
import NaturalLanguage

/// Extra evidence for gaps a word-pair rule cannot resolve. The caller owns
/// one instance on the punctuation queue. It only returns *new* comma sites.
// WHY: docs/decisions/2026-12-29-type-helper-comma-window.md
final class ClausePunctuation {
    private let russian: RussianClauses
    private let tagger: NLTagger?
    private static let links = ["and", "but", "or", "so", "yet"]
    private static let conditions = ["if", "when", "unless", "although", "once", "while", "before", "after"]

    init(roles: [String: UInt16]) {
        russian = RussianClauses(roles: roles)
        tagger = NLTagger.availableTagSchemes(for: .word, language: .english).contains(.lexicalClass)
            ? NLTagger(tagSchemes: [.lexicalClass]) : nil
    }

    /// Distances from the final word. Do not infer a second clause across an
    /// existing delimiter, a dangling identifier or a shared conditional.
    func confirmed(_ words: [String], scores: [Float] = []) -> Set<Int> {
        let start = words.dropLast().lastIndex { $0.last.map(LayoutWriting.marks.contains) == true }
        let tail = words[(start.map { $0 + 1 } ?? 0)...]
        guard (3...12).contains(tail.count) else { return [] }
        let link = tail.suffix(CommaReview.linkReach).lastIndex { ["и", "или"].contains($0.lowercased()) }
        guard tail.count < 12 || link != nil else { return [] }
        var t: [String] = []
        for i in tail.indices {
            let raw = tail[i]
            if link == i + 1, WritingWindow.closedFragment(raw) {
                t.append("") // A title or score cannot act as a predicate or subject.
                continue
            }
            let stem = raw.prefix { $0.isLetter || $0.isNumber || $0 == "'" || (link != nil && $0 == "-") }
            guard !stem.isEmpty, raw.dropFirst(stem.count).allSatisfy(LayoutWriting.marks.contains) else { return [] }
            t.append(stem.lowercased())
        }
        if t[0].first?.isASCII == true {
            return english(t, raw: tail.joined(separator: " "))
        }
        let shared = link != nil && (start.map { i in
            guard words[i].last == "," else { return false }
            let prefix = words[...i].reversed().prefix { $0.last.map { !".!?…".contains($0) } == true }.reversed()
            let head = prefix.first?.lowercased()
            return prefix.contains { SentenceLead.classify($0) == .dependent }
                || head == "раз" || head == "как"
        } ?? false)
        let question = link.map { RussianClauses.sharedQuestion(words, at: $0) } ?? false
        return russian.confirmed(t, title: tail.first?.first?.isUppercase == true,
                                 shared: shared || question, ending: tail.last?.last, scores: scores)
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
