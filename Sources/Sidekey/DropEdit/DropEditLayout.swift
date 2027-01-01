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
        var leadingWidth: CGFloat = 0
        var windowed = false

        /// Shared paragraph constraints, stored on the first fitted row only.
        var wordFit: WordFit?

        struct WordFit {
            let font: NSFont
            let paragraphWidth: CGFloat
            let inkWidth: CGFloat

            /// WHY: docs/decisions/2026-12-22-drop-edit-lines.md
            /// A zoomed page and a larger native font may have the same
            /// wraps and AX frame but different advances *inside* each row.
            /// Verify the alternate against every existing break, including
            /// hanging spaces, before using it for individual words only.
            func metrics(for text: String, lines: [Line],
                         until deadline: ContinuousClock.Instant) -> (font: NSFont, kern: CGFloat)? {
                func matches(_ font: NSFont, kern: CGFloat) -> Bool {
                    guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
                    let zoom = CTFontGetMatrix(font).a
                    let width = floor(paragraphWidth / zoom) * zoom
                    let length = text.utf16.count
                    let input = NSAttributedString(string: text, attributes: [.font: font, .kern: kern])
                    let setter = CTTypesetterCreateWithAttributedString(input)
                    var widest: CGFloat = 0
                    for (index, line) in lines.enumerated() {
                        guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
                        let start = line.local.location
                        let end = index + 1 < lines.count ? lines[index + 1].local.location : length
                        let count = CTTypesetterSuggestLineBreak(setter, start, width)
                        guard start + count == end else { return false }
                        let row = CTTypesetterCreateLine(setter, CFRange(location: start, length: count))
                        widest = max(widest, CTLineGetTypographicBounds(row, nil, nil, nil))
                    }
                    return ceil(widest) == inkWidth
                }
                let spacings: [CGFloat] = [-0.01, -0.015, -0.005, 0.0025]
                for spacing in spacings {
                    let kern = font.pointSize * spacing
                    guard matches(font, kern: kern) else { continue }
                    // When the unscaled face at the same point size also
                    // fits, the AX frames cannot resolve the optical size.
                    let native = NSFont.systemFont(ofSize: font.pointSize)
                    guard !spacings.contains(where: { matches(native, kern: native.pointSize * $0) }),
                          ContinuousClock.now < deadline else { return nil }
                    return (font, kern)
                }
                return nil
            }
        }

        /// Keep the separator in layout and UTF-16 offsets. Draw from the
        /// first letter, including when Silk covers this entire row.
        var inkRect: CGRect {
            guard leadingWidth > 0, leadingWidth < rect.width else { return rect }
            return CGRect(x: rect.minX + leadingWidth, y: rect.minY,
                          width: rect.width - leadingWidth, height: rect.height)
        }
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
        if terminalRowEnds == nil, range.length <= 768,
           let lines = await measuredLines(until: start.advanced(by: .milliseconds(220))) {
            return lines
        }
        guard !Task.isCancelled else { return [] }
        let coarse = await coarseLines(until: start.advanced(by: .milliseconds(350)))
        guard coarse.isEmpty, !Task.isCancelled, let block = textBlock?() else { return coarse }
        let rows = await block.fit(text, style: field.attributes?(range))
        guard !Task.isCancelled else { return [] }
        return scroll.position(rows, in: block)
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
        let start = ContinuousClock.now
        let deadline = start.advanced(by: .milliseconds(45))
        lazy var metrics = lines.first?.wordFit?.metrics(
            for: text, lines: lines, until: start.advanced(by: .milliseconds(8))
        )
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
                        var attributes: [NSAttributedString.Key: Any] = [.font: metrics?.font ?? font]
                        if let kern = metrics?.kern ?? line.kern { attributes[.kern] = kern }
                        let row = NSAttributedString(string: ns.substring(with: line.local), attributes: attributes)
                        let ct = CTLineCreateWithAttributedString(row)
                        let width = CTLineGetTypographicBounds(ct, nil, nil, nil)
                        guard width > 0 else { continue }
                        func offset(_ index: Int) -> CGFloat {
                            let x = CTLineGetOffsetForStringIndex(ct, index - line.local.location, nil)
                            // A verified zoom fit gives offsets in screen points.
                            // Scaling them to the native estimate would undo the correction.
                            return rect.minX + (metrics == nil ? x * rect.width / width : x)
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
                let ink = line.inkRect.intersection(rect)
                guard !ink.isEmpty else { continue }
                result.append(.init(rect: ink, nextTop: nextTop))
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
        let frame = field.frame?().flatMap { $0.isEmpty || $0.isInfinite ? nil : $0 }
        if let frame, start.maxY < frame.minY - start.height {
            // Skip entire invisible rows. Keep a row above the clip for a
            // fractional scroll. All offsets remain relative to the draft.
            var high = range.length
            while cursor < high {
                await Task.yield()
                guard !Task.isCancelled, ContinuousClock.now < deadline else { return [] }
                let glyph = ns.rangeOfComposedCharacterSequence(at: (cursor + high) / 2)
                guard let rect = field.bounds(NSRange(location: range.location + glyph.location, length: glyph.length)),
                      rect.height > 0 else { return [] }
                if rect.maxY < frame.minY - start.height { cursor = NSMaxRange(glyph) }
                else { high = glyph.location }
            }
        }
        let skipped = cursor > 0
        while cursor < range.length && lines.count < 256 {
            await Task.yield()
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return [] }
            let begin = ns.rangeOfCharacter(from: .whitespacesAndNewlines.inverted,
                                             range: NSRange(location: cursor, length: range.length - cursor))
            guard begin.location != NSNotFound else { return lines }
            let firstGlyph = ns.rangeOfComposedCharacterSequence(at: begin.location)
            guard let head = boundsForCharacter(firstGlyph) else { return [] }
            if let frame, head.minY > frame.maxY + head.height {
                if !lines.isEmpty { lines[0].windowed = true }
                return lines
            }
            var low = NSMaxRange(firstGlyph), high = range.length
            // Terminal has already verified these breaks at the paste.
            // Measure the first and last glyph of each row directly.
            if let end = terminalRowEnds?.first(where: { $0 >= low }) {
                low = end
                high = end
            }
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
            lines.append(Line(rect: head.union(end), local: NSUnionRange(firstGlyph, lastGlyph), windowed: skipped))
            cursor = low
        }
        return cursor == range.length ? lines : []
    }
}

extension DropEditTarget.TextBlock {
    /// A single Core Text pass on a large draft can exceed the short
    /// main-thread budget. Only immutable layout inputs cross this boundary.
    nonisolated func fit(_ text: String, style: NSAttributedString?) async -> [DropEditTarget.Line] {
        lines(for: text, style: style, budget: text.utf16.count > 4096 ? .milliseconds(160) : .milliseconds(28))
    }

    /// A short, manually typed suffix can move the caret without changing
    /// either AX frame. Reuse the measured row only if it still fits.
    func extending(_ old: Prefix, by gap: String) -> Prefix? {
        guard let font = old.font, !gap.contains(where: { $0.isNewline || $0 == "\t" }) else { return nil }
        var style: [NSAttributedString.Key: Any] = [.font: font]
        if let kern = old.kern { style[.kern] = kern }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: gap, attributes: style))
        let width = old.lastWidth + CTLineGetTypographicBounds(line, nil, nil, nil)
        guard width <= paragraph.width, abs(max(old.rect.width, width) - rect.width) <= 1 else { return nil }
        return Prefix(length: old.length + gap.utf16.count, rect: rect, paragraph: paragraph,
                      rows: old.rows, lastWidth: width, font: font, kern: old.kern,
                      endsInSpace: gap.last?.isWhitespace == true, lineAdvance: old.advance, lineHeight: old.lineHeight)
    }

    // When the text and paragraph are clipped by a scrolling editor, one
    // inset disappears. Only trust the opposite edge if it still agrees with
    // the same paragraph's measured line spacing.
    private var clippedEdge: (top: Bool, advance: CGFloat, height: CGFloat)? {
        let above = rect.minY - paragraph.minY, below = paragraph.maxY - rect.maxY
        guard let advance = prefix?.advance ?? blankLineAdvance, (9...60).contains(advance) else { return nil }
        if above == 0, below == 0 {
            guard paragraph.height > advance, blankLineAdvance != nil || prefix?.lineHeight != nil else { return nil }
            // Both insets disappeared. Never fit a smaller face to the
            // visible height. Use the verified line advance from before paste.
            let size = (advance * 0.68).rounded()
            let font = NSFont.systemFont(ofSize: size)
            let height = prefix?.lineHeight ?? (font.ascender - font.descender).rounded()
            return (true, advance, height)
        }
        guard above == 0 || below == 0 else { return nil }
        let inset = max(above, below)
        guard inset >= 1 else { return nil }
        let height = prefix?.lineHeight ?? (advance - 2 * inset)
        let expected = (advance - height) / 2
        if abs(inset - expected) > 0.5 {
            // Chromium rounds opposite halves of an odd leading in
            // different directions. Combine the exposed top and bottom
            // only when the previous paragraph was itself clipped.
            guard let prefix, CGFloat(prefix.rows) * advance > prefix.paragraph.height,
                  abs(inset - expected) <= 1 else { return nil }
            let other = above == 0 ? prefix.rect.minY - prefix.paragraph.minY
                                   : prefix.paragraph.maxY - prefix.rect.maxY
            guard other == expected else { return nil }
            return (above == 0, advance, advance - inset - other)
        }
        return (above == 0, advance, height)
    }

    // WHY: docs/decisions/2026-12-22-drop-edit-lines.md
    private func typefaces(advance: CGFloat, height: CGFloat, clippedAtTop: Bool?,
                           preferred: NSFont?) -> [NSFont] {
        let estimate = (height / 1.18).rounded()
        var fonts = [NSFont]()
        if let preferred, abs(preferred.pointSize - estimate) <= 2 { fonts.append(preferred) }
        // Reuse the fitted font. Keeping the same X offset but changing
        // glyph metrics can silently pull a word back to the previous row.
        if prefix?.font != nil { return fonts }

        // Common body text uses a line height near 1.45 times its size.
        // This only orders candidates. The measured frames decide the fit.
        let bodyRatio: CGFloat = 0.68
        if let clippedAtTop {
            // A clipped edge hides the odd pixel of leading. Either
            // neighbouring size can account for the surviving inset.
            let alternate = ((height + (clippedAtTop ? -1 : 1)) / 1.18).rounded()
            let sizes = [estimate, alternate].sorted { abs($0 - advance * bodyRatio) < abs($1 - advance * bodyRatio) }
            for size in sizes where size != fonts.last?.pointSize {
                fonts.append(NSFont.systemFont(ofSize: size))
            }
        } else if fonts.isEmpty {
            // Chromium can round ascent and descent separately. Both 15
            // and 16 pt can then occupy 18 pt of ink. Try the size closest
            // to the measured line spacing first and still check the width.
            let primary = NSFont.systemFont(ofSize: estimate)
            let sizes = [estimate - 1, estimate, estimate + 1]
            fonts = sizes.map { NSFont.systemFont(ofSize: $0) }.filter {
                $0.ascender.rounded() - $0.descender.rounded() == height
            }.sorted { abs($0.pointSize - advance * bodyRatio) < abs($1.pointSize - advance * bodyRatio) }
            if !fonts.contains(primary) { fonts.append(primary) }
        }
        // A zoomed web page preserves the original optical size. Try common
        // scales only when they explain an even CSS line height and the
        // measured text height. A larger system font has different widths.
        for scale: CGFloat in [0.9, 1.1, 1.25, 1.5, 0.8] {
            let natural = advance / scale
            guard abs((natural / 2).rounded() * 2 - natural) < 0.01 else { continue }
            let size = (natural * bodyRatio).rounded()
            guard (12...24).contains(size), abs(size * scale * 1.18 - height) < 1 else { continue }
            var transform = CGAffineTransform(scaleX: scale, y: scale)
            fonts.append(CTFontCreateCopyWithAttributes(NSFont.systemFont(ofSize: size),
                                                        0, &transform, nil) as NSFont)
        }
        return fonts
    }

    /// Chromium without inline text boxes can expose only the union of the
    /// ink rows and the containing paragraph. Fit Core Text to both constraints.
    /// WHY: docs/decisions/2026-12-19-drop-edit.md
    func lines(for text: String, style: NSAttributedString? = nil,
               budget: Duration = .milliseconds(28)) -> [DropEditTarget.Line] {
        let ns = text as NSString
        guard ns.length > 0, ns.length <= 32_000, !rect.isEmpty, !rect.isInfinite,
              !paragraph.isEmpty, !paragraph.isInfinite,
              // A pre-wrap space can hang just past the paragraph edge.
              rect.minX >= paragraph.minX - 1, rect.maxX <= paragraph.maxX + 8,
              rect.minY >= paragraph.minY - 1, rect.maxY <= paragraph.maxY + 1 else { return [] }
        // After a <br> the last leaf has its own text frame but shares
        // the parent with earlier rows. Fit only that leaf's line boxes.
        if let prefix, (9...60).contains(prefix.advance),
           rect.minY - paragraph.minY >= prefix.advance {
            let skip = floor((rect.minY - paragraph.minY) / prefix.advance) * prefix.advance
            let rest = CGRect(x: paragraph.minX, y: paragraph.minY + skip,
                              width: paragraph.width, height: paragraph.height - skip)
            guard rest.minY > paragraph.minY, !rest.isEmpty else { return [] }
            return Self(rect: rect, paragraph: rest, prefix: prefix, isCodex: isCodex)
                .lines(for: text, style: style, budget: budget)
        }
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
        let rowLimit = 1024
        guard firstRow < rowLimit else { return [] }
        let preferred = prefix?.font ?? reported
        var best: [DropEditTarget.Line] = []
        var bestError = CGFloat.infinity
        // Every row except the last adds one full line advance. The last
        // contributes only its font height to the union of the ink rows.
        let likelyCount = paragraph.height / (prefix?.advance ?? blankLineAdvance
            ?? (leading + (preferred?.pointSize ?? 15) * 1.18))
        let counts = clipped != nil ? [rowLimit] : ((firstRow + 1)...min(rowLimit, firstRow + ns.length + 1)).sorted {
            abs(CGFloat($0) - likelyCount) < abs(CGFloat($1) - likelyCount)
        }
        // A very tall paragraph must not monopolize the main actor during
        // voice capture. Start at the most plausible line count.
        let deadline = ContinuousClock.now.advanced(by: budget)
        for count in counts {
            let advance = clipped?.advance ?? (paragraph.height / CGFloat(count))
            let height = clipped?.height ?? (count == 1 ? rect.height : advance - leading)
            guard height >= 9, height <= 42 else { continue }
            if let prefix, abs(prefix.advance - advance) > 1 { continue }
            var fonts = typefaces(advance: advance, height: height, clippedAtTop: clipped?.top,
                                  preferred: preferred)
            var candidates: [(NSFont, CGFloat?)] = []
            if reportedKern == nil, ns.length >= 8 {
                // A relative CSS letter-spacing of -0.01em differs from a
                // rounded point adjustment enough to wrap a whole word.
                candidates = fonts.flatMap { font in
                    [(font, knownKern), (font, -font.pointSize / 100), (font, -font.pointSize * 0.015)]
                }
                // On reduced pages a small positive CSS spacing can fit
                // the same frame as a wider native font with other wraps.
                // Try it before the absolute steps start at 0.05 pt.
                for font in fonts where CTFontGetMatrix(font).a < 1 {
                    candidates.append((font, font.pointSize * 0.0025))
                }
                let tracking: [CGFloat] = [-0.1, 0.1, -0.2, 0.2, -0.05, 0.05, -0.15, 0.15, -0.25, 0.25]
                for font in fonts where CTFontGetMatrix(font).isIdentity {
                    candidates.append(contentsOf: tracking.map { (font, Optional($0)) })
                }
            } else {
                candidates = fonts.map { ($0, knownKern) }
            }
            if isCodex, preferred == nil, reportedKern == nil,
               advance == 15, (11...14).contains(height) {
                // In the compact composer several faces can match a clipped
                // widest row. Try the fractional body metrics before shrinking
                // the font to the visible height. Both still need a width fit.
                // WHY: docs/decisions/2026-12-26-drop-edit-scroll.md
                let body = NSFont.systemFont(ofSize: advance * 0.75)
                var scale = CGAffineTransform(scaleX: 0.8, y: 0.8)
                let reduced = CTFontCreateCopyWithAttributes(NSFont.systemFont(ofSize: 14),
                                                             0, &scale, nil) as NSFont
                fonts.insert(contentsOf: [body, reduced], at: 0)
                candidates.insert(contentsOf: [(body, -body.pointSize * 0.015),
                                                (reduced, reduced.pointSize * 0.0025)], at: 0)
            }
            if prefix?.font == nil {
                let estimate = (height / 1.18).rounded()
                for delta: CGFloat in [0, -0.5, 0.5, -1, 1] {
                    let font = NSFont.systemFont(ofSize: estimate + delta)
                    if !fonts.contains(font) { candidates.append((font, knownKern)) }
                }
            }
            // A different row may now be widest. Prefer the previous fit
            // only if it can explain the new paragraph as well.
            if let prior = beforeAppend, prior.advance == advance, prior.lineHeight == height,
               let font = prior.font, fonts.contains(font), reportedKern == nil {
                candidates.insert((font, prior.kern), at: 0)
            }
            for (font, kern) in candidates {
                if Task.isCancelled { return [] }
                if ContinuousClock.now >= deadline { return best }
                // AX encloses the zoomed paragraph in whole points. Restore
                // the CSS pixel boundary before deciding where to wrap.
                let zoom = CTFontGetMatrix(font).a
                var lineWidth = zoom == 1 ? paragraph.width : floor(paragraph.width / zoom) * zoom
                // With a hanging space Chromium can keep the final word
                // even when Core Text measures it one layout unit wider.
                if rect.maxX > paragraph.maxX { lineWidth += 1.0 / 64 }
                var style: [NSAttributedString.Key: Any] = [.font: font]
                if let kern { style[.kern] = kern }
                let input = NSAttributedString(string: text, attributes: style)
                // Very long unbroken paragraphs can lose glyph advances
                // in Core Text. Restart at a measured row boundary and
                // keep the local typesetter offsets out of the edit range.
                var base = 0
                var limit = 0
                func typesetter(from offset: Int, length: Int = 4096) -> CTTypesetter {
                    base = offset
                    limit = min(input.length, offset + length)
                    if offset == 0, limit == input.length { return CTTypesetterCreateWithAttributedString(input) }
                    limit = NSMaxRange(ns.rangeOfComposedCharacterSequence(at: limit - 1))
                    let slice = input.attributedSubstring(from: NSRange(location: offset, length: limit - offset))
                    return CTTypesetterCreateWithAttributedString(slice)
                }
                var setter = typesetter(from: 0)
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
                    if length > limit { setter = typesetter(from: 0, length: length) }
                    let word = CTTypesetterCreateLine(setter, CFRange(location: 0, length: length))
                    if indent + CTLineGetTypographicBounds(word, nil, nil, nil) > lineWidth {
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
                while offset < ns.length, rowIndex < count, indent < lineWidth {
                    if rowIndex.isMultiple(of: 32), ContinuousClock.now >= deadline { return best }
                    if limit < input.length, limit - offset < 1024 { setter = typesetter(from: offset) }
                    var length = CTTypesetterSuggestLineBreak(setter, offset - base, lineWidth - indent)
                    if offset + length == limit, limit < input.length {
                        setter = typesetter(from: offset, length: input.length - offset)
                        length = CTTypesetterSuggestLineBreak(setter, 0, lineWidth - indent)
                    }
                    guard length > 0 else { break }
                    let span = NSRange(location: offset, length: length)
                    let end = ns.rangeOfCharacter(from: .whitespacesAndNewlines.inverted,
                                                  options: .backwards, range: span)
                    guard end.location != NSNotFound else { break }
                    let tail = ns.rangeOfComposedCharacterSequence(at: end.location)
                    let local = NSRange(location: offset, length: NSMaxRange(tail) - offset)
                    let line = CTTypesetterCreateLine(setter, CFRange(location: offset - base, length: local.length))
                    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
                    guard width > 0 else { break }
                    // A browser can count a hanging space at every soft break.
                    // Measure both layouts without extending the underline.
                    var trailing: CGFloat = 0
                    if local.length < length,
                       ns.rangeOfCharacter(from: .newlines, range: span).location == NSNotFound {
                        let full = CTTypesetterCreateLine(setter, CFRange(location: offset - base, length: length))
                        trailing = max(0, CTLineGetTypographicBounds(full, nil, nil, nil) - width)
                    }
                    let start = ns.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: local)
                    let leading = start.location > offset
                        ? CTLineGetOffsetForStringIndex(line, start.location - base, nil) : 0
                    let visible = indent + width
                    widest = max(widest, visible)
                    widestWithSpaces = max(widestWithSpaces, visible + trailing)
                    let row = CGRect(x: rect.minX + indent, y: top + CGFloat(rowIndex) * advance,
                                     width: width, height: height)
                    rows.append(.init(rect: row, local: local, resolvedFont: font, kern: kern,
                                      paragraphRow: rowIndex, lineAdvance: advance,
                                      trailingWidth: NSMaxRange(span) == ns.length ? trailing : 0,
                                      leadingWidth: leading))
                    offset += length
                    rowIndex += 1
                    indent = 0
                }
                guard offset == ns.length, !rows.isEmpty else { continue }
                // Only a fresh row can disambiguate inherited tracking
                // without invalidating the saved horizontal offset.
                if let prefix, prefix.font != nil, kern != knownKern, rows.first?.paragraphRow == firstRow {
                    continue
                }
                if let clipped {
                    // The clipped paragraph height counts visible rows only.
                    // Lay out the entire suffix at its previous line advance,
                    // then anchor it to the edge that remains in view.
                    let fullHeight = CGFloat(rowIndex) * advance
                    guard fullHeight > paragraph.height else { continue }
                    let origin = clipped.top ? paragraph.maxY - fullHeight : paragraph.minY
                    for i in rows.indices {
                        rows[i].rect.origin.y = origin + (advance - height) / 2
                            + CGFloat(rows[i].paragraphRow) * advance
                    }
                    if prefix?.font == font { return rows }
                } else if rowIndex != count { continue }
                let tolerance = prefix == nil ? min(6, max(3, rect.width * 0.02)) : 2
                // Scroll containers clip even a fractional hanging space.
                if rect.maxX == paragraph.maxX, widest <= rect.width {
                    widestWithSpaces = min(widestWithSpaces, rect.width)
                }
                // Allow a subpixel rounding difference of one layout unit.
                // Prefer a pre-wrap match over an equally plausible fit that
                // uses the hanging space to enlarge every letter.
                let matchesSpaces = ceil(widestWithSpaces) == rect.width || abs(widestWithSpaces - rect.width) < 0.02
                if matchesSpaces ||
                    abs(widestWithSpaces - rect.width) < abs(widest - rect.width) {
                    widest = widestWithSpaces
                }
                guard abs(widest - rect.width) <= tolerance else { continue }
                // AX reports the enclosing pixel. A 305.8 pt row fits a
                // 306 pt frame, whereas 306.3 pt spills into the next pixel.
                let matchesWidth = ceil(widest) == rect.width || abs(widest - rect.width) < 0.02
                let error = (matchesWidth ? 0 : abs(widest - rect.width) + 1)
                    + (matchesSpaces ? 0 : 0.25)
                    + abs(font.ascender - font.descender - height)
                    + (preferred != nil && preferred != font ? 1 : 0)
                if error < bestError {
                    bestError = error
                    if prefix == nil, rows.count == 1, abs(widest - rect.width) > 1 {
                        rows[0].rect.size.width *= rect.width / widest
                        rows[0].leadingWidth *= rect.width / widest
                    }
                    // Keep the current geometry for the full underline. Only
                    // reconsider the optical size when AX omitted the style
                    // and the zoomed face better explains the measured height.
                    if rows.count > 1, clipped == nil, prefix == nil, reported == nil, reportedKern == nil,
                       CTFontGetMatrix(font).isIdentity, rect.maxX != paragraph.maxX,
                       let scaled = fonts.first(where: {
                           CTFontGetMatrix($0).a > 1 &&
                               abs($0.ascender - $0.descender - height) < abs(font.ascender - font.descender - height)
                       }) {
                        rows[0].wordFit = .init(font: scaled, paragraphWidth: paragraph.width, inkWidth: rect.width)
                    }
                    best = rows
                    if matchesWidth, fonts.contains(font), matchesSpaces || prefix != nil { return best }
                }
            }
            // Once the measured line spacing fits the whole paragraph and
            // the text fits its width, a closer width on a different row
            // count would move the underline through the middle of letters.
            if clipped == nil, prefix == nil, let blankLineAdvance,
               abs(advance - blankLineAdvance) < 0.01, !best.isEmpty { return best }
        }
        return best
    }
}

private extension CGRect {
    func containsRow(of other: CGRect) -> Bool {
        other.midY >= minY && other.midY < maxY
    }
}
