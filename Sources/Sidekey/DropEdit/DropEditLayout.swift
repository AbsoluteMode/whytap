import AppKit
import CoreText

// WHY: docs/decisions/2026-12-19-drop-edit.md
extension DropEditTarget {
    struct Line {
        var rect: CGRect
        /// UTF-16 range within the dictated fragment.
        var local: NSRange
        /// Absolute screen X by UTF-16 offset in this line. AX uses top-left points.
        var origins: [Int: CGFloat] = [:]
        var pointSize: CGFloat?
    }

    /// The editor may support only short ranges, even for wrapped text.
    var trackingBounds: CGRect? {
        if let block = field.bounds(range), !block.isEmpty { return block }
        let first = (text as NSString).rangeOfComposedCharacterSequence(at: 0)
        if let head = field.bounds(NSRange(location: range.location, length: first.length)), !head.isEmpty { return head }
        let caret = field.bounds(NSRange(location: range.location, length: 0))
        if let caret, !caret.isEmpty { return caret }
        return textBlock?()?.rect ?? caret
    }

    func lineRects() async -> [Line] {
        let start = ContinuousClock.now
        // Bound synchronous cross-process calls. Large drops keep line layout.
        if range.length <= 768,
           let lines = await measuredLines(until: start.advanced(by: .milliseconds(220))) {
            return lines
        }
        guard !Task.isCancelled else { return [] }
        let coarse = await coarseLines(until: start.advanced(by: .milliseconds(350)))
        guard coarse.isEmpty, !Task.isCancelled, let block = textBlock?() else { return coarse }
        return block.lines(for: text)
    }

    private func measuredLines(until deadline: ContinuousClock.Instant) async -> [Line]? {
        var lines: [Line] = []
        var cursor = 0
        var newLine = true
        for character in text {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
            let length = character.utf16.count
            let local = NSRange(location: cursor, length: length)
            cursor += length
            if character.isNewline { newLine = true }
            if character.isWhitespace { continue }
            await Task.yield()
            guard !Task.isCancelled, let rect = boundsForCharacter(local) else { return nil }
            if newLine || lines.last?.rect.containsRow(of: rect) != true {
                guard lines.count < 64 else { return nil }
                lines.append(Line(rect: rect, local: local, origins: [0: rect.minX]))
                newLine = false
            } else {
                let i = lines.count - 1
                // Some editors return the entire field for every range.
                if lines[i].rect == rect { return nil }
                let offset = local.location - lines[i].local.location
                lines[i].origins[offset] = rect.minX
                lines[i].rect = lines[i].rect.union(rect)
                lines[i].local = NSUnionRange(lines[i].local, local)
            }
        }
        return lines
    }

    private func boundsForCharacter(_ local: NSRange) -> CGRect? {
        let part = NSRange(location: range.location + local.location, length: local.length)
        if let box = field.bounds(part), !box.isEmpty { return box }
        // Zero-length queries read insertion positions without moving the caret.
        guard let left = field.bounds(NSRange(location: part.location, length: 0)),
              let right = field.bounds(NSRange(location: NSMaxRange(part), length: 0)),
              left.height > 0, right.height > 0, left.containsRow(of: right),
              left.minX != right.minX else { return nil }
        return CGRect(x: min(left.minX, right.minX), y: left.minY,
                      width: abs(right.minX - left.minX), height: left.height)
    }

    /// Global, top-left AX coordinates. Clip the first and last visual lines
    /// separately so an adjacent word in the same paragraph never lights up.
    private func coarseLines(until deadline: ContinuousClock.Instant) async -> [Line] {
        let ns = text as NSString
        let first = ns.rangeOfCharacter(from: .whitespacesAndNewlines.inverted)
        let last = ns.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, options: .backwards)
        guard first.location != NSNotFound, last.location != NSNotFound else { return [] }
        let headGlyph = ns.rangeOfComposedCharacterSequence(at: first.location)
        let tailGlyph = ns.rangeOfComposedCharacterSequence(at: last.location)
        guard let start = boundsForCharacter(headGlyph), let end = boundsForCharacter(tailGlyph),
              start != end || headGlyph == tailGlyph else { return [] }
        if start.containsRow(of: end) {
            let span = NSUnionRange(headGlyph, tailGlyph)
            let rect = start.union(end)
            guard ns.rangeOfCharacter(from: .newlines, range: span).location == NSNotFound else { return [] }
            return [Line(rect: rect, local: span)]
        }
        guard start.minY < end.minY else { return [] }
        // Some web editors expose ranges but no line numbers. Locate visual
        // breaks by glyph bounds, yielding between AX calls for voice capture.
        var lines: [Line] = []
        var cursor = 0
        while cursor < range.length && lines.count < 64 {
            await Task.yield()
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return [] }
            let begin = ns.rangeOfCharacter(from: .whitespacesAndNewlines.inverted,
                                             range: NSRange(location: cursor, length: range.length - cursor))
            guard begin.location != NSNotFound else { return lines }
            let firstGlyph = ns.rangeOfComposedCharacterSequence(at: begin.location)
            guard let head = boundsForCharacter(firstGlyph) else { return [] }
            var low = NSMaxRange(firstGlyph), high = range.length
            while low < high {
                await Task.yield()
                guard !Task.isCancelled, ContinuousClock.now < deadline else { return [] }
                let mid = (low + high) / 2
                let glyph = ns.rangeOfComposedCharacterSequence(at: mid)
                guard let rect = field.bounds(NSRange(location: range.location + glyph.location, length: glyph.length))
                else { return [] }
                if rect.midY < head.maxY { low = NSMaxRange(glyph) } else { high = glyph.location }
            }
            guard low > cursor else { return [] }
            let local = NSRange(location: begin.location, length: low - begin.location)
            let tail = ns.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, options: .backwards, range: local)
            guard tail.location != NSNotFound else { return [] }
            let lastGlyph = ns.rangeOfComposedCharacterSequence(at: tail.location)
            guard let end = boundsForCharacter(lastGlyph), head.containsRow(of: end) else { return [] }
            lines.append(Line(rect: head.union(end), local: NSUnionRange(firstGlyph, lastGlyph)))
            cursor = low
        }
        return cursor == range.length ? lines : []
    }
}

extension DropEditTarget.TextBlock {
    /// Chromium without inline text boxes can expose only the union of the
    /// ink rows and the containing paragraph. Fit Core Text to both constraints.
    /// WHY: docs/decisions/2026-12-19-drop-edit.md
    func lines(for text: String) -> [DropEditTarget.Line] {
        let ns = text as NSString
        guard ns.length > 0, ns.length <= 4096, !rect.isEmpty, !rect.isInfinite,
              !paragraph.isInfinite, paragraph.insetBy(dx: -1, dy: -1).contains(rect),
              rect.width * rect.height <= 1_000_000 else { return [] }
        let leading = max(0, paragraph.height - rect.height)
        // Resolve half-point rounding against the paragraph center.
        let top = max(rect.minY - 0.5, min(rect.minY + 0.5, paragraph.minY + leading / 2))
        var best: [DropEditTarget.Line] = []
        var bestError = CGFloat.infinity
        // Every row except the last adds one full line advance. The last
        // contributes only its font height to the union of the ink rows.
        for count in 1...min(64, ns.length) {
            let advance = paragraph.height / CGFloat(count)
            let height = count == 1 ? rect.height : advance - leading
            if height < 9 || Task.isCancelled { break }
            guard height <= 42 else { continue }
            if let prefix, abs(prefix.height - height) > 1 { continue }
            let estimate = (height / 1.18).rounded()
            for size in [estimate, estimate - 1, estimate + 1] {
                let font = NSFont.systemFont(ofSize: size)
                let input = NSAttributedString(string: text, attributes: [.font: font])
                let setter = CTTypesetterCreateWithAttributedString(input)
                var rows: [DropEditTarget.Line] = []
                var offset = 0
                var widest: CGFloat = 0
                while offset < ns.length, rows.count < count {
                    let indent = offset == 0 ? prefix?.width ?? 0 : 0
                    guard indent < paragraph.width else { break }
                    let length = CTTypesetterSuggestLineBreak(setter, offset, paragraph.width - indent)
                    guard length > 0 else { break }
                    let span = NSRange(location: offset, length: length)
                    let end = ns.rangeOfCharacter(from: .whitespacesAndNewlines.inverted,
                                                  options: .backwards, range: span)
                    guard end.location != NSNotFound else { break }
                    let tail = ns.rangeOfComposedCharacterSequence(at: end.location)
                    let local = NSRange(location: offset, length: NSMaxRange(tail) - offset)
                    let line = CTTypesetterCreateLine(setter, CFRange(location: offset, length: local.length))
                    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
                    guard width > 0 else { break }
                    widest = max(widest, indent + width)
                    let row = CGRect(x: rect.minX + indent, y: top + CGFloat(rows.count) * advance,
                                     width: width, height: height)
                    rows.append(.init(rect: row, local: local, pointSize: size))
                    offset += length
                }
                let tolerance = prefix == nil ? max(3, rect.width * 0.12) : 2
                guard rows.count == count, offset == ns.length,
                      abs(widest - rect.width) <= tolerance else { continue }
                let error = abs(widest - rect.width) + abs(font.ascender - font.descender - height)
                if error < bestError {
                    bestError = error
                    if prefix == nil, abs(widest - rect.width) > 1 {
                        for i in rows.indices { rows[i].rect.size.width *= rect.width / widest }
                    }
                    best = rows
                }
            }
        }
        return best
    }
}

private extension CGRect {
    func containsRow(of other: CGRect) -> Bool {
        other.midY >= minY && other.midY < maxY
    }
}
