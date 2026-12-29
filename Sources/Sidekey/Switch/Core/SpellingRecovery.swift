import Foundation

/// Additional in-place spelling evidence, evaluated only once the physical
/// layout has been chosen. Never proposes a different keyboard or punctuation.
// WHY: docs/decisions/2026-12-29-type-helper-typos.md
enum SpellingRecovery {
    /// An exact dictionary match can explain both fragments without replacing
    /// either with an unrelated word. Two recognized words always stay separate.
    static func joined(_ left: String, _ right: String, model: LayoutLanguageModel) -> String? {
        guard left.count >= 2, right.count >= 2, (6...18).contains(left.count + right.count),
              left.first?.isLetter == true, left.dropFirst().allSatisfy(\.isLowercase),
              right.allSatisfy(\.isLowercase) else { return nil }
        let start = left.lowercased()
        let combined = start + right
        // A long inflection can be missing from the frequency table.
        // Require agreement from both Russian dictionaries and support
        // for every letter sequence, including the one across the space.
        let frequency = model.words[combined] ?? -.infinity
        let inflection = model.script == .native && combined.count >= 9 && start.count >= 3 && right.count >= 3
        guard frequency >= -5.8 || inflection,
              let forms = model.modernForms, forms.canSuggest(combined),
              model.script == .latin || model.russianForms?.canSuggest(combined) == true,
              frequency >= -5.8 || model.rarestSequenceCount(in: combined) >= 12,
              !model.protectsInput(start), !model.protectsInput(right), !model.protectsInput(combined),
              !model.acceptsSpelling(start) || !model.acceptsSpelling(right),
              model.pairCount(start, right) == 0, model.spellingContext?.pair(start, right).observed != true
        else { return nil }
        // Do not erase a complete word if an interior slip in the second
        // one makes two more frequent words ("specific ations" could mean
        // "specific actions"). The existing phrase model gets to decide.
        if start.count >= 4, let first = model.words[start], first > frequency {
            var competing = false
            forms.candidates(for: right) { candidate, _, offset in
                if offset > 0, candidate.last == right.last,
                   let second = model.words[candidate], second > frequency,
                   model.russianForms?.canSuggest(candidate) != false {
                    competing = true
                }
            }
            if competing { return nil }
        }
        return left + right
    }

    /// A single real word always wins. A rare entry from the frequency
    /// list alone can still be a transposition or an omitted double letter.
    static func corrected(_ typed: String, model: LayoutLanguageModel) -> String? {
        guard (6...18).contains(typed.count), typed.dropFirst().allSatisfy(\.isLowercase) else { return nil }
        let word = typed.lowercased()
        guard !word.contains("ё"), let forms = model.modernForms,
              !model.protectsInput(word), !forms.contains(word),
              model.script == .latin || model.russianForms != nil,
              model.russianForms?.contains(word) != true,
              model.russianForms?.hasCompetingInfinitive(word) != true,
              (model.words[word] ?? -.infinity) < -5.5 else { return nil }
        let letters = Array(word)
        guard !LayoutSpelling.hasLongRepeat(letters) else { return nil }
        let rare = model.rarestSequenceCount(in: word)
        guard rare <= 25 || (letters.count >= 8 && model.knows(word)) else { return nil }

        let readings = forms.nearby(word)
        let choices = readings.filter {
            forms.canSuggest($0.word) && model.russianForms?.canSuggest($0.word) != false
                && !model.protectsInput($0.word)
        }
        guard let (winner, gain) = bestMatch(in: choices, for: word, model: model) else { return nil }
        let fixed = winner.word
        let frequency = model.words[fixed] ?? -.infinity
        // Infer a particular key only when there is exactly one single-edit
        // reading, including omissions and stray keys. An adjacent key by
        // itself cannot displace the ranker's choice or pick an inflection.
        if winner.isNeighbour, typed == word, !model.knows(word), rare <= 8, gain >= 0.5,
           fixed.last == word.last || (word.last != "б" && word.last != "ю"),
           !word.contains("z") || word.replacingOccurrences(of: "z", with: "s") != fixed,
           !choices.contains(where: { other in
               // A second slip could mean a different common word,
               // e.g. «качарь» could be «качать» or «скачать».
               other.word != fixed && (other.isSingle ||
                   (model.words[other.word] ?? -.infinity) >= max(-6.1, frequency - 0.6))
           }) {
            let support = model.rarestSequenceCount(in: fixed)
            // Many Russian inflections are present in both dictionaries
            // without a frequency. Require strong character evidence there.
            if support >= 3 && frequency >= (model.script == .latin ? -5.4 : -5.9)
                || (model.script == .native && letters.count >= 8 && rare <= 2 && support >= 16) {
                return fixed
            }
        }
        // Leave shortening to the ordinary one-key rules. Dropping a key
        // here can silently pick the wrong spelling variant or proper name.
        guard fixed.count >= max(7, letters.count), !fixed.hasPrefix(word),
              let initial = fixed.first else { return nil }

        if winner.isSingle {
            let advantage = frequency - (model.words[word] ?? -.infinity)
            guard typed == word, frequency >= -5.9, advantage >= 1.5, fixed.last == letters.last else { return nil }
            if winner.isSwapOrRepeat, initial == letters.first,
               gain >= 0, rare <= 25 || (frequency >= -4.75 && advantage >= 2 && gain >= 1) {
                return fixed
            }
            guard !winner.isDistant, !model.knows(word), frequency >= -5.35, letters.count >= 7,
                  gain >= 1, rare <= 3, model.script == .latin || !word.hasSuffix("ся") else { return nil }
            return fixed
        }
        // A protected name can veto a two-slip guess, even though we
        // cannot suggest it. “kkpling” is one key away from “kipling”.
        guard !model.knows(word), letters.count >= 7, !choices.contains(where: \.isSingle),
              !readings.contains(where: {
                  $0.word != fixed && ($0.isSingle || $0.isTwoSwapsOrRepeats) && model.knows($0.word)
              }),
              rare <= 5, gain >= (winner.isTwoSwapsOrRepeats && rare == 0 ? 2 : 3.5) else { return nil }
        // Russian inflection gives many valid forms no frequency entry. A
        // common word should not win solely because a rival is unranked.
        if model.script == .native {
            if frequency < -6.1 {
                guard letters.count >= 9, gain >= 5.5, fixed.suffix(3) == word.suffix(3) else { return nil }
            }
            if choices.contains(where: {
                $0.word != fixed && $0.cost <= winner.cost + 3 && !model.knows($0.word)
            }) { return nil }
        } else if frequency < -6.1 {
            return nil
        }
        if letters.first != initial {
            guard rare == 0, frequency >= -5.7, fixed.count == letters.count,
                  fixed.prefix(2).elementsEqual(letters.prefix(2).reversed())
                    || SpellingWordForms.adjacent(letters[0], initial) else { return nil }
        }
        if letters.last != fixed.last {
            guard rare == 0, letters.count >= 8, frequency >= (winner.isTwoSwapsOrRepeats ? -6 : -5.4),
                  model.script == .latin || (letters.last != "б" && letters.last != "ю") else { return nil }
        }
        if model.script == .latin {
            // Technical and compound terms can be absent from the dictionary.
            // "worksafe" is a better reading than an edit to "workspace".
            for i in 3...(letters.count - 3) {
                if model.knows(String(letters[..<i])), model.knows(String(letters[i...])) { return nil }
            }
            // English has no second inflection dictionary. Before acting,
            // check for a competing word that a physically distant key
            // excluded from the search. It can only block this proposal.
            let wider = forms.nearby(word, includingDistantPairs: true)
            guard !wider.isEmpty, !wider.contains(where: { other in
                other.isDistantPair && other.word.first == letters.first
                    && (other.word.last == letters.last || fixed.last != letters.last)
                    && (model.words[other.word] ?? -.infinity) >= frequency - 1
            }) else { return nil }
        }
        if typed == word { return fixed }
        // Capitalized words are often names. Keep every typed letter and
        // the initial, and require the lowest possible two-edit cost.
        guard winner.isTwoSwapsOrRepeats, letters.count >= 8, frequency >= -5.9,
              initial == letters.first, letters.sorted() == fixed.sorted() else { return nil }
        return String(typed.prefix(1)) + fixed.dropFirst()
    }

    private static func bestMatch(in choices: [SpellingWordForms.Match], for word: String,
                                  model: LayoutLanguageModel) -> (SpellingWordForms.Match, Float)? {
        guard !choices.isEmpty else { return nil }
        let source = model.spelling(word)
        let length = word.count
        var winner: SpellingWordForms.Match?
        var gain: Float = 0, best = -Float.infinity, runnerUp = -Float.infinity
        for match in choices {
            let candidate = match.word
            // Normalize for the different number of characters. Otherwise
            // deleting a letter improves most strings simply by shortening them.
            let improvement = model.spelling(candidate) - source + Float(candidate.count - length)
            let frequency = max(-7, model.words[candidate] ?? -7)
            // One decade of frequency earns three points. Cap the contribution
            // of character sequences so they cannot outweigh an entire slip.
            let score = 3 * frequency + min(4, max(-3, improvement)) - Float(match.cost)
                - (candidate.last == word.last ? 0 : 2) - (candidate.first == word.first ? 0 : 1.5)
            if score > best {
                runnerUp = best
                best = score
                winner = match
                gain = improvement
            } else {
                runnerUp = max(runnerUp, score)
            }
        }
        // A six-point lead is the same score difference as two orders
        // of magnitude in frequency with identical mechanical evidence.
        guard let winner, best - runnerUp >= 6 else { return nil }
        return (winner, gain)
    }
}
