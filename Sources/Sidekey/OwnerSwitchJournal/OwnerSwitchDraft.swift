#if WHYTAP_OWNER_SWITCH_JOURNAL
import Foundation

/// One editor, one draft. A word can belong to both a prior decision to leave it
/// alone and a later replacement of a run of words.
struct OwnerSwitchDraft {
    struct Result {
        let id: UUID
        let final: String?
    }

    private var value = ""
    private var words: [Substring] = []
    private var owners: [[UUID]] = []
    private var decisions: [(id: UUID, count: Int)] = []
    private var replacement: (range: Range<Int>, owners: [[UUID]])?
    private var retyping: (index: Int, owners: [UUID])?

    init() {}

    mutating func observe(_ value: String) {
        let next = value.split(whereSeparator: \.isWhitespace)
        defer { self.value = value; words = next }
        guard next != words else { return }

        // Only carry unchanged words across the edges of an edit. When a repeated
        // word disappears, both possible occurrences lose their association.
        let left = zip(words, next).prefix(while: ==).count
        let right = zip(words.reversed(), next.reversed()).prefix(while: ==).count
        let start = min(left, next.count - right)
        let suffix = min(right, min(words.count, next.count) - left)
        let old = start..<(words.count - suffix)
        let new = start..<(next.count - suffix)
        var updated = Array(repeating: [UUID](), count: new.count)
        replacement = nil
        let previousGap = retyping
        retyping = nil

        if old.count == 1, new.count == 1,
           start > 0 || suffix > 0 || Self.isCorrection(words[start], next[start]) {
            updated[0] = owners[start]
        } else if old.count == 1, new.isEmpty, !next.isEmpty, words[start].count == 1 {
            // Some editors report a gap between deleting and retyping a word.
            retyping = (start, owners[start])
        } else if old.isEmpty, new.count == 1, let gap = previousGap,
                  gap.index == start, next[start].count == 1 {
            updated[0] = gap.owners
        } else if !old.isEmpty, old.count <= new.count,
                  zip(words[old], next[new]).allSatisfy({ $0.count == $1.count }) {
            // Require the same number of characters per retyped word and a
            // matching Switch edit. Its last word may be new to this observer.
            replacement = (old, Array(owners[old]))
        }
        owners.replaceSubrange(old, with: updated)
    }

    private static func isCorrection(_ before: Substring, _ after: Substring) -> Bool {
        if abs(before.count - after.count) > 1 { return false }
        if before.hasPrefix(after) || after.hasPrefix(before) { return true }
        let prefix = zip(before, after).prefix(while: ==).count
        let suffix = zip(before.reversed(), after.reversed()).prefix(while: ==).count
        return prefix + suffix >= max(2, max(before.count, after.count) - 1)
    }

    mutating func bind(id: UUID, expected: String, caret: Int) -> Bool {
        guard !decisions.contains(where: { $0.id == id }),
              (0...value.utf16.count).contains(caret),
              let end = Range(NSRange(location: caret, length: 0), in: value)?.lowerBound,
              let last = words.lastIndex(where: { $0.endIndex <= end }),
              value[words[last].endIndex..<end].allSatisfy({ $0.isWhitespace && !$0.isNewline }) else { return false }

        let count = expected.split(separator: " ").count
        guard count > 0 else { return false }
        func matches(endingAt index: Int) -> Bool {
            guard index >= count - 1 else { return false }
            return value[words[index + 1 - count].startIndex..<words[index].endIndex] == expected
        }

        var index = last
        if !matches(endingAt: last) {
            // The editor may already show the next word. Never search farther
            // back for a candidate or guess which identical occurrence it was.
            index -= 1
            guard matches(endingAt: index),
                  !value[words[index].endIndex..<words[last].startIndex].contains(where: \.isNewline),
                  !words.indices.contains(where: { $0 != index && matches(endingAt: $0) }) else { return false }
        }
        let range = (index + 1 - count)..<(index + 1)
        if let edit = replacement, range.lowerBound <= edit.range.lowerBound,
           range.upperBound >= edit.range.upperBound {
            owners.replaceSubrange(edit.range, with: edit.owners)
        }
        replacement = nil
        retyping = nil
        for i in range { owners[i].append(id) }
        decisions.append((id, count))
        return true
    }

    var results: [Result] {
        var parts: [UUID: [Substring]] = [:]
        for (word, ids) in zip(words, owners) {
            for id in ids { parts[id, default: []].append(word) }
        }
        return decisions.map { id, count in
            let matched = parts[id] ?? []
            return Result(id: id, final: matched.count == count ? matched.joined(separator: " ") : nil)
        }
    }
}
#endif
