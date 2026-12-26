import ApplicationServices
import Foundation

/// Terminal exposes the rendered screen as its text area. A program can
/// redraw a wrapped input with a line feed and a left margin on each row.
/// These cells belong to the display, never to the repeat request.
/// WHY: docs/decisions/2026-12-26-drop-edit-terminal.md
struct DropEditTerminal {
    typealias Row = (Int) -> NSRange?

    let native: NSRange
    let rendered: String
    let outsideCount: Int
    let trailingSpaces: Int
    private let originalStart: Int
    private let gaps: [(offset: Int, length: Int)]
    var rowBreaks: [Int] { gaps.map(\.offset) }

    /// A prompt can leave the cursor in an undrawn space, which Terminal
    /// reports as the start of the next row. Remember only row coordinates.
    struct Origin {
        let line: NSRange
        let atNextRow: Bool

        init?(at start: Int, row: Row) {
            guard start > 0, let line = row(start - 1),
                  line.location >= 0, line.location < start,
                  line.length >= start - line.location, line.length <= Int(Int32.max) else { return nil }
            self.line = line
            atNextRow = NSMaxRange(line) == start
        }
    }

    /// Compare the interval from the original insertion to this caret.
    /// The footer can move down, consuming one blank line per added row.
    init?(range: NSRange, text: String, expectedCount: Int, count: Int,
          caret: NSRange, read: (NSRange) -> String?, row: Row, origin: Origin? = nil,
          afterShortening: Bool = false) {
        guard range.location >= 0, range.location <= Int(Int32.max),
              range.length == text.utf16.count, range.length > 0,
              caret.length == 0, caret.location <= count, count <= Int(Int32.max),
              caret.location >= NSMaxRange(range) else { return nil }
        let extra = caret.location - NSMaxRange(range)
        guard extra > 0 || count != expectedCount || afterShortening, extra <= 64 * 9 else { return nil }
        var start = range.location
        var addedRows = 0
        var drawnSpace = 0
        if let origin {
            guard let line = row(origin.line.location), line.location == origin.line.location,
                  line.length > 0, line.length <= Int(Int32.max) else { return nil }
            if origin.atNextRow, NSMaxRange(line) > start {
                // The space between the prompt and its first word can be
                // materialized only when the word becomes visible.
                guard read(NSRange(location: start - 1, length: 1)) == " " else { return nil }
                drawnSpace = 1
            } else if origin.atNextRow, NSMaxRange(line) == start {
                // The first dictated word went entirely to a continuation
                // row. Its newline was already counted before the paste.
                guard extra >= 2, read(NSRange(location: start, length: 2)) == "  " else { return nil }
                start += 2
                addedRows = 1
            } else if NSMaxRange(line) <= start {
                // The final word before the caret wrapped with the first
                // dictated word. Only the verified gutter moves the anchor.
                guard extra >= 3, read(NSRange(location: NSMaxRange(line) - 1, length: 3)) == "\n  "
                else { return nil }
                start += 3
                addedRows = 1
            }
        }
        var span = NSRange(location: start, length: caret.location - start)
        guard var screen = read(span), screen.utf16.count == span.length else { return nil }
        if drawnSpace == 1, extra > 0 {
            // Multiple trailing spaces can share that single virtual caret.
            // Exclude them from both the highlight and the pinned text.
            let leading = screen.utf16.prefix(while: { $0 == 32 }).count
            let padding = leading - text.utf16.prefix(while: { $0 == 32 }).count
            guard padding >= 0, padding <= extra else { return nil }
            span.location += padding
            span.length -= padding
            screen = (screen as NSString).substring(from: padding)
        }
        let cells = Array(screen.utf16)
        let spoken = Array(text.utf16)
        var skips = [(offset: Int, length: Int)]()
        var cursor = 0
        for (offset, unit) in spoken.enumerated() {
            guard cursor < cells.count else { return nil }
            if cells[cursor] != unit {
                let index = span.location + cursor
                guard cells[cursor] == 10, unit != 10, unit != 13, skips.count < 64,
                      let line = row(index), line.location >= 0, line.location <= index,
                      line.length == index - line.location + 1 else { return nil }
                let start = cursor
                cursor += 1
                // A dictated space can itself be the first cell on a new row.
                // Leave every one of those spaces in the verified fragment.
                let padding = cells[cursor...].prefix(while: { $0 == 32 }).count
                let spaces = spoken[offset...].prefix(while: { $0 == 32 }).count
                guard padding >= spaces else { return nil }
                cursor += padding - spaces
                guard cursor - start <= 9, cursor < cells.count, cells[cursor] == unit else { return nil }
                skips.append((offset, cursor - start))
            }
            cursor += 1
        }
        // A shortened line can leave cleared cells between the new caret
        // and the newline. Pin those cells separately, outside the edit.
        var cleared = 0
        if afterShortening, let last = row(caret.location - 1), last.location >= 0, last.location < caret.location,
           last.length > caret.location - last.location + 1 {
            cleared = last.length - (caret.location - last.location) - 1
            guard cleared <= 4096, read(NSRange(location: caret.location, length: cleared + 1))
                    == String(repeating: " ", count: cleared) + "\n" else { return nil }
        }
        let consumed = expectedCount + drawnSpace + extra + cleared - count
        guard cursor == cells.count, (0...(skips.count + addedRows)).contains(consumed) else { return nil }
        trailingSpaces = cleared
        native = span
        rendered = screen
        outsideCount = expectedCount - range.length
        originalStart = range.location
        gaps = skips
    }

    func bounds(_ range: NSRange, using read: (NSRange) -> CGRect?) -> CGRect? {
        let start = range.location - originalStart
        let end = start + range.length
        guard start >= 0, range.length >= 0 else { return nil }
        var span = range
        span.location += native.location - originalStart
        for gap in gaps {
            if gap.offset <= start { span.location += gap.length }
            else if gap.offset < end { span.length += gap.length }
            else { break }
        }
        guard NSMaxRange(span) <= NSMaxRange(native) else { return nil }
        return read(span)
    }

    /// In the Antigravity composer a selection lives in the CLI. Terminal's
    /// AX selection is still a collapsed caret, at the left end of that span.
    struct ChatChange {
        let insertion: String
        /// Expected Terminal caret after each Shift-Left, including zero.
        let positions: [Int]
        var steps: Int { positions.count - 1 }
        var landing: NSRange { NSRange(location: positions[steps], length: 0) }

        init?(from original: String, to replacement: String, range: NSRange, screen: DropEditTerminal?) {
            guard !original.isEmpty, !replacement.isEmpty,
                  !original.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
                  !replacement.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
                  !replacement.contains(where: \.isNewline) else { return nil }
            var old = original[...], new = replacement[...]
            while let a = old.first, let b = new.first, a.utf16.elementsEqual(b.utf16) {
                old.removeFirst()
                new.removeFirst()
            }
            // Even a deletion gets one nonempty paste. Re-include one
            // unchanged character from the dictation, never its neighbour.
            if new.isEmpty {
                guard new.startIndex > replacement.startIndex else { return nil }
                new = replacement[replacement.index(before: new.startIndex)...]
                old = original[original.index(before: old.startIndex)...]
            }
            var offset = range.length
            var destination = NSMaxRange(screen?.native ?? range)
            var skips = screen?.gaps ?? []
            var locations = [destination]
            for letter in old.reversed() {
                offset -= letter.utf16.count
                destination -= letter.utf16.count
                // An undrawn space before a wrap sits at the preceding row's end.
                while let gap = skips.last, gap.offset > offset ||
                    (gap.offset == offset && letter == " " && gap.length == 2) {
                    destination -= gap.length
                    skips.removeLast()
                }
                locations.append(destination)
            }
            insertion = String(new)
            positions = locations
        }
    }

    static func isChatCommand(_ title: String) -> Bool {
        title.components(separatedBy: " — ").dropFirst().contains {
            $0 == "agy" || $0.hasSuffix(" ▸ agy")
        }
    }

    /// A process name by itself also matches menus, tools and stale output.
    /// Check both rails of the prompt and the row gutters, without fetching
    /// the user's earlier paste or the chat history.
    static func isChatPrompt(_ span: NSRange, row: Row, read: (NSRange) -> String?) -> Bool {
        let end = NSMaxRange(span)
        guard span.length > 0, let last = row(end - 1), last.location >= 0, last.location < end,
              last.length == end + 1 - last.location, let bottom = row(end + 1),
              bottom.location == end + 1, (9...4097).contains(bottom.length) else { return false }
        let rail = String(repeating: "─", count: bottom.length - 1) + "\n"
        guard read(bottom) == rail else { return false }
        var index = span.location
        for _ in 0...64 {
            guard let line = row(index), line.location > 0, line.location <= index,
                  line.length >= 3, line.length <= 4097 else { return false }
            let marker = read(NSRange(location: line.location, length: 2))
            if marker == "> " {
                guard let top = row(line.location - 1), top.length == bottom.length,
                      top.location == line.location - top.length else { return false }
                return read(top) == rail
            }
            guard marker == "  " else { return false }
            index = line.location - 1
        }
        return false
    }

    static func screenRow(_ element: AXUIElement, at offset: Int) -> NSRange? {
        var line: CFTypeRef?
        var range: CFTypeRef?
        var raw = CFRange()
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXLineForIndexParameterizedAttribute as CFString,
                                                        offset as CFNumber, &line) == .success,
              let line = line as? NSNumber,
              AXUIElementCopyParameterizedAttributeValue(element, kAXRangeForLineParameterizedAttribute as CFString,
                                                        line, &range) == .success,
              let range, CFGetTypeID(range) == AXValueGetTypeID(),
              AXValueGetValue(range as! AXValue, .cfRange, &raw),
              raw.location >= 0, raw.location <= offset, raw.length > offset - raw.location,
              raw.length <= Int(Int32.max) else { return nil }
        return NSRange(location: raw.location, length: raw.length)
    }
}
