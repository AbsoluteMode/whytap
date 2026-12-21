import AppKit
import CoreText

// WHY: docs/decisions/2026-12-19-drop-edit.md
extension DropEditTarget {
    struct Line {
        var rect: CGRect
        /// UTF-16 range within the dictated fragment.
        var local: NSRange
        var resolvedFont: NSFont?
        var kern: CGFloat?
        var paragraphRow = 0
        var lineAdvance: CGFloat = 0
        var trailingWidth: CGFloat = 0
    }

    nonisolated static func font(from value: Any?) -> NSFont? {
        guard let info = value as? [String: Any], let size = (info["AXFontSize"] as? NSNumber)?.doubleValue,
              size.isFinite, size > 0, size < 512 else { return nil }
        return (info["AXFontName"] as? String).flatMap {
            $0.hasPrefix(".") ? nil : NSFont(name: $0, size: size)
        } ?? NSFont.systemFont(ofSize: size)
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
        return block.lines(for: text, style: field.attributes?(range))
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
                lines.append(Line(rect: rect, local: local))
                newLine = false
            } else {
                let i = lines.count - 1
                // Some editors return the entire field for every range.
                if lines[i].rect == rect { return nil }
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

    /// Reuse the full layout, including soft wraps, so narrowing the underline
    /// cannot change the measured baseline or light up a neighbouring line.
    func silkStrokes(in lines: [Line], changes: [NSRange]) -> [DropEditSilk.Stroke] {
        let ns = text as NSString
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(45))
        var result: [DropEditSilk.Stroke] = []
        for (index, line) in lines.enumerated() {
            let nextTop = index + 1 < lines.count ? lines[index + 1].rect.minY : nil
            for change in changes {
                if change.location >= NSMaxRange(line.local) { break }
                let span = NSIntersectionRange(change, line.local)
                guard span.length > 0 else { continue }
                guard result.count < 96, !Task.isCancelled, ContinuousClock.now < deadline else { return result }
                var rect = line.rect
                if span != line.local {
                    let part: CGRect
                    if let font = line.resolvedFont {
                        // Paragraph-only AX. Shape the *whole row* with the
                        // fitted tracking, including any leading indentation.
                        var attributes: [NSAttributedString.Key: Any] = [.font: font]
                        if let kern = line.kern { attributes[.kern] = kern }
                        let row = NSAttributedString(string: ns.substring(with: line.local), attributes: attributes)
                        let ct = CTLineCreateWithAttributedString(row)
                        let width = CTLineGetTypographicBounds(ct, nil, nil, nil)
                        guard width > 0 else { continue }
                        func offset(_ index: Int) -> CGFloat {
                            let x = CTLineGetOffsetForStringIndex(ct, index - line.local.location, nil)
                            return rect.minX + x * rect.width / width
                        }
                        let a = offset(span.location), b = offset(NSMaxRange(span))
                        part = CGRect(x: min(a, b), y: rect.minY, width: abs(b - a), height: rect.height)
                    } else {
                        let head = ns.rangeOfComposedCharacterSequence(at: span.location)
                        let tail = ns.rangeOfComposedCharacterSequence(at: NSMaxRange(span) - 1)
                        guard let left = boundsForCharacter(head),
                              let right = head == tail ? left : boundsForCharacter(tail),
                              rect.containsRow(of: left), rect.containsRow(of: right),
                              left != right || head == tail else { continue }
                        part = left.union(right)
                    }
                    let clip = rect.intersection(part)
                    guard !clip.isEmpty else { continue }
                    rect.origin.x = clip.minX
                    rect.size.width = clip.width
                }
                result.append(.init(rect: rect, nextTop: nextTop))
            }
        }
        return result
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
    // When the text and paragraph are clipped by a scrolling editor, one
    // inset disappears. Only trust the opposite edge if it still agrees with
    // the same paragraph's measured line spacing.
    private var clippedEdge: (top: Bool, advance: CGFloat, height: CGFloat)? {
        guard let prefix, let height = prefix.lineHeight else { return nil }
        let inset = (prefix.advance - height) / 2
        let above = rect.minY - paragraph.minY, below = paragraph.maxY - rect.maxY
        guard inset >= 1, (above == 0) != (below == 0),
              abs(max(above, below) - inset) <= 0.5 else { return nil }
        return (above == 0, prefix.advance, height)
    }

    /// Chromium without inline text boxes can expose only the union of the
    /// ink rows and the containing paragraph. Fit Core Text to both constraints.
    /// WHY: docs/decisions/2026-12-19-drop-edit.md
    func lines(for text: String, style: NSAttributedString? = nil) -> [DropEditTarget.Line] {
        let ns = text as NSString
        guard ns.length > 0, ns.length <= 4096, !rect.isEmpty, !rect.isInfinite,
              !paragraph.isEmpty, !paragraph.isInfinite,
              // A pre-wrap space can hang just past the paragraph edge.
              rect.minX >= paragraph.minX - 1, rect.maxX <= paragraph.maxX + 8,
              rect.minY >= paragraph.minY - 1, rect.maxY <= paragraph.maxY + 1,
              rect.width * rect.height <= 1_000_000 else { return [] }
        let leading = max(0, paragraph.height - rect.height)
        let clipped = clippedEdge
        // Resolve half-point rounding against the paragraph center.
        let top = max(rect.minY - 0.5, min(rect.minY + 0.5, paragraph.minY + leading / 2))
        let attributes = style?.string.utf16.elementsEqual(text.utf16) == true
            ? style?.attributes(at: 0, effectiveRange: nil) : nil
        let reported = DropEditTarget.font(from: attributes?[NSAttributedString.Key("AXFont")])
        let reportedKern = (attributes?[.kern] as? NSNumber)?.doubleValue
        let knownKern = reportedKern.flatMap { abs($0) <= 3 ? $0 : nil } ?? prefix?.kern
        let firstRow = (prefix?.rows ?? 1) - 1
        guard firstRow < 64 else { return [] }
        let preferred = prefix?.font ?? reported
        var best: [DropEditTarget.Line] = []
        var bestError = CGFloat.infinity
        // Every row except the last adds one full line advance. The last
        // contributes only its font height to the union of the ink rows.
        let likelyCount = paragraph.height / (leading + (preferred?.pointSize ?? 15) * 1.18)
        let counts = clipped != nil ? [64] : ((firstRow + 1)...min(64, firstRow + ns.length + 1)).sorted {
            abs(CGFloat($0) - likelyCount) < abs(CGFloat($1) - likelyCount)
        }
        // A very tall paragraph must not monopolize the main actor during
        // voice capture. Start at the most plausible line count.
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(28))
        for count in counts {
            let advance = clipped?.advance ?? (paragraph.height / CGFloat(count))
            let height = clipped?.height ?? (count == 1 ? rect.height : advance - leading)
            guard height >= 9, height <= 42 else { continue }
            if let prefix, abs(prefix.advance - advance) > 1 { continue }
            let estimate = (height / 1.18).rounded()
            // AX can return the CSS font size before zoom. Use it when it
            // agrees with the rendered height and the observed line breaks.
            var fonts = [NSFont]()
            if let preferred, abs(preferred.pointSize - estimate) <= 2 { fonts.append(preferred) }
            for delta: CGFloat in [0, -0.5, 0.5, -1, 1] {
                let font = NSFont.systemFont(ofSize: estimate + delta)
                if font != preferred { fonts.append(font) }
            }
            // Chromium can omit CSS letter spacing. Just a tenth of a point can
            // move an entire word, even if the longest row appears to fit.
            // Try small spacing adjustments at the measured size before
            // changing fonts. Reuse the fit when appending to this paragraph.
            var candidates = fonts.map { ($0, knownKern) }
            if knownKern == nil, let primary = fonts.first, ns.length >= 8 {
                let tracking: [CGFloat] = [-0.1, 0.1, -0.2, 0.2, -0.05, 0.05, -0.15, 0.15, -0.25, 0.25]
                candidates.insert(contentsOf: tracking.map { (primary, Optional($0)) }, at: 1)
            }
            for (font, kern) in candidates {
                if Task.isCancelled { return [] }
                if ContinuousClock.now >= deadline { return best }
                var style: [NSAttributedString.Key: Any] = [.font: font]
                if let kern { style[.kern] = kern }
                let input = NSAttributedString(string: text, attributes: style)
                let setter = CTTypesetterCreateWithAttributedString(input)
                var rows: [DropEditTarget.Line] = []
                var offset = 0, rowIndex = firstRow
                var widest = prefix?.rect.width ?? 0
                var widestWithSpaces = widest
                var indent = prefix?.lastWidth ?? 0
                // Core Text sees only the newly dictated suffix. If the
                // first word wraps as a unit, leave the prior line untouched.
                if let prefix, prefix.endsInSpace || text.first?.isWhitespace == true {
                    let start = ns.rangeOfCharacter(from: .whitespacesAndNewlines.inverted)
                    guard start.location != NSNotFound else { return [] }
                    let rest = NSRange(location: start.location, length: ns.length - start.location)
                    let space = ns.rangeOfCharacter(from: .whitespacesAndNewlines, range: rest)
                    let length = space.location == NSNotFound ? ns.length : space.location
                    let word = CTTypesetterCreateLine(setter, CFRange(location: 0, length: length))
                    if indent + CTLineGetTypographicBounds(word, nil, nil, nil) > paragraph.width {
                        // A separator before the wrapped word can still
                        // widen the previous row's accessibility frame.
                        if start.location > 0 {
                            let gap = CTTypesetterCreateLine(setter, CFRange(location: 0, length: start.location))
                            let end = indent + CTLineGetTypographicBounds(gap, nil, nil, nil)
                            widestWithSpaces = max(widestWithSpaces, end)
                        }
                        rowIndex += 1
                        offset = start.location
                        indent = 0
                    }
                }
                while offset < ns.length, rowIndex < count, indent < paragraph.width {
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
                    // A browser can count a hanging space at every soft break.
                    // Measure both layouts without extending the underline.
                    var trailing: CGFloat = 0
                    if local.length < length,
                       ns.rangeOfCharacter(from: .newlines, range: span).location == NSNotFound {
                        let full = CTTypesetterCreateLine(setter, CFRange(location: offset, length: length))
                        trailing = max(0, CTLineGetTypographicBounds(full, nil, nil, nil) - width)
                    }
                    let visible = indent + width
                    widest = max(widest, visible)
                    widestWithSpaces = max(widestWithSpaces, visible + trailing)
                    let row = CGRect(x: rect.minX + indent, y: top + CGFloat(rowIndex) * advance,
                                     width: width, height: height)
                    rows.append(.init(rect: row, local: local, resolvedFont: font, kern: kern,
                                      paragraphRow: rowIndex, lineAdvance: advance,
                                      trailingWidth: NSMaxRange(span) == ns.length ? trailing : 0))
                    offset += length
                    rowIndex += 1
                    indent = 0
                }
                guard offset == ns.length, !rows.isEmpty else { continue }
                if let clipped {
                    // The clipped paragraph height counts visible rows only.
                    // Lay out the entire suffix at its previous line advance,
                    // then anchor it to the edge that remains in view.
                    let fullHeight = CGFloat(rowIndex) * advance
                    guard fullHeight > paragraph.height, font == preferred else { continue }
                    let origin = clipped.top ? paragraph.maxY - fullHeight : paragraph.minY
                    for i in rows.indices {
                        rows[i].rect.origin.y = origin + (advance - height) / 2
                            + CGFloat(rows[i].paragraphRow) * advance
                    }
                    return rows
                }
                let tolerance = prefix == nil ? min(6, max(3, rect.width * 0.02)) : 2
                // Scroll containers clip even a fractional hanging space.
                if rect.maxX == paragraph.maxX, widest <= rect.width {
                    widestWithSpaces = min(widestWithSpaces, rect.width)
                }
                if ceil(widestWithSpaces) == rect.width ||
                    abs(widestWithSpaces - rect.width) < abs(widest - rect.width) {
                    widest = widestWithSpaces
                }
                guard rowIndex == count, abs(widest - rect.width) <= tolerance else { continue }
                // AX reports the enclosing pixel. A 305.8 pt row fits a
                // 306 pt frame, whereas 306.3 pt spills into the next pixel.
                let matchesWidth = ceil(widest) == rect.width || abs(widest - rect.width) < 0.01
                let error = (matchesWidth ? 0 : abs(widest - rect.width) + 1)
                    + abs(font.ascender - font.descender - height)
                    + (preferred != nil && preferred != font ? 1 : 0)
                if error < bestError {
                    bestError = error
                    if prefix == nil, abs(widest - rect.width) > 1 {
                        for i in rows.indices { rows[i].rect.size.width *= rect.width / widest }
                    }
                    best = rows
                    if matchesWidth, font == fonts.first, abs(font.ascender - font.descender - height) < 1 { return best }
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
