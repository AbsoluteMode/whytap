import Foundation

extension RussianWordForms {
    /// A few regular spelling mistakes even occur in the frequency table.
    /// Only an unrecognized source and a dictionary-confirmed result qualify.
    /// In particular, leave both «нравится» and «нравиться» intact.
    func orthographicRepair(_ word: String, model: LayoutLanguageModel) -> String? {
        let candidate: String
        if word.hasSuffix("ться") {
            candidate = word.dropLast(3) + "ся"
        } else if word.hasSuffix("ешся") || word.hasSuffix("ишся") || word.hasSuffix("ёшся") {
            candidate = word.dropLast(2) + "ься"
        } else if word.hasSuffix("еш") || word.hasSuffix("иш") || word.hasSuffix("ёш") || word.hasSuffix("щ") {
            candidate = word + "ь"
        } else if word.hasSuffix("шол") {
            // A swap would change a masculine past tense into a neuter one.
            candidate = word.dropLast(2) + "ёл"
        } else if word.hasPrefix("сд") || word.hasPrefix("зд") {
            candidate = (word.first == "с" ? "з" : "с") + word.dropFirst()
            guard (model.words[candidate] ?? -.infinity) >= -5.5 else { return nil }
        } else {
            return nil
        }
        return canSuggest(candidate) ? candidate : nil
    }

    /// Dropping ь can make a valid finite verb while a single vowel
    /// correction would make an infinitive. The word alone cannot choose.
    func hasCompetingInfinitive(_ word: String) -> Bool {
        guard word.hasSuffix("ться") else { return false }
        let ending = word.count - 5
        var competing = false
        candidates(for: word) { candidate, _, index in
            if index >= ending, candidate.hasSuffix("ться") { competing = true }
        }
        return competing
    }

    /// A new prefixed verb can be absent even when its stem is familiar.
    /// Replacing an internal consonant can completely change its meaning.
    private func hasKnownStem(_ word: String, before index: Int) -> Bool {
        for prefix in ["за", "по", "при", "про", "до", "от", "раз", "пере", "под", "на", "вы", "само"]
        where prefix.count <= index && word.hasPrefix(prefix) {
            if contains(String(word.dropFirst(prefix.count))) { return true }
        }
        return false
    }

    // A plausible keystroke and an increase in letter-sequence probability
    // supply different evidence. Removing a letter improves the raw score by
    // itself, so an extra letter needs a bigger gain than a missing one.
    // WHY: docs/decisions/2026-12-26-switch-writing.md
    private enum Slip {
        case swapped, doubled, missing, neighbor, phonetic, stray, extra, other

        var evidence: (bonus: Float, minimumGain: Float, rareGain: Float) {
            switch self {
            case .swapped:  return (1, 0.5, 1.25)
            case .doubled:  return (0.9, 0.45, 1)
            case .missing:  return (0.35, 0.25, 1.25)
            case .neighbor: return (0.5, 0.95, 1.65)
            case .phonetic: return (0.2, 0.75, 1.5)
            case .stray:    return (0, 1.8, 2.8)
            case .extra:    return (-0.6, 2.4, 3.4)
            case .other:    return (-0.5, 1.9, 2.6)
            }
        }
    }

    // Russian and Russian (Apple) have the same three letter rows. Use
    // quarter-key offsets to account for the stagger between adjacent rows.
    private static let positions: [Character: (x: Int, y: Int)] = {
        var result: [Character: (Int, Int)] = [:]
        for (y, row) in ["йцукенгшщзхъ", "фывапролджэ", "ячсмитьбю"].enumerated() {
            for (x, letter) in row.enumerated() { result[letter] = (4 * x + [0, 1, 3][y], y) }
        }
        return result
    }()

    private static func adjacent(_ x: Character, _ y: Character) -> Bool {
        guard let a = positions[x], let b = positions[y] else { return false }
        return abs(a.x - b.x) <= 4 && abs(a.y - b.y) <= 1
    }

    private static let sounds: Set<String> = [
        "ао", "оа", "ие", "еи", "ая", "яа", "ыи", "иы", "сз", "зс", "бп", "пб",
        "дт", "тд", "фв", "вф", "шж", "жш", "кг", "гк", "чц", "цч", "чщ", "щч", "ьъ", "ъь"
    ]

    private static func slip(_ change: Change, at i: Int, in typed: [Character], candidate: String) -> Slip? {
        switch change {
        case .swap: return .swapped
        case .missing: return .missing
        case .extra:
            if typed[i] == typed[i - 1] { return .doubled }
            // Keep the last letter. Б and Ю can also be punctuation.
            guard i + 1 < typed.count else { return nil }
            return adjacent(typed[i], typed[i - 1]) || adjacent(typed[i], typed[i + 1]) ? .stray : .extra
        case .substitute:
            // Changing the initial needs context, handled by LayoutSpelling.
            guard i > 0 else { return nil }
            let replacement = candidate[candidate.index(candidate.startIndex, offsetBy: i)]
            if adjacent(typed[i], replacement) { return .neighbor }
            return sounds.contains(String([typed[i], replacement])) ? .phonetic : .other
        }
    }

    private struct Candidate {
        let word: String
        let frequency: Float
        let gain: Float
        let slip: Slip
        let index: Int

        // Log-frequency dominates. Cap the contribution of letter sequences
        // so a plausible ending alone cannot outweigh a much more common word.
        var score: Float {
            frequency + slip.evidence.bonus + min(0.25, max(-0.45, (gain - 1) * 0.2))
        }
    }

    func correction(of word: String, capitalized: Bool, rarest: Float, model: LayoutLanguageModel) -> String? {
        let letters = Array(word)
        lazy var baseline = model.spelling(word)
        var best: Candidate?
        var runner = -Float.infinity
        candidates(for: word) { candidate, change, index in
            guard let slip = Self.slip(change, at: index, in: letters, candidate: candidate) else { return }
            let option = Candidate(word: candidate, frequency: model.words[candidate] ?? -6.65,
                                   gain: model.spelling(candidate) - baseline, slip: slip, index: index)
            if option.score > (best?.score ?? -Float.infinity) {
                runner = best?.score ?? -Float.infinity
                best = option
            } else {
                runner = max(runner, option.score)
            }
        }
        // Score alternatives before gating the winner. A weak reading may
        // still make a different correction too ambiguous to apply.
        guard let best, best.score - runner >= (letters.count < 7 ? 1.8 : 1.55) else { return nil }
        return validated(best, unique: !runner.isFinite, typed: word, letters: letters, capitalized: capitalized,
                         rarest: rarest, support: model.rarestSequenceCount(in: best.word))
    }

    private func validated(_ best: Candidate, unique: Bool, typed word: String, letters: [Character],
                           capitalized: Bool, rarest: Float, support: Float) -> String? {
        let n = letters.count
        let slip = best.slip
        if n == 5, ![.swapped, .doubled, .missing, .neighbor].contains(slip) { return nil }
        if n == 6, slip == .phonetic || slip == .other, rarest > 3, best.frequency < -4 { return nil }
        if slip == .other, best.index >= n - 2 { return nil }
        // A consonant before the ending can mark a diminutive or a
        // feminine noun. A vowel before «ся» can carry number or gender.
        if slip == .extra || slip == .stray {
            if best.index >= n - 2 || (best.index == n - 3 && word.hasSuffix("ся")) { return nil }
            if capitalized, n < 8 { return nil }
        }
        if slip != .swapped && slip != .doubled,
           hasKnownStem(word, before: best.index) { return nil }
        // A capital is also evidence for a name outside the dictionary.
        if capitalized {
            guard n >= 6, support >= 5, best.gain >= 0.75 else { return nil }
            if best.frequency < -4.5 || slip == .phonetic || slip == .other {
                guard n >= 9, support >= 20, best.gain >= 2.5 else { return nil }
            }
        }
        // Restoring a repeated consonant often makes the local sequence
        // *less* frequent. Require a single reading with a well-attested stem.
        if unique, n >= 6, support >= 4, slip == .missing,
           best.frequency >= -5.25 || rarest <= 30 || best.gain >= 1,
           best.word[best.word.index(best.word.startIndex, offsetBy: best.index)] == letters[best.index],
           !"аеёиоуыэюя".contains(letters[best.index]), best.gain >= -0.75 {
            return best.word
        }
        if slip == .missing, best.frequency >= -5, support > rarest, support >= 12,
           n >= 7 || best.frequency >= -4.4, best.gain >= -0.75 { return best.word }
        if slip == .phonetic, unique, n >= 7, support >= rarest, support >= 15,
           best.gain >= (best.frequency >= -6 ? 0.5 : 1.25) { return best.word }
        if rarest > 30, ![.phonetic, .neighbor, .swapped, .doubled].contains(slip) { return nil }
        if best.frequency >= -5.25 {
            if n < 7, slip == .neighbor, rarest > 3 || best.frequency < -4.6 || support == 0 { return nil }
            guard best.gain >= slip.evidence.minimumGain, best.gain >= 1 || support >= 5 else { return nil }
            if rarest > 0, support < rarest, best.frequency < -4.5,
               ![.doubled, .swapped, .missing].contains(slip) || best.gain < 1.3 { return nil }
        } else {
            // A rare form needs an unlikely source sequence. Allow low
            // target counts only for a clear duplicate or transposition.
            let mechanical = slip == .doubled || slip == .swapped
            guard n >= 7, unique || mechanical, rarest <= 24, support >= rarest,
                  support >= 4 || (mechanical && best.gain >= 3),
                  best.gain >= slip.evidence.rareGain else { return nil }
            if slip == .doubled, support == rarest, best.gain < 2 { return nil }
            if slip == .extra, best.index < 3 || best.index >= n - 3 { return nil }
            if slip == .missing, best.index >= n - 2, best.gain < 2 { return nil }
        }
        return best.word
    }
}
