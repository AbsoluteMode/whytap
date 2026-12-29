import Foundation

/// Local UTF-16 ranges for the underline only. Selection and replacement
/// use the verified draft and exact model patches independently of this diff.
struct DropEditSilkDiff {
    let before: [NSRange]
    let after: [NSRange]

    init(original: String, replacement: String) {
        let old = Self.tokens(original)
        let new = Self.tokens(replacement)
        var start = 0, end = old.count, nextEnd = new.count
        while start < min(end, nextEnd), old[start].text == new[start].text { start += 1 }
        while end > start, nextEnd > start, old[end - 1].text == new[nextEnd - 1].text {
            end -= 1
            nextEnd -= 1
        }
        // Match forward so a sentence-ending period pairs with the
        // edited sentence, even when a new sentence follows it.
        if let changes = Self.changes(old[start...], new[start...]), changes.removed.count <= end - start {
            before = Self.ranges(old, changes.removed)
            after = Self.ranges(new, changes.inserted)
        } else {
            // A pure insertion/deletion or a wholesale rewrite needs at
            // most one stroke per side, still excluding the common ends.
            before = Self.span(old[start..<end])
            after = Self.span(new[start..<nextEnd])
        }
    }

    private struct Token {
        let text: Substring
        let range: NSRange
    }

    /// Keep a changed word together. Punctuation, emoji and ideographs
    /// are standalone tokens. Never split a composed character.
    private static func tokens(_ text: String) -> [Token] {
        var result: [Token] = []
        var index = text.startIndex, offset = 0
        func isWord(_ c: Character) -> Bool {
            c.isNumber || (c.isLetter && c.unicodeScalars.first?.properties.isIdeographic != true)
        }
        while index < text.endIndex {
            let start = index, location = offset
            let character = text[index]
            offset += character.utf16.count
            text.formIndex(after: &index)
            if character.isWhitespace { continue }
            if isWord(character) {
                while index < text.endIndex, isWord(text[index]) {
                    offset += text[index].utf16.count
                    text.formIndex(after: &index)
                }
            }
            result.append(Token(text: text[start..<index], range: NSRange(location: location, length: offset - location)))
        }
        return result
    }

    private struct Path {
        var x: Int
        var removed: [Int] = []
        var inserted: [Int] = []
    }

    /// Bounded Myers search. Keep the furthest path on each diagonal
    /// (old index minus new index). Two small changes can be far apart
    /// even in a 32k draft. Never build a quadratic table on the UI thread.
    private static func changes(_ old: ArraySlice<Token>, _ new: ArraySlice<Token>) -> Path? {
        let limit = 96
        guard !old.isEmpty, !new.isEmpty else { return nil }
        var append: (path: Path, start: Int)?
        var frontier = [0: Path(x: old.startIndex)]
        for depth in 1...limit {
            var next: [Int: Path] = [:]
            for diagonal in stride(from: -depth, through: depth, by: 2) {
                let left = frontier[diagonal - 1], above = frontier[diagonal + 1]
                var path: Path
                if let left, left.x >= (above?.x ?? -1) {
                    path = left
                    path.removed.append(path.x)
                    path.x += 1
                } else if let above {
                    path = above
                    path.inserted.append(path.x - diagonal - 1)
                } else {
                    continue
                }
                var y = path.x - diagonal
                guard path.x <= old.endIndex, y <= new.endIndex else { continue }
                while path.x < old.endIndex, y < new.endIndex, old[path.x].text == new[y].text {
                    path.x += 1
                    y += 1
                }
                if path.x == old.endIndex, y == new.endIndex { return path }
                // A long appended chunk need not consume the search budget.
                // Keep the alignment preserving the most original words.
                if path.x == old.endIndex, new.count > old.count,
                   path.removed.count < (append?.path.removed.count ?? old.count) {
                    append = (path, y)
                }
                next[diagonal] = path
            }
            frontier = next
        }
        guard var append else { return nil }
        append.path.inserted.append(contentsOf: append.start..<new.endIndex)
        return append.path
    }

    private static func span(_ tokens: ArraySlice<Token>) -> [NSRange] {
        guard let first = tokens.first, let last = tokens.last else { return [] }
        return [NSUnionRange(first.range, last.range)]
    }

    private static func ranges(_ tokens: [Token], _ indices: [Int]) -> [NSRange] {
        var ranges: [NSRange] = []
        var previous = -2
        for index in indices {
            let range = tokens[index].range
            if index == previous + 1 {
                let i = ranges.count - 1
                ranges[i] = NSUnionRange(ranges[i], range)
            } else {
                ranges.append(range)
            }
            previous = index
        }
        return ranges
    }
}
