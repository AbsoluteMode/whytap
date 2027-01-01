import Foundation

/// Cuts a learned filler only where speech set it off with pauses, which the
/// provider writes as punctuation: "Завтра, короче, едем", "Слушай, я". The
/// same word inside a sentence ("сделай текст короче", "смотри логи") carries
/// meaning and stays. Punctuation works in every language; a word list does not.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
enum AdaptiveFillerFilter {
    /// What stands on one side of a phrase.
    enum Edge: Equatable {
        case none, clause, sentence

        /// `gap` is the text between the phrase and its neighbour word.
        init(gap: String, atEnd: Bool) {
            if atEnd || gap.contains(where: { ".!?…\n".contains($0) }) { self = .sentence }
            else if gap.contains(where: { ",;:—–".contains($0) }) || gap.contains(" - ") { self = .clause }
            else { self = .none }
        }
    }

    /// Set off on both sides, but not a sentence of its own: "Ага." can be
    /// the whole answer.
    static func isSetOff(_ left: Edge, _ right: Edge) -> Bool {
        left != .none && right != .none && !(left == .sentence && right == .sentence)
    }

    static func edges(of words: Range<Int>, ranges: [NSRange], in text: NSString) -> (Edge, Edge) {
        func gap(_ from: Int, _ to: Int) -> String { text.substring(with: NSRange(location: from, length: to - from)) }
        let left = words.lowerBound == 0
            ? Edge.sentence
            : Edge(gap: gap(NSMaxRange(ranges[words.lowerBound - 1]), ranges[words.lowerBound].location), atEnd: false)
        let last = words.upperBound - 1
        let right = words.upperBound == ranges.count
            ? Edge.sentence
            : Edge(gap: gap(NSMaxRange(ranges[last]), ranges[words.upperBound].location), atEnd: false)
        return (left, right)
    }

    static func apply(_ text: String, removing terms: [String]) -> String {
        let phrases = Set(terms.map { AdaptiveToken.tokenize($0).map(\.key) }.filter { !$0.isEmpty })
        guard !phrases.isEmpty else { return text }
        var result = text
        // One cut at a time: "Ну, короче, я" loses both, each judged on what
        // is left.
        while let next = cutFirst(result, phrases: phrases) { result = next }
        return result
    }

    private static func cutFirst(_ text: String, phrases: Set<[String]>) -> String? {
        let ns = text as NSString
        let ranges = AdaptiveToken.ranges(text)
        let keys = ranges.map { AdaptiveToken.key(ns.substring(with: $0)) }
        let protected = DropReplaceFilter.protectedRanges(in: text)
        let lengths = Set(phrases.map(\.count)).sorted(by: >)
        for start in keys.indices {
            for length in lengths where start + length <= keys.count && phrases.contains(Array(keys[start..<(start + length)])) {
                let end = start + length
                let whole = NSUnionRange(ranges[start], ranges[end - 1])
                let (left, right) = edges(of: start..<end, ranges: ranges, in: ns)
                guard isSetOff(left, right), !protected.contains(where: { NSIntersectionRange($0, whole).length > 0 }) else { continue }
                if left == .sentence {
                    // "Короче, мы едем" -> "Мы едем": the comma goes with it.
                    let next = ranges[end].location
                    var rest = ns.substring(from: next)
                    if ns.substring(with: whole).first?.isUppercase == true { rest = rest.prefix(1).uppercased() + rest.dropFirst() }
                    return ns.substring(to: whole.location) + rest
                }
                // "Завтра, короче, едем" -> "Завтра, едем"; "отчёт, короче." -> "отчёт."
                let before = NSMaxRange(ranges[start - 1])
                return ns.substring(to: before) + ns.substring(from: NSMaxRange(whole))
            }
        }
        return nil
    }
}
