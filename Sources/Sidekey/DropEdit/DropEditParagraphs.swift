import AppKit

extension DropEditTarget.Field {
    // Chromium gives both sides of a paragraph boundary the same caret
    // offset. Only the selected marker in the empty final group proves
    // that typing will land on the next line.
    // WHY: docs/decisions/2026-12-29-drop-empty-line.md
    static func paragraphCaret(_ raw: NSRange, count: Int, isInEmptyLastGroup: () -> Bool) -> NSRange {
        guard raw.length == 0, count > 1, raw.location == count - 1,
              isInEmptyLastGroup() else { return raw }
        return NSRange(location: count, length: 0)
    }

    struct Fragment {
        let range: NSRange
        let text: String
        let bounds: Bounds
        let block: () -> DropEditTarget.TextBlock?
    }

    /// The AX children arrive from the caret backwards. A missing node,
    /// different break or partial match cannot authorize a larger highlight.
    static func fragments(range: NSRange, text: String, available: Int,
                          read: (Int, NSRange) -> Fragment?) -> Geometry? {
        let parts = text.components(separatedBy: "\n")
        guard parts.count > 1, parts.count <= available, range.length == text.utf16.count else { return nil }
        var end = NSMaxRange(range)
        var nodes: [Fragment] = []
        for (index, part) in parts.reversed().enumerated() {
            let length = part.utf16.count
            let span = NSRange(location: end - length, length: length)
            guard length > 0, let node = read(index, span), node.range == span,
                  node.text.utf16.elementsEqual(part.utf16) else { return nil }
            nodes.append(node)
            end = span.location - 1
        }
        return Geometry(bounds: { part in
            guard let node = nodes.first(where: {
                part.location >= $0.range.location && NSMaxRange(part) <= NSMaxRange($0.range)
            }) else { return nil }
            return node.bounds(NSRange(location: part.location - node.range.location, length: part.length))
        }, block: {
            var rect = CGRect.null, paragraph = CGRect.null
            var last: DropEditTarget.TextBlock?
            for node in nodes.reversed() {
                guard let block = node.block(), !block.rect.isEmpty, !block.paragraph.isEmpty else { return nil }
                if let last, last.paragraph != block.paragraph {
                    guard last.paragraph.minX == block.paragraph.minX,
                          last.paragraph.width == block.paragraph.width,
                          abs(last.paragraph.maxY - block.paragraph.minY) <= 1 else { return nil }
                }
                rect = rect.union(block.rect)
                paragraph = paragraph.union(block.paragraph)
                last = block
            }
            guard let last, let tail = nodes.first else { return nil }
            return DropEditTarget.TextBlock(rect: rect, paragraph: paragraph,
                                            tail: (tail.range.length, last.rect, last.paragraph))
        }, coversTextEnd: true)
    }

    /// Chromium counts a line feed between block paragraphs in the field
    /// value, but omits it from the offsets used for selection and ranges.
    /// A literal line feed or a <br> already occupies a marker position.
    struct Paragraphs: Equatable {
        let ends: [Int]
        let length: Int

        init?(lengths: [Int], characters: Int, markers: Int) {
            guard (2...48).contains(lengths.count), characters > 0, characters <= Int(Int32.max),
                  markers == characters - (lengths.count - 1),
                  lengths.allSatisfy({ $0 > 0 && $0 <= markers }) else { return nil }
            var sum = 0
            var offsets = [Int]()
            for length in lengths {
                sum += length
                offsets.append(sum)
            }
            guard sum == markers else { return nil }
            ends = offsets.dropLast()
            length = characters
        }

        /// The end of one paragraph and start of the next share an AX
        /// offset. An interior selection touching either is ambiguous.
        func logical(_ range: NSRange) -> NSRange? {
            guard range.location >= 0, range.location <= length - ends.count,
                  range.length >= 0, range.length <= length - ends.count - range.location,
                  !ends.contains(range.location), !ends.contains(NSMaxRange(range)) else { return nil }
            let start = range.location + ends.prefix { $0 < range.location }.count
            let end = NSMaxRange(range) + ends.prefix { $0 < NSMaxRange(range) }.count
            return NSRange(location: start, length: end - start)
        }

        func native(_ range: NSRange) -> NSRange? {
            guard range.location >= 0, range.location <= length, range.length >= 0,
                  range.length <= length - range.location else { return nil }
            func index(_ offset: Int) -> Int {
                offset - ends.enumerated().prefix { $0.element + $0.offset < offset }.count
            }
            let start = index(range.location)
            let result = NSRange(location: start, length: index(NSMaxRange(range)) - start)
            return logical(result) == range ? result : nil
        }

        func string(_ range: NSRange, read: (NSRange) -> String?) -> String? {
            // After an append across a manual break the next offer covers
            // only that last paragraph. Its text is unambiguous to read.
            // Keep native selection at a shared endpoint disallowed.
            if let last = ends.last, range.location == last + ends.count,
               range.length == length - range.location {
                let tail = read(NSRange(location: last, length: range.length))
                return tail?.utf16.count == range.length ? tail : nil
            }
            guard let raw = native(range), let flat = read(raw), flat.utf16.count == raw.length else { return nil }
            let value = flat as NSString
            var text = ""
            var start = 0
            for end in ends where end > raw.location && end < NSMaxRange(raw) {
                let next = end - raw.location
                text += value.substring(with: NSRange(location: start, length: next - start)) + "\n"
                start = next
            }
            return text + value.substring(from: start)
        }
    }
}
