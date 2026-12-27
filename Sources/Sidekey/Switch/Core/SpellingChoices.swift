import Foundation

/// The offline trainer and the keyboard use this exact candidate order and
/// feature extraction. All counts come from the packaged spelling resources.
enum SpellingChoices {
    struct Choice {
        let word: String
        let features: [Float]
    }

    // The modern graphs start at three letters in English and four in
    // Russian. Let shorter, common words compete for a stray key too.
    private static let english = [
        "am", "an", "as", "at", "be", "by", "do", "go", "he", "if", "in", "is", "it",
        "me", "my", "no", "of", "on", "or", "so", "to", "up", "us", "we"
    ]
    private static let russian = [
        "бы", "вы", "да", "до", "за", "из", "их", "ли", "мы", "на", "не", "но", "он",
        "от", "по", "то", "ты", "уж", "без", "был", "вам", "вас", "вот", "все", "всё",
        "где", "для", "дня", "его", "ему", "ещё", "или", "как", "кто", "мне", "мой", "моя",
        "над", "нам", "нас", "наш", "нет", "она", "они", "под", "при", "про", "раз", "сам",
        "так", "там", "тем", "тот", "тут", "уже", "чем", "что", "это"
    ]

    private static func matchesShortWord(_ typed: [Character], _ candidate: [Character]) -> Bool {
        guard typed.count == candidate.count || typed.count == candidate.count + 1 else { return false }
        var i = 0
        while i < candidate.count, typed[i] == candidate[i] { i += 1 }
        if typed.count == candidate.count + 1 { return typed[(i + 1)...].elementsEqual(candidate[i...]) }
        guard i < candidate.count else { return false }
        if typed[(i + 1)...].elementsEqual(candidate[(i + 1)...]) { return true }
        return i + 1 < candidate.count && typed[i] == candidate[i + 1] && typed[i + 1] == candidate[i]
            && typed[(i + 2)...].elementsEqual(candidate[(i + 2)...])
    }

    private static func candidates(_ word: String, model: LayoutLanguageModel) -> [String] {
        guard let graph = model.modernForms else { return [] }
        var seen = Set<String>()
        func add(_ candidate: String) {
            guard candidate != word, model.knows(candidate), !model.protectsInput(candidate) else { return }
            seen.insert(candidate)
        }
        graph.candidates(for: word, includeLastKey: true) { candidate, _, _ in add(candidate) }
        graph.completions(of: word) { candidate, _ in add(candidate) }
        let suffix = String(word.dropFirst())
        if graph.canSuggest(suffix) { add(suffix) }
        let n = word.count
        if n <= (model.script == .latin ? 3 : 4) {
            let letters = Array(word)
            for candidate in model.script == .latin ? english : russian where candidate.count >= n - 1 {
                if matchesShortWord(letters, Array(candidate)) { add(candidate) }
            }
        }
        return seen.sorted {
            let a = model.words[$0] ?? -.infinity, b = model.words[$1] ?? -.infinity
            return a == b ? $0 < $1 : a > b
        }
    }

    /// Locate the changed span after the common prefix and suffix.
    private static func edit(_ a: [Character], _ b: [Character]) -> [Float] {
        var f = [Float](repeating: 0, count: 14)
        let n = a.count, m = b.count
        var i = 0
        while i < min(n, m), a[i] == b[i] { i += 1 }
        var j = 0
        while j < min(n, m) - i, a[n - 1 - j] == b[m - 1 - j] { j += 1 }
        let vowels = "aeiouyаеёиоуыэюя"
        f[0] = i == 0 ? 1 : 0
        f[1] = j == 0 ? 1 : 0
        f[2] = Float(i) / Float(n)
        f[3] = Float(j) / Float(n)
        if n < m {
            f[5] = 1
            if (i > 0 && b[i - 1] == b[i]) || (i + 1 < m && b[i + 1] == b[i]) { f[6] = 1 }
            if vowels.contains(b[i]) || b[i] == "ь" { f[13] = 1 }
        } else if n > m {
            f[7] = 1
            for k in [i - 1, i + 1] where a.indices.contains(k) {
                if a[k] == a[i] { f[8] = 1 }
                else if SpellingWordForms.adjacent(a[k], a[i]) { f[9] = 1 }
            }
        } else if n - i - j == 1 {
            f[10] = 1
            if SpellingWordForms.adjacent(a[i], b[i]) { f[11] = 1 }
            if vowels.contains(a[i]) && vowels.contains(b[i]) { f[13] = 1 }
        } else {
            f[4] = 1
            if SpellingWordForms.adjacent(a[i], a[i + 1]) { f[12] = 1 }
        }
        return f
    }

    private struct Context {
        let model: LayoutLanguageModel
        let index: SpellingContext
        let total: Float

        func count(_ w: String) -> Float {
            guard let frequency = model.words[w] else { return 0 }
            return pow(10, frequency) * total
        }

        func pair(_ a: String, _ b: String) -> Float {
            let observed = index.pair(a, b)
            return max(Float(model.pairCount(a, b)), observed.observed ? exp2(observed.strength) : 0)
        }

        /// Interpolate a unigram with the two observed histories. The
        /// strength is an approximate log2 line count from SpellingContext.
        func evidence(_ a: String?, _ b: String?, _ c: String) -> [Float] {
            var p = (count(c) + 0.5) / total
            var two: Float = 0, three: Float = 0
            if let b, model.knows(b) {
                two = pair(b, c)
                p = (max(two - 0.7, 0) + 40 * p) / (count(b) + 41)
                if let a, model.knows(a) {
                    let triple = index.triple(a, b, c)
                    if triple.observed { three = exp2(triple.strength) }
                    p = (max(three - 0.6, 0) + 8 * p) / (pair(a, b) + 9)
                }
            }
            return [log10(p), log10(two + 1), log10(three + 1)]
        }
    }

    static func make(_ word: String, model: LayoutLanguageModel, earlier: String?,
                     left: String?, right: String?) -> [Choice] {
        guard let index = model.spellingContext, (3...16).contains(word.count) else { return [] }
        let alternatives = candidates(word, model: model).prefix(14)
        guard !alternatives.isEmpty else { return [] }
        let context = Context(model: model, index: index, total: Float(model.totalTokens))
        let letters = Array(word)
        let known = model.knows(word)
        let dictionary = model.modernForms?.contains(word) == true || model.russianForms?.contains(word) == true
        let base = log10(context.count(word) + 1)
        let spelling = model.spelling(word)
        let support = log10(model.rarestSequenceCount(in: word) + 1)
        var choices = [(word: String, features: [Float], likelihood: Float, frequency: Float)]()
        var best = -Float.infinity
        for candidate in [word] + alternatives {
            let keep = candidate == word
            let strength = keep ? support : log10(model.rarestSequenceCount(in: candidate) + 1)
            let score = keep ? spelling : model.spelling(candidate)
            let frequency = log10(context.count(candidate) + 1)
            // 11 input and dictionary signals, then 14 keyboard-edit signals.
            var f: [Float] = [keep ? 1 : 0, Float(letters.count) / 10, known ? 1 : 0,
                              dictionary ? 1 : 0, base, support, spelling, score - spelling,
                              strength - support, Float(1 + alternatives.count) / 20, letters.count >= 4 ? 1 : 0]
            f += keep ? [Float](repeating: 0, count: 14) : edit(letters, Array(candidate))
            let first = context.evidence(earlier, left, candidate)
            let next = right.map { context.evidence(left, candidate, $0) } ?? [0, 0, 0]
            let sum = first[0] + next[0]
            // 16 features for the candidate and the available word histories.
            f += [frequency, model.knows(candidate) ? 0 : 1,
                  model.modernForms?.canSuggest(candidate) == true ? 1 : 0,
                  model.russianForms?.canSuggest(candidate) == true ? 1 : 0,
                  sum, right == nil ? 1 : 0, right == nil ? 0 : 1]
            f += first + next
            f += [strength, score, Float(candidate.count) / 10]
            best = max(best, sum)
            choices.append((candidate, f, sum, frequency))
        }
        // Three relative scores across the complete set, including "keep".
        let original = choices[0].likelihood
        return choices.map { word, f, sum, frequency in
            Choice(word: word, features: f + [sum - best, sum - original, frequency - base])
        }
    }
}
