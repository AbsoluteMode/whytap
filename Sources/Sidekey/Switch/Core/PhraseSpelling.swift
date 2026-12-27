import Foundation

/// A bounded comparison of spelling candidates in the words already typed.
/// A right neighbour means we're revisiting the previous token, never predicting
/// a word that the person hasn't typed yet.
// WHY: docs/decisions/2026-12-27-type-helper-context.md
enum PhraseSpelling {
    private typealias Evidence = SpellingContext.Evidence
    private typealias Change = SpellingWordForms.Change

    enum Decision: Equatable {
        case noEvidence, ambiguous, replace(String)
    }

    private struct Choice {
        let word: String
        let score: Float
        let continuation: Float?

        var isArticle: Bool { word == "the" || word == "an" }
    }

    // Two-letter fragments are also abbreviations, weekdays and units.
    // Restrict their possible expansions to frequent grammatical words.
    // The Russian forms graph starts at four letters.
    private static let shortCompletions: [String: [(String, Int)]] = {
        var byFragment: [String: [(String, Int)]] = [:]
        for word in ["you", "the", "for", "are", "and", "can", "how", "was", "has", "his", "her", "our", "not",
                     "это", "мне", "мой", "моя", "его", "ему", "уже", "она", "они", "наш", "ваш", "кто", "где"] {
            for i in 1...2 {
                var letters = Array(word)
                letters.remove(at: i)
                byFragment[String(letters), default: []].append((word, i))
            }
        }
        return byFragment
    }()
    private static let functionWords: Set<String> = [
        "am", "an", "as", "at", "be", "by", "do", "he", "if", "in", "is", "it", "me", "my",
        "of", "on", "or", "so", "to", "us", "we"
    ]

    private struct Signals {
        let pair: Evidence
        let triple: Evidence
        let prefix: Evidence

        var observed: Bool { pair.observed || triple.observed }
        // Some conversational pairs occur in only one corpus. Require
        // agreement on both sides of a fragment in that case.
        var bothSides: Bool {
            prefix.strength >= 6 && pair.strength >= 6
                && (triple.observed || pair.ending >= 4)
        }
        var strong: Bool { triple.corroborated || (pair.corroborated && pair.strength >= 6) || bothSides }

        // A common phrase can have many endings but almost never occur
        // there relative to its overall frequency ("what is the").
        var terminalBonus: Float {
            let span = triple.ending > 0 ? triple : pair
            guard span.ending > 0 else { return 0 }
            return min(7, max(0, 10 + span.ending - span.strength))
        }

        func rank(_ word: String, frequency: Float, cost: Float, follows: Bool, ending: Bool) -> Choice {
            // Strengths are log2 counts. Word frequency is a weaker log10
            // prior. Discount a common word when testing its continuation.
            var score = max(pair.strength, triple.strength + 2) - cost
            if pair.corroborated { score += 1 }
            if triple.observed { score += triple.corroborated ? 3 : 1.5 }
            if ending { score += terminalBonus }
            score += follows ? -frequency : 0.25 * frequency

            // If all readings have a prefix and a triple, compare how
            // often that prefix continues with the observed next word.
            // Otherwise "is the" can overwhelm "is this" in "is ths true".
            var continuation: Float?
            if follows, triple.observed, prefix.observed {
                continuation = triple.strength - prefix.strength - cost
                    + (triple.corroborated ? 0.75 : 0) + (ending ? min(4, triple.ending) : 0)
            }
            return Choice(word: word, score: score, continuation: continuation)
        }
    }

    private struct Window {
        let index: SpellingContext
        let earlier: String?
        let left: String?
        let right: String?
        let ending: Bool
        let submitting: Bool

        func signals(_ word: String) -> Signals {
            func observedPair(_ a: String, _ b: String) -> Evidence {
                let plain = index.pair(a, b)
                return plain.observed ? plain : index.pair(a, b, comma: true)
            }
            if let right {
                return Signals(pair: observedPair(word, right),
                               triple: left.map { index.triple($0, word, right) } ?? .none,
                               prefix: left.map { observedPair($0, word) } ?? .none)
            }
            return Signals(pair: left.map { observedPair($0, word) } ?? .none,
                           triple: earlier.flatMap { a in left.map { index.triple(a, $0, word) } } ?? .none,
                           prefix: .none)
        }
    }

    private struct Fragment {
        let letters: [Character]
        let english: Bool
        let capitalized: Bool
        let frequency: Float
        let known: Bool
        let knownName: Bool

        func editCost(_ candidate: String, frequency f: Float, change: Change, position: Int,
                      signals: Signals, submitting: Bool) -> Float? {
            let n = letters.count
            let pair = signals.pair, triple = signals.triple, prefix = signals.prefix
            let strong = signals.strong
            let supported = strong || triple.strength >= 4 || (pair.corroborated && pair.strength >= 5)
                || (triple.observed && prefix.corroborated && pair.corroborated)
                || (!english && n == 3 && pair.corroborated && pair.ending >= 3 && !frequency.isFinite)
            if known {
                guard change == .missing, f - frequency >= 2, prefix.corroborated,
                      pair.corroborated || (!english && signals.bothSides),
                      pair.strength >= 6, prefix.strength >= 7 else { return nil }
                if knownName {
                    guard position < n, candidate[candidate.index(candidate.startIndex, offsetBy: position)] == letters[position],
                          triple.corroborated, triple.strength >= 8 else { return nil }
                } else {
                    // A rare dictionary entry may be a missing final
                    // letter ("we nee to", "я очен рад").
                    guard position == n, f >= -3.2,
                          triple.strength >= (triple.corroborated || signals.bothSides ? 4.5 : 6),
                          english ? triple.corroborated : candidate.hasSuffix("ь") else { return nil }
                }
            }
            if n == 2 {
                guard f >= -3.5, pair.corroborated else { return nil }
                if frequency >= -5.45 && english {
                    guard triple.corroborated, triple.strength >= 5, f - frequency >= 1.75 else { return nil }
                } else {
                    guard pair.strength >= (english ? 9 : 5.5) || triple.corroborated else { return nil }
                }
            } else if n == 3 {
                guard f >= -4.2, supported, f - frequency >= 1.75 else { return nil }
                if frequency >= -5.45 && !knownName {
                    guard change == .missing, position == n, strong else { return nil }
                }
            } else {
                guard supported || (pair.strength >= 6 && f >= -4)
                        || (pair.corroborated && position == 0 && change == .missing && n >= 5 && f >= -4)
                else { return nil }
            }
            if capitalized && (!strong || f < -4.2) { return nil }
            if submitting && !(strong || (triple.observed && max(pair.ending, triple.ending) >= 4) || (supported && f >= -4.6 && n >= 5)) {
                return nil
            }
            switch change {
            case .swap: return 0
            case .missing:
                // Adding an initial or a different ending can turn a name
                // into a common word. Require independent support.
                if position == 0 || position == n {
                    guard pair.corroborated || triple.corroborated || signals.bothSides else { return nil }
                }
                return 0.25
            case .extra:
                let doubled = position > 0 && letters[position] == letters[position - 1]
                guard doubled || (strong && (triple.observed || pair.strength >= 11)) else { return nil }
                return doubled ? 0.25 : 1
            case .substitute:
                let key = candidate[candidate.index(candidate.startIndex, offsetBy: position)]
                guard SpellingWordForms.adjacent(letters[position], key),
                      position > 0 || (n >= 5 && !capitalized),
                      position != n - 1 || !["б", "ю"].contains(letters[position]) else { return nil }
                return 2.5
            }
        }
    }

    private static func candidates(for lower: String, source: Fragment, graph: SpellingWordForms,
                                   visit consider: (String, Change, Int) -> Void) {
        let letters = source.letters
        let n = letters.count
        if n == 2 {
            for (word, position) in Self.shortCompletions[lower] ?? [] { consider(word, .missing, position) }
        } else {
            graph.candidates(for: lower, includeLastKey: true, visit: consider)
            graph.completions(of: lower) { word, initial in consider(word, .missing, initial ? 0 : n) }
        }
        // The English word graph begins at three letters. A stray key can
        // turn a two-letter function word into a three-letter nonword.
        if source.english && n == 3 {
            for i in 1..<n {
                var shorter = letters
                shorter.remove(at: i)
                let candidate = String(shorter)
                if functionWords.contains(candidate) { consider(candidate, .extra, i) }
            }
        } else if !source.english && n == 3 && !source.frequency.isFinite {
            // Below the four-letter graph cutoff, try two transpositions
            // and nearby final keys against the independent frequency list.
            for i in 0..<2 where letters[i] != letters[i + 1] {
                var swapped = letters
                swapped.swapAt(i, i + 1)
                consider(String(swapped), .swap, i)
            }
            for key in "абвгдежзийклмнопрстуфхцчшщъыьэюя"
                where SpellingWordForms.adjacent(letters[2], key) && key != letters[2] {
                consider(String(lower.dropLast()) + String(key), .substitute, 2)
            }
        }
    }

    static func assess(_ word: String, model: LayoutLanguageModel,
                       earlier: String? = nil, after left: String?, before right: String? = nil,
                       ending: Bool = false, submitting: Bool = false) -> Decision {
        guard let index = model.spellingContext, let modern = model.modernForms,
              left != nil || right != nil, (2...16).contains(word.count) else { return .noEvidence }
        let english = model.script == .latin
        guard let graph = english ? modern : model.russianForms else { return .noEvidence }
        let lower = word.lowercased()
        let capitalized = word != lower
        let n = lower.count
        guard !model.protectsInput(lower), !LayoutSpelling.isCommonSlip(lower),
              !capitalized || n >= 5,
              word.dropFirst().allSatisfy({ $0.isLowercase || (english && $0 == "'") }) else { return .noEvidence }
        let window = Window(index: index, earlier: earlier?.lowercased(), left: left?.lowercased(),
                            right: right?.lowercased(), ending: ending, submitting: submitting)
        let frequency = model.words[lower] ?? -.infinity
        let known = graph.contains(lower) || (!english && modern.contains(lower))
        let knownName = english && known && !modern.canSuggest(lower)
        if n == 2 {
            guard shortCompletions[lower] != nil, frequency < -4.7 || (english && frequency < -3.1 && left != nil && right != nil) else { return .noEvidence }
        } else if known {
            // Only reconsider an uncommon lowercase spelling inside a
            // complete phrase, with no competing usage on either side.
            guard !capitalized, frequency < (knownName ? -5 : -5.8),
                  let prefix = window.left, right != nil, !index.pair(prefix, lower).observed else { return .noEvidence }
        } else {
            guard frequency < (english ? -5.45 : n == 3 ? -4.6 : -6) else { return .noEvidence }
        }
        let original = window.signals(lower)
        guard !original.observed else { return .noEvidence }
        let letters = Array(lower)
        guard !letters.indices.dropFirst(2).contains(where: {
            letters[$0] == letters[$0 - 1] && letters[$0] == letters[$0 - 2]
        }) else { return .noEvidence }

        func restoreCase(_ result: String) -> String {
            capitalized ? result.prefix(1).uppercased() + result.dropFirst() : result
        }
        if english, !known, let contraction = negativeContraction(lower, in: window) {
            return .replace(restoreCase(contraction))
        }
        guard lower.allSatisfy(\.isLetter) else { return .noEvidence }

        let source = Fragment(letters: letters, english: english, capitalized: capitalized,
                              frequency: frequency, known: known, knownName: knownName)
        var choices: [Choice] = []
        var blocked = false
        var seen = Set<String>()
        candidates(for: lower, source: source, graph: graph) { candidate, change, position in
            guard let f = model.words[candidate], f >= -5.6, !model.protectsInput(candidate),
                  candidate.count < (english ? 3 : 4) || modern.canSuggest(candidate),
                  seen.insert(candidate).inserted else { return }
            let signals = window.signals(candidate)
            guard signals.observed,
                  let cost = source.editCost(candidate, frequency: f, change: change, position: position,
                                             signals: signals, submitting: window.submitting) else { return }
            let choice = signals.rank(candidate, frequency: f, cost: cost,
                                      follows: right != nil, ending: window.ending)
            // Avoid inventing a repeated word or leaving a question
            // ending in an article.
            if n <= 3 && (candidate == window.left || candidate == window.right
                || (choice.isArticle && window.ending
                    && (right == nil || signals.triple.ending == 0))) {
                blocked = true
                return
            }
            choices.append(choice)
        }
        let compareContinuations = choices.allSatisfy { $0.continuation != nil }
        func score(_ choice: Choice) -> Float {
            if compareContinuations, let value = choice.continuation { return value }
            return choice.score
        }
        guard let best = choices.max(by: { score($0) < score($1) }) else {
            return blocked ? .ambiguous : .noEvidence
        }
        // Let the next word disambiguate an article from a pronoun.
        if best.isArticle && right == nil && choices.count > 1 { return .ambiguous }
        let margin: Float = submitting ? 2.5 : 2
        if choices.contains(where: { $0.word != best.word && score(best) - score($0) < margin }) {
            return .ambiguous
        }
        return .replace(restoreCase(best.word))
    }

    /// Only generate errors that preserve the negative letters. A missing
    /// letter is allowed inside the auxiliary only with an explicit n't.
    private static let contractions: [String: String] = {
        var variants: [String: String] = [:]
        var ambiguous = Set<String>()
        for target in ["can't", "won't", "don't", "doesn't", "didn't", "isn't", "aren't", "wasn't", "weren't",
                       "wouldn't", "shouldn't", "couldn't", "haven't", "hasn't", "hadn't", "mustn't"] {
            func add(_ letters: [Character]) {
                let key = String(letters)
                if let old = variants[key], old != target { ambiguous.insert(key) }
                variants[key] = target
            }
            let bare = target.filter { $0 != "'" }
            if bare != "cant" && bare != "wont" { add(Array(bare)) }
            for form in [target, bare] {
                for i in 1..<form.count {
                    var letters = Array(form)
                    letters.swapAt(i - 1, i)
                    if String(letters) != form { add(letters) }
                }
            }
            for i in 1..<(target.count - 3) {
                var letters = Array(target)
                letters.remove(at: i)
                add(letters)
            }
        }
        return variants.filter { !ambiguous.contains($0.key) }
    }()

    private static func negativeContraction(_ word: String, in window: Window) -> String? {
        guard let target = contractions[word] else { return nil }
        let signals = window.signals(target)
        let pair = signals.pair, triple = signals.triple
        if triple.corroborated && triple.strength >= 6 { return target }
        guard pair.corroborated else { return nil }
        if word.contains("'") { return pair.strength >= 6 ? target : nil }
        if pair.strength >= 10 {
            let bare = window.signals(target.filter { $0 != "'" })
            if pair.strength - bare.pair.strength >= 4 { return target }
        }
        return nil
    }
}
