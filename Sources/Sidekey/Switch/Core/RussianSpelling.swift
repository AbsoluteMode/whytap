import Foundation

extension SpellingWordForms {
    /// Many ordinary inflections are absent from the frequency table.
    /// Before Return, accept one only for a long word with an unlikely
    /// sequence, a well-attested result and no competing reading. Short
    /// fragments can too easily be names missing from both dictionaries.
    func confirmsFinalWord(_ target: String, for word: String, model: LayoutLanguageModel) -> Bool {
        guard word.count >= 10, word.suffix(2) == target.suffix(2), canSuggest(target),
              model.rarestSequenceCount(in: word) <= 3, model.rarestSequenceCount(in: target) >= 40,
              model.spelling(target) - model.spelling(word) >= 2.5 else { return false }
        var found = false
        var ambiguous = false
        candidates(for: word, includeProtected: true) { candidate, _, _ in
            if candidate == target { found = true } else { ambiguous = true }
        }
        return found && !ambiguous
    }

    /// «Самоосознание» is a compound of «само» and «осознание».
    /// Removing one of those vowels would change the meaning.
    func hasCompoundBoundary(_ word: String, shortened: String) -> Bool {
        for prefix in ["само", "авто", "радио", "видео", "аудио", "микро", "макро", "псевдо"]
        where word.hasPrefix(prefix + "о") {
            let rest = String(word.dropFirst(prefix.count))
            if prefix.dropLast() + rest == shortened, contains(rest) { return true }
        }
        return false
    }

    /// A short typo can be too ambiguous to fix, yet more likely than
    /// an unknown Latin reading. Б and Ю double as punctuation keys.
    func plausibleShortTypo(_ word: String, plain: Bool, model: LayoutLanguageModel) -> Bool {
        let length = word.count
        let sharedKey = word.last == "б" || word.last == "ю"
        guard (plain && length == 4) || (sharedKey && (4...6).contains(length)),
              word.allSatisfy(\.isLowercase) else { return false }
        var plausible = false
        candidates(for: word, includeProtected: true) { candidate, _, _ in
            if (length == 4 || candidate.last == word.last), model.knows(candidate) { plausible = true }
        }
        // Inflections are too ambiguous to replace. Still recognize an
        // adjacent key at the end of an otherwise familiar word.
        guard length == 4, !plausible, let last = word.last else { return plausible }
        return "абвгдежзийклмнопрстуфхцчшщъыьэюя".contains { letter in
            Self.adjacent(last, letter) && model.knows(String(word.dropLast()) + String(letter))
        }
    }

    /// A missing first letter can look like an interior substitution.
    /// A missing ending can leave several equally plausible cases. Only
    /// resolve the first when the frequency evidence is decisive.
    func disambiguate(_ candidate: String, for word: String, model: LayoutLanguageModel) -> String? {
        if candidate.count == word.count, candidate.sorted() == word.sorted() { return candidate }
        let score = model.words[candidate] ?? -6.65
        var best = -Float.infinity
        var second = -Float.infinity
        var prefixed: String?
        completions(of: word) { alternative, initial in
            guard alternative != candidate, let frequency = model.words[alternative] else { return }
            if frequency > best {
                second = best
                best = frequency
                prefixed = initial ? alternative : nil
            } else {
                second = max(second, frequency)
            }
        }
        if let prefixed, word.count >= 6, best >= -4.5, best - max(score, second) >= 1,
           model.spelling(prefixed) - model.spelling(word) >= 0.5 { return prefixed }
        return best >= score - 0.65 ? nil : candidate
    }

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

    /// People repeat these spellings, so nothing about the letters looks
    /// odd: «интелекта», «ветеренарию», «князями». Letter statistics cannot
    /// expose them. Accept one regular kind of mistake, a form both
    /// dictionaries know and no clearly more frequent reading.
    // WHY: docs/decisions/2026-12-27-type-helper-measured-rules.md
    func habitualRepair(_ word: String, model: LayoutLanguageModel) -> String? {
        guard word.count >= 6, let modern = model.modernForms, !modern.contains(word) else { return nil }
        let letters = Array(word)
        let typedIsLong = letters.count >= 10
        var best: (word: String, frequency: Float)?
        var others = -Float.infinity
        var ambiguous = false
        candidates(for: word) { candidate, change, i in
            let frequency = model.words[candidate] ?? -6.65
            let fixed = Array(candidate)
            // A vowel or a soft sign also separates real words outside the
            // dictionaries («степлер»). Short ones need a familiar result.
            let subtle = change == .substitute || (change == .missing && fixed[i] == "ь")
            guard modern.canSuggest(candidate), !subtle || typedIsLong || frequency >= -5.9,
                  Self.isHabitual(change, at: i, in: letters, candidate: fixed) else {
                others = max(others, frequency)
                return
            }
            if best != nil { ambiguous = true }
            best = (candidate, frequency)
        }
        guard let best, !ambiguous, others - best.frequency < 1 else { return nil }
        return best.word
    }

    private static func isHabitual(_ change: Change, at i: Int, in typed: [Character], candidate: [Character]) -> Bool {
        let vowels = "аеёиоуыэюя"
        switch change {
        case .missing:
            let added = candidate[i]
            // One letter of a double consonant, but not next to another
            // consonant pair or at the very end.
            if i < typed.count, added == typed[i], !vowels.contains(added), !"йьъ".contains(added) { return i + 1 < typed.count }
            guard i > 0, i < typed.count else { return false }
            // A silent consonant («поверхносные») and a soft sign
            // before an iotated vowel («князями»).
            if "тд".contains(added), "сз".contains(typed[i - 1]), "нл".contains(typed[i]) { return true }
            return added == "ь" && !vowels.contains(typed[i - 1]) && "яюеёи".contains(typed[i])
        case .substitute:
            guard i > 0, i + 1 < typed.count else { return false }
            switch String([typed[i], candidate[i]]) {
            case "ао", "оа", "еи", "ие": return i + 2 < typed.count
            case "шщ": return "уюая".contains(typed[i - 1])
            default: return false
            }
        case .extra:
            // «Тысячь» follows «ночь». A genitive plural takes no soft sign.
            return i == typed.count - 1 && typed[i] == "ь" && "чщшжц".contains(typed[i - 1])
        case .swap: return false
        }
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
        let short = letters.count == 4
        var possibleName = false
        candidates(for: word, includeProtected: short) { candidate, change, index in
            if short, !canSuggest(candidate) {
                if model.knows(candidate) { possibleName = true }
                return
            }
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
        guard !possibleName, let best, best.score - runner >= (letters.count < 7 ? 1.8 : 1.55) else { return nil }
        if short, best.slip == .neighbor, best.frequency < -3.5, best.score - runner < 2.4 { return nil }
        return validated(best, unique: !runner.isFinite, typed: word, letters: letters, capitalized: capitalized,
                         rarest: rarest, support: model.rarestSequenceCount(in: best.word))
    }

    private func validated(_ best: Candidate, unique: Bool, typed word: String, letters: [Character],
                           capitalized: Bool, rarest: Float, support: Float) -> String? {
        let n = letters.count
        let slip = best.slip
        // Short fragments often stand for names or abbreviations. Only
        // restore a common word from a very unlikely sequence of keys.
        if n == 4 {
            if slip == .swapped {
                guard best.frequency >= -4.6, support >= 4, best.gain >= 2 else { return nil }
                return best.word
            }
            guard slip == .missing || (slip == .neighbor && (unique || best.gain >= 4)), best.frequency >= -4.4,
                  support >= 5, best.gain >= 2, best.index > 0 else { return nil }
            return best.word
        }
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
            // Rare place names and surnames can differ by a single vowel.
            if best.frequency < -6, best.slip != .swapped,
               ["ский", "ская", "ское", "ского", "ской", "скому", "ском", "ским"].contains(where: word.hasSuffix) {
                return nil
            }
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
            if n < 7, slip == .neighbor {
                guard rarest <= 3, support > 0 else { return nil }
                // An interior slip in «стптью» can leave «стать.» as a
                // competing reading. Require stronger spelling evidence
                // to recover a less frequent six-letter form.
                if best.frequency < -4.6 {
                    guard n == 6, rarest == 0, support >= 5, best.gain >= 2 else { return nil }
                }
            }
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
            if (slip == .other || slip == .extra || slip == .stray), best.frequency < -6,
               best.gain < 2.5 || support < 7 { return nil }
            if slip == .doubled, support == rarest, best.gain < 2 { return nil }
            if slip == .extra, best.index < 3 || best.index >= n - 3 { return nil }
            if slip == .missing, best.index >= n - 2, best.gain < 2 { return nil }
        }
        return best.word
    }
}
