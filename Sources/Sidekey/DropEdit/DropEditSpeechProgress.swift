/// Compare cumulative recognizer snapshots before applying another voice edit.
enum DropEditSpeechProgress: Equatable {
    case unchanged
    case continuation(String)
    case revised

    private static let sentenceMarks: Set<Character> = [".", ",", "!", "?", "…", ":", ";", "。", "，", "！", "？"]

    /// A sentence followed by more speech can settle before the entire
    /// transcript. Require a word boundary so "3.14" stays a single token.
    static func completedPrefix(in text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace)
        let ends: Set<Character> = [".", "!", "?", "。", "！", "？"]
        guard let last = words.dropLast().last(where: { word in
            guard let end = word.last, ends.contains(end) else { return false }
            return word.contains(where: { $0.isLetter || $0.isNumber })
        }) else { return nil }
        return String(text[..<last.endIndex])
    }

    /// On-device previews eventually lose the beginning of the take. Keep
    /// the prefix only if a unique run of whole words proves the join. The
    /// new window may start halfway through its first word. Never guess by
    /// appending a window that could repeat an already executed command.
    static func joined(_ shown: String, window: String) -> String? {
        let old = shown.split(whereSeparator: \.isWhitespace)
        let new = window.split(whereSeparator: \.isWhitespace)
        guard old.count >= 3, new.count >= 3 else { return nil }
        func key(_ word: Substring) -> String {
            var word = word
            while let last = word.last, sentenceMarks.contains(last) { word.removeLast() }
            return word.lowercased()
        }
        let anchor = old.suffix(3).map(key)
        let matches = (0...(new.count - 3)).filter { index in
            new[index..<(index + 3)].map(key) == anchor
        }
        guard matches.count == 1, let start = matches.first else { return nil }
        let end = start + 3
        guard end <= old.count + 1 else { return nil }
        let overlap = min(end, old.count)
        guard zip(old.suffix(overlap - 1), new[1..<end].suffix(overlap - 1)).allSatisfy({
            key($0) == key($1)
        }) else { return nil }
        guard end < new.count else { return shown }
        return shown + " " + window[new[end].startIndex...]
    }

    /// Longest whole-word suffix that is also the start of the addition.
    /// Prefix links keep repeated words linear within the Edit size limit.
    static func overlap(previous: [String], addition: [String]) -> ArraySlice<String> {
        let count = min(previous.count, addition.count)
        guard count > 0 else { return addition.prefix(0) }
        var links = [Int](repeating: 0, count: count)
        func advance(_ length: Int, with word: String) -> Int {
            var matched = length
            while matched > 0 && addition[matched] != word { matched = links[matched - 1] }
            return matched + (addition[matched] == word ? 1 : 0)
        }
        for index in 1..<count { links[index] = advance(links[index - 1], with: addition[index]) }
        var matched = 0
        for word in previous.suffix(count) { matched = advance(matched, with: word) }
        return addition.prefix(matched)
    }

    /// History only. A recognizer may re-punctuate an earlier sentence
    /// before adding the next one. This boundary never authorizes a write.
    static func historyRemainder(applied: String, current: String) -> String? {
        let old = applied.split(whereSeparator: \.isWhitespace)
        let words = current.split(whereSeparator: \.isWhitespace)
        guard !old.isEmpty, words.count > old.count,
              let end = words[old.count - 1].last, ".!?。！？".contains(end),
              let last = words.last else { return nil }
        func plainWord(_ token: Substring) -> Substring? {
            let stem = token.last.map(sentenceMarks.contains) == true ? token.dropLast() : token
            guard !stem.isEmpty, stem.allSatisfy(\.isLetter) else { return nil }
            return stem
        }
        for (before, after) in zip(old, words) where before.lowercased() != after.lowercased() {
            guard let a = plainWord(before), let b = plainWord(after),
                  a.lowercased() == b.lowercased() else { return nil }
        }
        let next = words[old.count]
        guard !next.allSatisfy(sentenceMarks.contains) else { return nil }
        return String(current[next.startIndex..<last.endIndex])
    }

    static func delta(applied: String, current: String) -> DropEditSpeechProgress {
        guard current != applied else { return .unchanged }
        let words = current.split(whereSeparator: \.isWhitespace)
        guard let last = words.last else { return .unchanged }

        var prefix = applied[...]
        while let end = prefix.last, end.isWhitespace || sentenceMarks.contains(end) {
            prefix.removeLast()
        }
        let previous = prefix.split(whereSeparator: \.isWhitespace)
        guard let finalWord = previous.last else { return .continuation(current) }

        // Only the punctuation at the join can change. Matching whole words
        // keeps a recognizer correction such as "3" → "3.14" out of the suffix.
        guard words.count >= previous.count else { return .revised }
        for (old, new) in zip(previous.dropLast(), words) {
            guard old.lowercased() == new.lowercased() else { return .revised }
        }
        var boundary = words[previous.count - 1]
        while let end = boundary.last, sentenceMarks.contains(end) {
            boundary.removeLast()
        }
        guard finalWord.lowercased() == boundary.lowercased() else { return .revised }

        // Some providers separate punctuation with spaces. Slice the original
        // snapshot so casing, internal whitespace and literal symbols survive.
        let tail = words.dropFirst(previous.count).drop { $0.allSatisfy(sentenceMarks.contains) }
        guard let next = tail.first else { return .unchanged }
        return .continuation(String(current[next.startIndex..<last.endIndex]))
    }
}
