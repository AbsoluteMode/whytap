import Foundation

/// A word of a text: its spelling and a comparison form (lower case, no
/// diacritics), so case changes are not edits.
struct AdaptiveToken: Equatable {
    let text: String
    var key: String { Self.key(text) }

    static func key(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "ё", with: "е")
    }

    /// Words with letters or digits, keeping inner `'`, `-`, `.`, `+`, `#`
    /// ("don't", "Wi-Fi", "Node.js", "C++", "C#").
    static func tokenize(_ text: String) -> [AdaptiveToken] {
        let ns = text as NSString
        return ranges(text).map { AdaptiveToken(text: ns.substring(with: $0)) }
    }

    /// Where each word of `tokenize` sits (UTF-16 ranges).
    static func ranges(_ text: String) -> [NSRange] {
        let pattern = "[\\p{L}\\p{N}_](?:[\\p{L}\\p{N}_'’\\-.]*[\\p{L}\\p{N}_])?[+#]*"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map(\.range)
    }
}

/// One change between what Whytap pasted and what the field holds now.
struct AdaptiveHunk: Equatable {
    /// Words of the pasted text the user removed or replaced.
    let removed: [AdaptiveToken]
    /// Words the user typed in their place.
    let inserted: [AdaptiveToken]
    /// Index in the pasted words where the hunk starts.
    let pastedIndex: Int
}

/// Word alignment of the pasted text with the field. The first time the
/// paste is seen it must appear verbatim somewhere in the field (semi-global:
/// anything before or after it is free); the field's words before and after
/// it are kept as the paste's `Context`. Later reads compare the paste only
/// with the words between that context (global alignment), so text typed or
/// cut at the paste's edges and an older draft around it stay apart.
/// Deterministic, no model.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
enum AdaptiveEditDiff {
    static let maxPastedWords = 400
    static let maxFieldWords = 4_000
    /// More than this share of the kept pasted words changed = a rewrite,
    /// not corrections: nothing is learned from the take. Words cut from the
    /// start or the end of the take (a made-up tail the provider added) and
    /// words typed before or after it are not counted.
    // WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
    static let maxChangedShare = 0.5
    /// A take this short may be corrected as a whole ("вайтап" -> "Whytap",
    /// "Спроси клод код" -> "Спроси Claude Code"): the share says nothing
    /// there. Such a result is `mostlyChanged` and only a single unambiguous
    /// substitution may count.
    static let shortTakeWords = 6

    /// The field's words (comparison keys) before and after the paste when
    /// it was first seen.
    struct Context: Equatable {
        let before: [String]
        let after: [String]
    }

    struct Result: Equatable {
        let hunks: [AdaptiveHunk]
        let pastedWordCount: Int
        /// The field's words right before and after the matched text when no
        /// context is known: a filler typed back at the edge of the take
        /// lands outside the match.
        let wordBefore: AdaptiveToken?
        let wordAfter: AdaptiveToken?
        /// Where the paste sits in this field.
        let context: Context
        /// A short take changed by more than `maxChangedShare`.
        var mostlyChanged = false
        /// The paste appears verbatim.
        var isExact: Bool { hunks.isEmpty }
    }

    private enum Step { case same(Int, Int), sub(Int, Int), del(Int), ins(Int) }

    /// Only require unique word anchors when learning from the final text.
    /// A half-typed edit can still become unambiguous before submission.
    static func diff(pasted: String, field: String, context: Context? = nil, forLearning: Bool = false) -> Result? {
        let a = AdaptiveToken.tokenize(pasted)
        let b = AdaptiveToken.tokenize(field)
        guard !a.isEmpty, !b.isEmpty, a.count <= maxPastedWords, b.count <= maxFieldWords else { return nil }
        let n = a.count, m = b.count
        let ak = a.map(\.key), bk = b.map(\.key)
        // The region of the field compared with the paste.
        let low: Int, high: Int
        if let context {
            guard context.before.count + context.after.count < m,
                  Array(bk.prefix(context.before.count)) == context.before,
                  Array(bk.suffix(context.after.count)) == context.after else { return nil }
            low = context.before.count
            high = m - context.after.count
        } else {
            low = 0
            high = m
        }
        let width = high - low
        // cost[i][j]: aligning a[0..<i] with the region's first j words. Without
        // a context the field's words before the paste are free (row 0 is 0)
        // and its end is chosen below.
        var cost = [[Int]](repeating: [Int](repeating: 0, count: width + 1), count: n + 1)
        for i in 1...n { cost[i][0] = i }
        if context != nil { for j in 0...width { cost[0][j] = j } }
        for i in 1...n {
            for j in 1...width {
                let match = cost[i - 1][j - 1] + (ak[i - 1] == bk[low + j - 1] ? 0 : 1)
                cost[i][j] = min(match, cost[i - 1][j] + 1, cost[i][j - 1] + 1)
            }
        }
        var end = width
        if context == nil {
            end = 0
            // Ties prefer the longer match: a changed last word is a
            // substitution, not a deletion followed by text typed after it.
            for j in 0...width where cost[n][j] <= cost[n][end] { end = j }
        }

        if forLearning, context != nil, cost[n][end] > 0,
           !uniqueAnchors(cost: cost, old: ak, new: bk[low..<high]) { return nil }

        // Backtrack into aligned pairs.
        var steps: [Step] = []
        var i = n, j = end
        while i > 0 || (context != nil && j > 0) {
            // Matches first, then a typed or removed word, then a changed one:
            // "Скажи привет" -> "Скажи типа привет" is an insertion, not
            // "Скажи" changed into "типа".
            if i > 0, j > 0, ak[i - 1] == bk[low + j - 1], cost[i][j] == cost[i - 1][j - 1] {
                steps.append(.same(i - 1, low + j - 1)); i -= 1; j -= 1
            } else if j > 0, cost[i][j] == cost[i][j - 1] + 1 {
                steps.append(.ins(low + j - 1)); j -= 1
            } else if i > 0, cost[i][j] == cost[i - 1][j] + 1 {
                steps.append(.del(i - 1)); i -= 1
            } else {
                steps.append(.sub(i - 1, low + j - 1)); i -= 1; j -= 1
            }
        }
        steps.reverse()
        let start = low + j
        guard let first = steps.firstIndex(where: { if case .same = $0 { return true } else { return false } }),
              let last = steps.lastIndex(where: { if case .same = $0 { return true } else { return false } })
        else {
            // Nothing kept: a short take fixed as a whole. Only with a known
            // place, so another message in the same field is never compared.
            guard let context, n <= shortTakeWords, width > 0, width <= shortTakeWords else { return nil }
            return Result(hunks: [AdaptiveHunk(removed: a, inserted: Array(b[low..<high]), pastedIndex: 0)],
                          pastedWordCount: n, wordBefore: nil, wordAfter: nil, context: context, mostlyChanged: true)
        }

        // Preserve the rewrite threshold: a plain prefix/suffix cut or
        // addition does not count, but each substituted word does.
        var changed = 0, kept = n
        for (offset, step) in steps.enumerated() {
            switch step {
            case .same: continue
            case .sub: changed += 1
            case .del, .ins:
                if (first...last).contains(offset) { changed += 1 }
                else if case .del = step { kept -= 1 }
            }
        }
        guard kept > 0 else { return nil }
        let mostlyChanged = Double(changed) > Double(kept) * maxChangedShare
        guard !mostlyChanged || (context != nil && n <= shortTakeWords && width <= shortTakeWords) else { return nil }

        var hunks: [AdaptiveHunk] = []
        func hunk(_ removed: [Int], _ inserted: [Int]) {
            guard !removed.isEmpty || !inserted.isEmpty else { return }
            hunks.append(AdaptiveHunk(removed: removed.map { a[$0] }, inserted: inserted.map { b[$0] },
                                      pastedIndex: removed.first ?? 0))
        }
        // Each contiguous change is bounded by unchanged words or the
        // verified paste boundaries. Keep the full change even at either
        // end, e.g. the two words of a corrected name after the last anchor.
        var removed: [Int] = [], inserted: [Int] = []
        func flush() { hunk(removed, inserted); removed = []; inserted = [] }
        for step in steps {
            switch step {
            case .same: flush()
            case .sub(let x, let y): removed.append(x); inserted.append(y)
            case .del(let x): removed.append(x)
            case .ins(let y): inserted.append(y)
            }
        }
        flush()
        let resolved = context ?? Context(before: Array(bk[..<start]), after: Array(bk[end...]))
        // The word right next to the take: without a context, the field word
        // outside the match; with one, the typed word nearest the take inside
        // the watched region (typed since the paste, never an older draft),
        // even when the whole typed run is too long to be one edit.
        let before: AdaptiveToken? = context == nil
            ? (start > 0 ? b[start - 1] : nil)
            : (first > 0 && hunks.first?.removed.isEmpty == true ? hunks.first?.inserted.last : nil)
        let after: AdaptiveToken? = context == nil
            ? (end < m ? b[end] : nil)
            : (last + 1 < steps.count && hunks.last?.removed.isEmpty == true ? hunks.last?.inserted.first : nil)
        return Result(hunks: hunks, pastedWordCount: n, wordBefore: before, wordAfter: after, context: resolved,
                      mostlyChanged: mostlyChanged)
    }

    /// All minimum-cost paths must keep the same pairs of words. The
    /// order of deletions and insertions *between* those pairs is immaterial.
    /// A matched cell uniquely identifies its chain of predecessors unless
    /// it already inherited a tie. Zero denotes no matches, -1 a disagreement.
    private static func uniqueAnchors(cost: [[Int]], old: [String], new: ArraySlice<String>) -> Bool {
        let stride = new.count + 1
        var previous = Array(repeating: 0, count: stride)
        var current = previous
        for i in 1...old.count {
            for j in 1...new.count {
                let best = cost[i][j]
                let equal = old[i - 1] == new[new.startIndex + j - 1]
                var chain: Int?
                if cost[i - 1][j - 1] + (equal ? 0 : 1) == best {
                    let prefix = previous[j - 1]
                    chain = equal && prefix >= 0 ? i * stride + j : prefix
                }
                if cost[i - 1][j] + 1 == best {
                    chain = chain == nil || chain == previous[j] ? previous[j] : -1
                }
                if cost[i][j - 1] + 1 == best {
                    chain = chain == nil || chain == current[j - 1] ? current[j - 1] : -1
                }
                current[j] = chain ?? -1
            }
            swap(&previous, &current)
        }
        return previous[new.count] >= 0
    }

    /// One place where the paste appears verbatim: its context and the index
    /// of the field word right after it.
    struct Place: Equatable {
        let context: Context
        let end: Int
    }

    /// Every place the paste appears verbatim in the field, in field order.
    /// More than one (a new paste next to an identical older draft) is
    /// ambiguous unless the caret tells which copy was just pasted.
    // WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
    static func exactPlaces(pasted: String, field: String) -> [Place] {
        let ak = AdaptiveToken.tokenize(pasted).map(\.key)
        let bk = AdaptiveToken.tokenize(field).map(\.key)
        guard !ak.isEmpty, ak.count <= maxPastedWords, bk.count <= maxFieldWords, ak.count <= bk.count else { return [] }
        return (0...(bk.count - ak.count)).compactMap { start in
            guard Array(bk[start..<(start + ak.count)]) == ak else { return nil }
            let end = start + ak.count
            return Place(context: Context(before: Array(bk[..<start]), after: Array(bk[end...])), end: end)
        }
    }

    /// The copy the paste just made, told by the caret a paste leaves right
    /// after the delivered text. The delivered text itself (with its own
    /// spaces and punctuation, or the same text trimmed when the app dropped
    /// outer whitespace) must end exactly at the caret; a caret anywhere else,
    /// even just past an older copy's punctuation, identifies nothing.
    // WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
    static func placeAtCaret(pasted: String, field: String, caret: Int, places: [Place]) -> Place? {
        let ns = field as NSString
        guard caret >= 0, caret <= ns.length else { return nil }
        let trimmed = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = AdaptiveToken.ranges(field)
        let wordCount = AdaptiveToken.tokenize(pasted).count
        for delivered in Set([pasted, trimmed]) where !delivered.isEmpty {
            let length = (delivered as NSString).length
            guard length <= caret else { continue }
            let span = NSRange(location: caret - length, length: length)
            guard ns.substring(with: span) == delivered else { continue }
            // The delivered span must hold exactly one copy's words: none cut
            // at its edges.
            guard !words.contains(where: { NSIntersectionRange($0, span).length > 0
                && ($0.location < span.location || NSMaxRange($0) > NSMaxRange(span)) }) else { continue }
            let end = words.filter { NSMaxRange($0) <= NSMaxRange(span) }.count
            let start = words.filter { NSMaxRange($0) <= span.location }.count
            guard end - start == wordCount, let place = places.first(where: { $0.end == end }) else { continue }
            return place
        }
        return nil
    }
}
