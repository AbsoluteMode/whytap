import Foundation

/// A read-only, two-hidden-layer classifier for a bounded list of spellings.
/// Each list includes keeping the input. No text, tokenizer or system spell
/// service is needed by the network.
/// WHY: docs/decisions/2026-12-27-type-helper-measured-rules.md
struct SpellingRanker: Sendable {
    static let width = 44
    private static let hidden = 48
    private static let parameterCount = width * 2 + (width + 1) * hidden + (hidden + 1) * hidden + hidden + 1

    private let parameters: [Float]

    init?(_ data: Data, script: LayoutScript) {
        guard data.count == 8 + 4 * Self.parameterCount,
              data.starts(with: (script == .latin ? "WRE1" : "WRR1").utf8) else { return nil }
        let checksum = data.dropFirst(8).reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        let values: [Float]? = data.withUnsafeBytes { bytes in
            func bits(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            guard checksum == bits(4) else { return nil }
            return stride(from: 8, to: bytes.count, by: 4).map { Float(bitPattern: bits($0)) }
        }
        guard let values, values.allSatisfy({ abs($0) < 1_000 }),
              values[Self.width..<(2 * Self.width)].allSatisfy({ $0 >= 0.0001 }) else { return nil }
        parameters = values
    }

    // Output-major matrices, each followed by its bias vector. Operate on
    // the same 44 inputs in training and at a word boundary.
    func score(_ row: [Float]) -> Float {
        let n = Self.width, h = Self.hidden
        var input = row
        for i in 0..<n {
            input[i] = min(6, max(-6, (row[i] - parameters[i]) / parameters[n + i]))
        }
        var offset = n * 2
        func layer(_ x: [Float]) -> [Float] {
            let bias = offset + h * x.count
            var output = [Float]()
            output.reserveCapacity(h)
            for i in 0..<h {
                var sum = parameters[bias + i]
                for j in x.indices { sum += x[j] * parameters[offset + j] }
                output.append(tanh(sum))
                offset += x.count
            }
            offset += h
            return output
        }
        let first = layer(input)
        let second = layer(first)
        var result = parameters[offset + h]
        for j in 0..<h { result += second[j] * parameters[offset + j] }
        return result
    }

    private func prediction(_ choices: [SpellingChoices.Choice]) -> (word: String, confidence: Float)? {
        let logits = choices.map { score($0.features) }
        guard let winner = logits.indices.max(by: { logits[$0] < logits[$1] }), winner != 0 else { return nil }
        return (choices[winner].word, 1 / logits.reduce(Float.zero) { $0 + exp($1 - logits[winner]) })
    }

    /// Both fragments occur in informal text. They can be "this"/"that"
    /// with a missing final letter, or "the" with a vowel slip. Wait for
    /// the following noun before expanding a pronoun.
    func article(_ typed: String, model: LayoutLanguageModel, left: String?, right: String?,
                 ending: Bool, submitting: Bool, proposed: PhraseSpelling.Decision) -> PhraseSpelling.Decision {
        guard model.script == .latin, typed == "thi" || typed == "tha",
              !model.protectsInput(typed), model.modernForms?.contains(typed) != true else { return proposed }
        guard let right else { return ending ? proposed : .ambiguous }
        guard let index = model.spellingContext, let left = left?.lowercased() else { return proposed }
        let article = index.pair("the", right)
        let pronoun = typed == "thi" ? "this" : "that"
        // “Is this true?” can end here. “Is the true …” needs another word.
        if article.ending == 0, index.triple(left, pronoun, right).ending >= 3 { return .replace(pronoun) }
        guard article.observed, !ending || article.ending > 0 else { return proposed }
        let choices = SpellingChoices.make(typed, model: model, earlier: nil, left: left, right: right)
        guard let best = prediction(choices), best.word == "the", best.confidence >= 0.91 else { return proposed }
        if submitting, best.confidence < 0.99 {
            guard index.triple(left, "the", right).corroborated,
                  !index.triple(left, pronoun, right).observed else { return .ambiguous }
        }
        return .replace("the")
    }

    func correction(_ typed: String, model: LayoutLanguageModel, earlier: String? = nil,
                    left: String?, right: String? = nil, ending: Bool, submitting: Bool) -> String? {
        let n = typed.count
        // The corpus contains typos such as "avaiable". Reconsider a rare
        // English entry at a space only if a letter sequence has little support.
        let frequency = model.words[typed]
        if let frequency {
            guard model.script == .latin, n >= 6, frequency <= -5.5,
                  right == nil, !submitting, model.rarestSequenceCount(in: typed) <= 5 else { return nil }
        }
        guard (3...16).contains(n), typed.unicodeScalars.allSatisfy({ scalar in
            model.script == .latin ? (97...122).contains(scalar.value)
                : (0x430...0x44f).contains(scalar.value) || scalar == "ё"
        }),
              !model.protectsInput(typed),
              !LayoutSpelling.isCommonSlip(typed),
              n >= 5 || left != nil || right != nil,
              !submitting || n >= 5,
              model.modernForms?.contains(typed) != true, model.russianForms?.contains(typed) != true,
              model.russianForms?.hasCompetingInfinitive(typed) != true else { return nil }
        let letters = Array(typed)
        guard !letters.indices.dropFirst(2).contains(where: {
            letters[$0] == letters[$0 - 1] && letters[$0] == letters[$0 - 2]
        }) else { return nil }
        let lowerLeft = left?.lowercased()
        let choices = SpellingChoices.make(typed, model: model, earlier: earlier?.lowercased(),
                                            left: lowerLeft, right: right)
        guard let (best, confidence) = prediction(choices) else { return nil }
        if let frequency {
            // Require a single omission and a 100-fold frequency advantage.
            // Deleting a letter could turn "ipython" or "jscript" into another tool.
            guard choices.count == 2, confidence >= 0.9, best.count == n + 1,
                  (model.words[best] ?? -.infinity) - frequency >= 2,
                  best.first == typed.first, best.last == typed.last else { return nil }
            return best
        }
        func attested(_ a: String, _ b: String) -> Bool {
            model.pairCount(a, b) >= 4 || model.spellingContext?.pair(a, b).observed == true
        }
        let supported = right.map { attested(best, $0) } ?? lowerLeft.map { attested($0, best) } ?? false
        // A common one-letter neighbour alone can support many competing
        // verbs. A familiar-looking spelling can also be a name or term.
        if choices.count > 2, confidence < 0.985,
           right?.count == 1 || model.rarestSequenceCount(in: typed) >= 30 { return nil }
        let threshold: Float
        if submitting { threshold = supported ? 0.99 : 0.995 }
        else if n == 3 { threshold = supported && (right != nil || ending) ? 0.93 : 0.985 }
        else if n == 4 { threshold = supported ? 0.9 : 0.965 }
        else if supported { threshold = 0.88 }
        else if model.rarestSequenceCount(in: typed) >= 5 { threshold = 0.94 }
        else if n == 5, choices.count > 2, left == nil { threshold = 0.98 }
        else { threshold = 0.91 }
        guard confidence >= threshold, right == nil || supported,
              n > 3 || (best != lowerLeft && best != right) else { return nil }
        if let forms = model.russianForms {
            if n >= 4, forms.contains(best), !forms.canSuggest(best) { return nil }
            // A missing consonant before ся can change who did something.
            // Don't turn «мы скоро вернеся» into «мы скоро вернется».
            if typed.hasSuffix("ся"), best.count > n, best.hasSuffix("ся"),
               choices.dropFirst().contains(where: { $0.word != best && $0.word.hasSuffix("ся")
                   && $0.word.count == best.count && $0.word.dropLast(3) == best.dropLast(3) }) { return nil }
            // A shortened spelling can lose a diminutive or feminine suffix.
            if best.count < n, typed.suffix(1) == best.suffix(1), typed.dropLast(2) == best.dropLast(),
               letters[n - 2] != letters[n - 1], letters[n - 2] != letters[n - 3],
               model.rarestSequenceCount(in: typed) >= 3 || "кн".contains(letters[n - 2]) { return nil }
            if best == typed + "ь" || forms.hasCompoundBoundary(typed, shortened: best) { return nil }
        } else if typed.contains("z"), typed.replacingOccurrences(of: "z", with: "s") == best {
            return nil
        }
        return best
    }
}
