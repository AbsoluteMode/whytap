import Foundation

/// A second pass for words the single-word rules left alone. The forms
/// index supplies possible edits, the frequency table and the observed
/// neighbour decide between them. Neither table learns from typed text.
// WHY: docs/decisions/2026-12-26-switch-writing.md
enum ContextualSpelling {
    // A missing vowel and final soft sign can leave several possible
    // finite verbs. Only consider an infinitive next to a modal, with
    // the same unique spelling in both independent dictionaries.
    static func infinitive(_ fragment: String, model: LayoutLanguageModel) -> String? {
        guard fragment.hasSuffix("т"), (6...14).contains(fragment.count),
              fragment.dropFirst().allSatisfy(\.isLowercase), let forms = model.russianForms,
              let modern = model.modernForms else { return nil }
        let lower = fragment.lowercased()
        guard !model.acceptsSpelling(lower), !model.acceptsSpelling(lower + "ь") else { return nil }
        var match: String?
        for vowel in "аеиоуыя" {
            let candidate = String(lower.dropLast()) + String(vowel) + "ть"
            guard forms.canSuggest(candidate), modern.canSuggest(candidate) else { continue }
            guard match == nil else { return nil }
            match = candidate
        }
        guard let match, model.rarestSequenceCount(in: match) >= 10 else { return nil }
        return fragment == lower ? match : match.prefix(1).uppercased() + match.dropFirst()
    }

    private struct Choice {
        let word: String
        let frequency: Float
        let count: Int
        let change: SpellingWordForms.Change
        let position: Int
        let score: Float
    }

    static func correction(_ word: String, model: LayoutLanguageModel, after left: String? = nil,
                           before right: String? = nil) -> String? {
        let n = word.count
        let english = model.script == .latin
        guard let modern = model.modernForms, (3...16).contains(n),
              let forms = english ? modern : model.russianForms,
              word.dropFirst().allSatisfy(\.isLowercase) else { return nil }
        let lower = word.lowercased()
        let capital = lower != word
        // Four-letter Russian fragments sometimes occur in a secondary
        // word list. Let a much more frequent missing-vowel reading compete
        // only if the main dictionary does not recognize the fragment.
        guard !forms.contains(lower), !model.protectsInput(lower),
              !modern.contains(lower) || (!english && n == 4),
              (model.words[lower] ?? -.infinity) < (english ? -5.5 : -6.25),
              !capital || n >= 5, n >= 4 || left != nil || right != nil else { return nil }
        let letters = Array(lower)
        guard !letters.indices.dropFirst(2).contains(where: {
            letters[$0] == letters[$0 - 1] && letters[$0] == letters[$0 - 2]
        }) else { return nil }
        let previous = left?.lowercased()
        var best: Choice?
        var next = -Float.infinity
        forms.candidates(for: lower, includeLastKey: true) { candidate, change, i in
            guard let frequency = model.words[candidate], frequency >= -5.85,
                  modern.canSuggest(candidate), !model.protectsInput(candidate) else { return }
            let count = previous.map { model.pairCount($0, candidate) }
                ?? right.map { model.pairCount(candidate, $0) } ?? 0
            // Revisiting a preceding word requires an attested pair.
            if right != nil && count < 6 { return }
            let bonus: Float
            switch change {
            case .swap: bonus = 0.9
            case .missing: bonus = 0.1
            case .extra:
                guard i > 0, letters[i - 1] == letters[i] else { return }
                bonus = 0.55
            case .substitute:
                let replacement = candidate[candidate.index(candidate.startIndex, offsetBy: i)]
                let vowel = !english && i == 0 && (letters[0] == "о" && replacement == "а"
                                                 || letters[0] == "а" && replacement == "о")
                guard vowel || SpellingWordForms.adjacent(letters[i], replacement) else { return }
                if i == 0 && !vowel && count == 0 { return }
                // The Б and Ю keys may still be punctuation.
                if i == n - 1 && (letters[i] == "б" || letters[i] == "ю") { return }
                bonus = 0
            }
            // After a missed correction the following word can distinguish
            // two readings. Compare how strongly each predicts that word:
            // a much larger share of "thank" than "think" precedes "you".
            let context = log10(Float(1 + count))
            let score = bonus + (right == nil ? frequency + min(2, context) : context - frequency)
            if score > (best?.score ?? -.infinity) {
                next = best?.score ?? -.infinity
                best = Choice(word: candidate, frequency: frequency, count: count,
                              change: change, position: i, score: score)
            } else {
                next = max(next, score)
            }
        }
        guard let best, best.score - next >= (n <= 4 && right == nil ? 1.2 : 0.9),
              !capital || best.frequency >= -4.2,
              best.frequency - (model.words[lower] ?? -.infinity) >= 2 else { return nil }
        let gain = model.spelling(best.word) - model.spelling(lower)
        let rare = model.rarestSequenceCount(in: lower)
        let support = model.rarestSequenceCount(in: best.word)
        let phrase = best.count >= 6
        if n == 3 {
            guard phrase, best.frequency >= -3.5, gain >= 0.6, best.change != .extra,
                  best.change == .missing || best.count >= 40 else { return nil }
        } else if best.change == .swap {
            // The Russian pass has already compared swaps with other
            // inflections («сказла» could also mean «сказала»). Only new
            // evidence from a word pair can resolve that ambiguity here.
            guard english || phrase, best.frequency >= (phrase ? -5.5 : -4.8), support >= 3,
                  gain >= (phrase ? -0.5 : 0.25) else { return nil }
        } else if best.change == .missing || best.change == .extra {
            guard best.frequency >= (phrase ? -4.8 : n <= 4 ? -3.7 : -4.3), support >= 5 else { return nil }
            if !phrase {
                guard support > rare, gain >= (n <= 4 ? 0.75 : 0.3), rare <= 10,
                      n >= 5 || best.change == .missing else { return nil }
            } else if gain < -1 { return nil }
            // A missing initial can compete with an interior repair.
            if !english && forms.disambiguate(best.word, for: lower, model: model) != best.word { return nil }
        } else if best.position == n - 1 {
            // A different inflection is risky. Only accept a unique nearby
            // key on a long unknown word, or independent contextual evidence.
            guard (phrase && best.frequency >= -4.5 && gain >= -0.5)
                || (!next.isFinite && n >= 7 && best.frequency >= -5.6 && support >= 3
                    && support > rare && gain >= 1.15) else { return nil }
        } else if best.position == 0 {
            guard !capital, n >= 5, !next.isFinite, rare == 0, support >= 10,
                  best.frequency >= -5.5, gain >= 0.5 else { return nil }
        } else {
            guard (phrase && best.frequency >= -4.3 && gain >= 0.25)
                || (english && n >= 5 && rare <= 3 && best.frequency >= -4.4 && gain >= 1.75)
            else { return nil }
        }
        return capital ? best.word.prefix(1).uppercased() + best.word.dropFirst() : best.word
    }

    /// A long English word one key away from a single dictionary word
    /// («thosands», «guidlines»). The letter sequences of such a word are
    /// ordinary, so only the uniqueness of the reading speaks for it.
    // WHY: docs/decisions/2026-12-27-type-helper-measured-rules.md
    static func distinctive(_ word: String, model: LayoutLanguageModel) -> String? {
        let n = word.count
        guard model.script == .latin, (6...16).contains(n), word.allSatisfy(\.isLowercase),
              let modern = model.modernForms, !model.acceptsSpelling(word), !model.protectsInput(word),
              model.words[word] == nil else { return nil }
        let letters = Array(word)
        guard !letters.indices.dropFirst(2).contains(where: {
            letters[$0] == letters[$0 - 1] && letters[$0] == letters[$0 - 2]
        }) else { return nil }
        var best: String?
        var ambiguous = false
        modern.candidates(for: word, includeProtected: true, includeLastKey: true) { candidate, change, i in
            guard best == nil || best == candidate else { ambiguous = true; return }
            best = candidate
            guard modern.canSuggest(candidate), let frequency = model.words[candidate], frequency >= (n == 6 ? -4.7 : -5.5) else {
                ambiguous = true
                return
            }
            switch change {
            case .swap: break
            case .missing: if i == 0 || i == n { ambiguous = true }
            case .extra: if i == n - 1 && letters[i] != letters[i - 1] { ambiguous = true }
            case .substitute:
                let key = candidate[candidate.index(candidate.startIndex, offsetBy: i)]
                let vowels = "aeiou".contains(letters[i]) && "aeiou".contains(key)
                // "Merchandize" is a spelling, not a slip.
                if letters[i] == "z" && key == "s" { ambiguous = true }
                if i == 0 || i == n - 1 || !(vowels || SpellingWordForms.adjacent(letters[i], key)) { ambiguous = true }
            }
        }
        modern.completions(of: word) { _, _ in ambiguous = true }
        return ambiguous ? nil : best
    }
}
