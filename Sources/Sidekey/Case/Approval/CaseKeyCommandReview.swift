import AppKit
import SwiftUI

/// A match is a literal identifier in the supplied command, not proof that
/// the command reads a variable. No command, files or environment are opened.
struct CaseCommandMentions {
    struct Match: Equatable {
        let name: String
        let range: NSRange
        let line: Int
    }

    let text: String
    let matches: [Match]
    let lineStarts: [Int]

    // A single linear pass, independent of the number of requested keys.
    // NSString ranges are UTF-16, just like TextKit's storage and selection.
    private static let tokens = try! NSRegularExpression(
        pattern: #"[\p{L}\p{M}\p{N}\p{Pc}]+|\r\n|[\n\r\u0085\u2028\u2029]"#
    )

    init(command: String, keyNames: [String]) {
        text = command
        let source = command as NSString
        // Swift String equality folds canonically equivalent characters
        // (for example, the Kelvin sign and K). Identifiers must be literal.
        let names = Set(keyNames.map { Data($0.utf8) })
        var starts = [0]
        var entries = [Match]()
        Self.tokens.enumerateMatches(in: command, range: NSRange(location: 0, length: source.length)) { result, _, _ in
            guard let range = result?.range else { return }
            let token = source.substring(with: range)
            if token.first?.isNewline == true { starts.append(NSMaxRange(range)) }
            else if names.contains(Data(token.utf8)) {
                entries.append(Match(name: token, range: range, line: starts.count))
            }
        }
        matches = entries
        lineStarts = starts
    }
}

struct CaseKeyCommandReview: View {
    let request: CaseApprovalRequest
    let deadline: Date?
    let limit: CGFloat
    @State private var document: CaseCommandMentions?
    @State private var index = 0
    @FocusState private var focused: Int?

    var body: some View {
        // Preserve the decision rows and at least one full line of code
        // when a long scope or a nearby answer leaves little screen height.
        let compact = limit < 100
        return VStack(alignment: .leading, spacing: compact ? 3 : 6) {
            if let document {
                let count = document.matches.count
                let multiline = document.lineStarts.count > 1
                HStack(spacing: 3) {
                    Label(compact && count == 0 ? "No matching key names" : "Command", systemImage: "terminal")
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    Spacer(minLength: 0)
                    if count > 1 {
                        ViewThatFits(in: .horizontal) {
                            Text("\(index + 1)/\(count) matches").fixedSize()
                            Text("\(index + 1)/\(count)").fixedSize()
                        }
                        .monospacedDigit()
                        .accessibilityLabel("Match \(index + 1) of \(count)")
                        step(-1, count: count)
                        step(1, count: count)
                    }
                    if let deadline { Text(deadline, style: .timer).monospacedDigit().fixedSize() }
                }
                .font(.system(size: 11, weight: .semibold))
                .frame(height: 20)
                .foregroundStyle(.white.opacity(0.82))
                Divider()
                CaseCommandText(document: document, index: index,
                                limit: min(152, max(24, limit - (multiline || count == 0 ? 72 : 48))))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !compact && (multiline || count == 0) {
                    Divider()
                    HStack(spacing: 4) {
                        if document.matches.indices.contains(index) {
                            let match = document.matches[index]
                            // The full name is visible in the header and in
                            // the code. Repeat it here only when it also fits.
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 4) {
                                    Text(verbatim: match.name).fixedSize()
                                    Text("· line \(match.line)").fixedSize()
                                    Spacer(minLength: 0)
                                    Text("\(document.lineStarts.count) lines")
                                        .foregroundStyle(.white.opacity(0.72))
                                        .fixedSize()
                                }
                                Text("Match on line \(match.line) of \(document.lineStarts.count)")
                            }
                        } else {
                            Text("No matching key names in this command")
                                .foregroundStyle(.white.opacity(0.76))
                                .minimumScaleFactor(0.85)
                        }
                    }
                    .lineLimit(1)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(nsColor: CaseCommandTextView.accent))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 3 : 8)
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(0.08)).allowsHitTesting(false)
        }
        .onAppear {
            if document == nil {
                document = CaseCommandMentions(command: request.command, keyNames: request.keyNames)
            }
        }
        .accessibilityIdentifier("case.approval.command")
    }

    private func step(_ delta: Int, count: Int) -> some View {
        Button {
            index = (index + delta + count) % count
        } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .frame(width: 21, height: 22)
                .contentShape(Rectangle())
        }
        .focused($focused, equals: delta)
        .buttonStyle(CapsuleControlStyle(kind: .text, focused: focused == delta))
        .accessibilityLabel(delta < 0 ? "Previous match" : "Next match")
        .accessibilityIdentifier(delta < 0 ? "case.approval.previous" : "case.approval.next")
    }
}

/// A new prompt is a new view (.id(promptSerial)). The time label and
/// keyboard hints can refresh without re-tokenizing or moving the viewport.
private struct CaseCommandText: NSViewRepresentable {
    let document: CaseCommandMentions
    let index: Int
    let limit: CGFloat

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let code = CaseCommandTextView(usingTextLayoutManager: false)
        scroll.documentView = code
        code.configure(document)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? CaseCommandTextView)?.reveal(index)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 60,
              let code = scroll.documentView as? CaseCommandTextView else { return nil }
        return CGSize(width: width, height: min(limit, code.height(for: width)))
    }
}

/// A read-only literal text surface. Syntax colors are decoration only, never
/// shell parsing. Nothing is evaluated, linkified, logged or read from disk.
final class CaseCommandTextView: NSTextView {
    static let accent = NSColor(srgbRed: 1, green: 0.86, blue: 0.57, alpha: 1)
    private var document: CaseCommandMentions?
    private var gutter: CGFloat = 0
    private var selected: CaseCommandMentions.Match?
    private var measuredWidth: CGFloat = 0

    func configure(_ document: CaseCommandMentions) {
        self.document = document
        drawsBackground = false
        isEditable = false
        isSelectable = false
        isRichText = false
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = false
        textContainer?.heightTracksTextView = false
        isHorizontallyResizable = false
        isVerticallyResizable = false
        setAccessibilityLabel("Command")
        if document.lineStarts.count > 1 {
            gutter = CGFloat(max(2, String(document.lineStarts.count).count)) * 7 + 14
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = gutter
        paragraph.headIndent = gutter
        paragraph.lineBreakMode = .byCharWrapping
        paragraph.minimumLineHeight = 19
        let text = NSMutableAttributedString(string: document.text, attributes: [
            .paragraphStyle: paragraph, .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor(white: 0.93, alpha: 1), .ligature: 0
        ])
        Self.tintSyntax(text)
        for match in document.matches {
            text.addAttribute(.foregroundColor, value: Self.accent, range: match.range)
        }
        textStorage?.setAttributedString(text)
    }

    private static let tokens = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*[a-zA-Z0-9_./-]+|"[^"\r\n]*"|'[^'\r\n]*'|--?[a-zA-Z][\w-]*|\b(?:import|from|if|else|for|in|return|const|let|var|def|function|export)\b|\b\d+\b"#
    )

    private static func tintSyntax(_ text: NSMutableAttributedString) {
        let source = text.string as NSString
        let blue = NSColor(srgbRed: 0.62, green: 0.83, blue: 1, alpha: 1)
        let mint = NSColor(srgbRed: 0.67, green: 0.88, blue: 0.8, alpha: 1)
        let lavender = NSColor(srgbRed: 0.79, green: 0.71, blue: 0.98, alpha: 1)
        tokens.enumerateMatches(in: source as String, range: NSRange(location: 0, length: text.length)) { result, _, _ in
            guard let range = result?.range else { return }
            let word = source.substring(with: range).trimmingCharacters(in: .whitespaces)
            let color: NSColor
            switch word.first {
            case "\"", "'": color = mint
            case "-": color = lavender
            default:
                switch word {
                case "import", "from", "if", "else", "for", "in", "return", "const", "let", "var",
                     "def", "function", "export": color = lavender
                default: color = blue
                }
            }
            text.addAttribute(.foregroundColor, value: color, range: range)
        }
    }

    func height(for width: CGFloat) -> CGFloat {
        guard let container = textContainer, let layout = layoutManager, measuredWidth != width else { return frame.height }
        measuredWidth = width
        container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let height = max(20, ceil(max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)))
        setFrameSize(NSSize(width: width, height: height))
        return height
    }

    func reveal(_ index: Int) {
        guard let document, document.matches.indices.contains(index), let layout = layoutManager else { return }
        let next = document.matches[index]
        guard next != selected else { return }
        if let selected {
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: selected.range)
        }
        selected = next
        layout.addTemporaryAttributes([
            .foregroundColor: NSColor(white: 0.11, alpha: 1)
        ], forCharacterRange: next.range)
        needsDisplay = true
        // New NSHostingViews get their final width and height after updateNSView.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.selected == next, let container = self.textContainer,
                  let scroll = self.enclosingScrollView, let layout = self.layoutManager else { return }
            let glyphs = layout.glyphRange(forCharacterRange: next.range, actualCharacterRange: nil)
            let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            let clip = scroll.contentView
            let preferred = rect.minY - floor(clip.bounds.height / (2 * 19)) * 19
            let y = min(self.bounds.height - clip.bounds.height, preferred)
            clip.scroll(to: NSPoint(x: 0, y: max(0, floor(y))))
            scroll.reflectScrolledClipView(clip)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let selected, let container = textContainer, let layout = layoutManager {
            let glyphs = layout.glyphRange(forCharacterRange: selected.range, actualCharacterRange: nil)
            let none = NSRange(location: NSNotFound, length: 0)
            let textBounds = bounds.insetBy(dx: 0, dy: -1).divided(atDistance: gutter, from: .minXEdge).remainder
            Self.accent.setFill()
            layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: none,
                                           in: container) { rect, _ in
                // TextKit includes the line-number column on wrapped selections.
                let ink = rect.intersection(textBounds)
                guard !ink.isEmpty else { return }
                let background = ink.insetBy(dx: -0.5, dy: 2).offsetBy(dx: 0, dy: 1.5)
                NSBezierPath(roundedRect: background, xRadius: 3, yRadius: 3).fill()
            }
        }
        super.draw(dirtyRect)
        guard gutter > 0, let document, let layout = layoutManager, let container = textContainer else { return }
        NSColor.white.withAlphaComponent(0.10).setFill()
        CGRect(x: gutter - 8, y: dirtyRect.minY, width: 0.5, height: dirtyRect.height).fill()
        let visible = layout.glyphRange(forBoundingRect: dirtyRect, in: container)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        let ink = NSColor(white: 0.69, alpha: 1)
        func drawNumber(_ number: Int, at y: CGFloat) {
            let text = String(number) as NSString
            let style: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: selected?.line == number ? Self.accent : ink
            ]
            text.draw(at: CGPoint(x: gutter - 14 - text.size(withAttributes: style).width, y: y + 3), withAttributes: style)
        }
        layout.enumerateLineFragments(forGlyphRange: visible) { rect, _, _, glyphs, _ in
            // Locate just the visible source rows. Wrapped continuations
            // deliberately have no number.
            let offset = layout.characterIndexForGlyph(at: glyphs.location)
            let lines = document.lineStarts
            var lo = 0, hi = lines.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if lines[mid] < offset { lo = mid + 1 } else { hi = mid }
            }
            if lo < lines.count, lines[lo] == offset { drawNumber(lo + 1, at: rect.minY) }
        }
        if document.lineStarts.last == textStorage?.length, layout.extraLineFragmentRect.intersects(dirtyRect) {
            drawNumber(document.lineStarts.count, at: layout.extraLineFragmentRect.minY)
        }
    }
}
