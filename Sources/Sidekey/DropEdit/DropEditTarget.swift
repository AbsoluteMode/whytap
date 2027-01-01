import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CryptoKit

/// Bound before Drop pastes. Only a verified Drop and trailing whitespace
/// may be retained verbatim. Typed words stay outside the replacement range.
/// WHY: docs/decisions/2026-12-19-drop-edit.md
@MainActor
struct DropEditTarget {
    struct Field {
        let selection: () -> NSRange?
        let count: () -> Int?
        let text: (NSRange) -> String?
        let select: (NSRange) -> Bool
        typealias Bounds = (NSRange) -> CGRect?
        var bounds: Bounds
        let focused: () -> Bool
        // Only a missing AX response is retryable. The Boolean gate used
        // for input must still fail closed for both nil and false.
        var readFocus: (() -> Bool?)?
        var anchor: DropEditPreflight.Anchor?
        var attributes: ((NSRange) -> NSAttributedString?)?
        var frame: (() -> CGRect?)?
        struct Geometry {
            let bounds: Bounds
            var block: (() -> TextBlock?)?
            var localStart: Int = 0
            var coversTextEnd = false
        }
        var nestedBounds: ((NSRange, String) -> Geometry?)?
        var element: AXUIElement?
        var insertDirect: (@MainActor (String) -> Bool)?
        var blankLineAdvance: (() -> CGFloat?)?
        // Empty AX markers are evidence only at the original insertion point.
        enum BlankMarker {
            case empty(placeholderLength: Int?)
            case lastLineBreak
        }
        var blankMarker: ((_ caret: Int, _ count: Int) -> BlankMarker?)?
        var terminalRow: DropEditTerminal.Row?
        var chatCommand: (() -> Bool)?
    }

    struct TextBlock {
        let rect: CGRect
        let paragraph: CGRect
        var tail: (length: Int, rect: CGRect, paragraph: CGRect)?
        var prefix: Prefix?
        var beforeAppend: Prefix?
        var blankLineAdvance: CGFloat?
        var isCodex = false

        struct Prefix {
            let length: Int
            let rect: CGRect
            let paragraph: CGRect
            let rows: Int
            let lastWidth: CGFloat
            var font: NSFont?
            var kern: CGFloat?
            var endsInSpace = false
            var lineAdvance: CGFloat?
            var lineHeight: CGFloat?
            var advance: CGFloat { lineAdvance ?? paragraph.height / CGFloat(rows) }
        }
    }

    /// One short-lived measurement, never an editor value or a previous target.
    /// The width of a wrapped text node is its widest line, not its insertion X.
    @MainActor final class Continuation {
        fileprivate struct Measurement {
            let element: AXUIElement
            let pid: pid_t
            let count: Int
            let prefix: TextBlock.Prefix
            let expires = ContinuousClock.now.advanced(by: .seconds(90))
        }

        fileprivate var measurement: Measurement?
    }

    private(set) var textBlock: (() -> TextBlock?)?
    let scroll = DropEditScroll()
    let recipient: AutoPasteEngine.RememberedTarget
    var offerDiagnostics: DropEditDiagnostics?
    private(set) var field: Field
    private(set) var text: String
    private(set) var range: NSRange
    private let continuation: Continuation?
    private var prefix: TextBlock.Prefix?
    private var beforeAppend: TextBlock.Prefix?
    private var blankLineAdvance: CGFloat?
    private var length: Int
    private var mayConsumeEmptyLine = false
    private var hasBlankMarker = false
    private var terminalOrigin: DropEditTerminal.Origin?
    private var terminal: DropEditTerminal?
    private(set) var terminalRowEnds: [Int]?
    private var pasteProbe: DropEditDiagnostics.PasteProbe?

    // A short extension typed during capture stays in the editor. Verify the
    // old Drop and that extension again at paste without keeping the keystrokes.
    // WHY: docs/decisions/2026-12-22-drop-manual-continuation.md
    private struct TypingBoundary {
        let range: NSRange
        let digest: SHA256.Digest
        let endsWithWhitespace: Bool
        let needsSeparator: Bool
    }
    private var typingBoundary: TypingBoundary?
    private var separator = ""

    /// Only this part can be shared with the repeat model.
    var previousDictation: String {
        guard !separator.isEmpty else { return text }
        return (text as NSString).substring(to: range.length - separator.utf16.count)
    }

    init?(recipient: AutoPasteEngine.RememberedTarget, field: Field, text: String,
          continuation: Continuation? = nil, requireEmpty: Bool = false,
          unavailable: (() -> Void)? = nil) {
        guard !text.isEmpty, text.utf16.count <= 32_000 else { return nil }
        // Only an anchored first capture can act on an unreadable focus.
        // Other callers keep their original Boolean focus gate.
        if unavailable != nil, let read = field.readFocus {
            guard let focused = read() else { unavailable?(); return nil }
            guard focused else { return nil }
        } else if !field.focused() { return nil }
        guard let selection = field.selection() else { unavailable?(); return nil }
        guard let count = field.count() else {
            if selection == NSRange(location: 0, length: 0) { unavailable?() }
            return nil
        }
        guard (!requireEmpty || count == 0), count >= 0, count <= Int(Int32.max),
              selection.location >= 0, selection.location <= count,
              selection.length >= 0, selection.length <= count - selection.location,
              field.terminalRow == nil || selection.length == 0 else { return nil }
        self.recipient = recipient
        self.field = field
        self.text = text
        self.continuation = continuation
        range = NSRange(location: selection.location, length: text.utf16.count)
        length = count - selection.length + range.length
        if let row = field.terminalRow {
            terminalOrigin = DropEditTerminal.Origin(at: selection.location, row: row)
        }
        // A web editor may coalesce the paste with the previous Drop. Validate
        // its measured tail against the live field without reading the prefix.
        let previous = continuation?.measurement
        continuation?.measurement = nil
        if count > 0, selection.location == count, selection.length == 0,
           let nested = field.nestedBounds, field.bounds(selection)?.isEmpty != false,
           let before = nested(selection, ""), before.localStart > 0,
           let block = before.block?() {
            if let previous, let element = field.element, CFEqual(previous.element, element),
               previous.pid == recipient.pid, previous.expires > .now,
               previous.prefix.paragraph.size == block.paragraph.size,
               previous.prefix.rect.minX - previous.prefix.paragraph.minX == block.rect.minX - block.paragraph.minX {
                let added = count - previous.count
                // A scroll clips one or both vertical insets. It cannot
                // change the measured end of a row in the same width.
                let clipped = CGFloat(previous.prefix.rows) * previous.prefix.advance > block.paragraph.height
                if added == 0, previous.prefix.length == before.localStart,
                   previous.prefix.rect.width == block.rect.width,
                   previous.prefix.rect.height == block.rect.height || clipped {
                    prefix = previous.prefix
                } else if (1...32).contains(added), before.localStart == previous.prefix.length + added,
                          previous.prefix.rect.height == block.rect.height, previous.prefix.rows > 1,
                          let gap = field.text(NSRange(location: previous.count, length: added)),
                          gap.utf16.count == added {
                    // Only the measured gap between these two end carets is
                    // relevant. Never retain it or add it to the edit range.
                    prefix = block.extending(previous.prefix, by: gap)
                }
            }
            if prefix == nil, block.rect.height <= 42 {
                prefix = .init(length: before.localStart, rect: block.rect, paragraph: block.paragraph,
                               rows: 1, lastWidth: block.rect.width)
            }
        }
        // A blank contenteditable paragraph can expose its placeholder <br>
        // as a single AX newline. WebKit removes it on the first insertion.
        // A real newline in a native editor can stay, so verify both outcomes.
        if selection.length == 0, selection.location < count {
            let tail = count - selection.location
            if tail == 1 {
                let suffix = min(count, 2)
                let end = field.text(NSRange(location: count - suffix, length: suffix))
                mayConsumeEmptyLine = end == (suffix == 1 ? "\n" : "\n\n")
                // A missing range read is not evidence by itself. A real
                // adjacent character must never be mistaken for a blank.
                if field.terminalRow == nil, !mayConsumeEmptyLine, end == nil || end == "" || end?.last == "\n" {
                    switch field.blankMarker?(selection.location, count) {
                    case .empty(let label):
                        hasBlankMarker = selection.location == 0 && (label == 1 || end == "")
                    case .lastLineBreak: hasBlankMarker = selection.location > 0
                    case nil: break
                    }
                }
            } else if field.terminalRow == nil, selection.location == 0, count <= 512,
                      case .empty(let label) = field.blankMarker?(0, count) {
                // Some editors expose a hint in the character count. Never
                // read its apparent range or infer emptiness from its length.
                hasBlankMarker = label == count
            }
        }
        // The first paste can already exceed the scroll viewport. The empty
        // paragraph still gives us the real distance between two baselines.
        if selection.location == 0, count == 0 || mayConsumeEmptyLine {
            blankLineAdvance = field.blankLineAdvance?()
        }
    }

    private init(original: Self, replacement: String) {
        recipient = original.recipient
        field = original.field
        continuation = original.continuation
        prefix = original.prefix
        blankLineAdvance = original.blankLineAdvance
        text = replacement
        range = NSRange(location: original.range.location, length: text.utf16.count)
        length = (original.terminal?.outsideCount ?? (original.length - original.range.length)) + range.length
        terminalOrigin = original.terminalOrigin
        mayConsumeEmptyLine = original.mayConsumeEmptyLine
        typingBoundary = original.typingBoundary
    }

    /// Bind a fresh insertion to this exact editor, never a new AX element.
    private init(insertionIn original: Self, count: Int, boundary: TypingBoundary? = nil) {
        recipient = original.recipient
        field = original.field
        continuation = original.continuation
        text = ""
        typingBoundary = boundary
        range = NSRange(location: boundary.map { NSMaxRange($0.range) } ?? 0, length: 0)
        length = count
        mayConsumeEmptyLine = count == range.location + 1
    }

    private var caret: NSRange { NSRange(location: NSMaxRange(terminal?.native ?? range), length: 0) }

    enum Check: String {
        case ready, focus, selection, length, content, unreadable, empty

        var retryMessage: String {
            switch self {
            case .focus: return "Return to the draft"
            case .selection: return "Move the cursor back"
            case .length, .content, .empty: return "Draft changed"
            case .unreadable, .ready: return "Couldn’t verify the field"
            }
        }
    }

    func check(selected: Bool = false) -> Check {
        check(expectedSelection: selected ? range : caret, selected: selected)
    }

    /// Cancellation alone may tolerate a missing AX selection. Focus,
    /// length and the exact draft still have to match.
    func canCancel(allowMissingSelection: Bool) -> Bool {
        check(expectedSelection: caret, selected: false, allowMissingSelection: allowMissingSelection) == .ready
    }

    private func check(expectedSelection: NSRange, selected: Bool, allowMissingSelection: Bool = false) -> Check {
        if let read = field.readFocus {
            guard let focused = read() else { return .unreadable }
            guard focused else { return .focus }
        } else if !field.focused() { return .focus }
        let selection = field.selection()
        guard selection != nil || allowMissingSelection, let count = field.count() else { return .unreadable }
        if selection == NSRange(location: 0, length: 0),
           count == 0 || (count == 1 && field.text(NSRange(location: 0, length: 1)) == "\n") {
            return text.isEmpty && count == length ? .ready : .empty
        }
        pasteProbe?.observe(count: count, expectedCount: length, selection: selection,
                            expectedCaret: expectedSelection.location)
        // Returning the caret cannot repair a changed draft.
        guard count == length else { return .length }
        if let selection, selection != expectedSelection { return .selection }
        if let boundary = typingBoundary {
            guard let prior = field.text(boundary.range) else { return .unreadable }
            guard SHA256.hash(data: Data(prior.utf8)) == boundary.digest else { return .content }
            if text.isEmpty { return selected ? .selection : .ready }
        }
        guard !text.isEmpty else { return .selection }
        return checkContents()
    }

    private func checkContents() -> Check {
        if mayConsumeEmptyLine, length == NSMaxRange(range) + 1,
           field.text(NSRange(location: NSMaxRange(range), length: 1)) != "\n" { return .content }
        if let terminal, terminal.trailingSpaces > 0 {
            let padding = NSRange(location: NSMaxRange(terminal.native), length: terminal.trailingSpaces + 1)
            guard field.text(padding) == String(repeating: " ", count: terminal.trailingSpaces) + "\n"
            else { return .content }
        }
        guard let visible = field.text(terminal?.native ?? range) else { return .unreadable }
        return visible.utf16.elementsEqual((terminal?.rendered ?? text).utf16) ? .ready : .content
    }

    func matches(selected: Bool = false) -> Bool { check(selected: selected) == .ready }

    /// A missed read between claiming the offer and starting its microphone
    /// watcher must not disable live checks for the entire recording.
    func readyForMonitoring() async -> Bool {
        for delay in [0, 30, 60, 90, 120] {
            if delay > 0 {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return false }
            }
            guard !Task.isCancelled else { return false }
            switch check() {
            case .ready: return true
            case .unreadable: continue
            case .length: return withVerifiedSeparator() != nil
            default: return false
            }
        }
        return false
    }

    /// A late length update can arrive after AX already published the
    /// expected caret. Wait only at that caret, never move it or accept
    /// the mismatch. Every successful read still checks the entire draft.
    func waitForAppendLength(while current: @MainActor () -> Bool) async -> Bool {
        for delay in [30, 60, 90, 120] {
            guard !Task.isCancelled, current(), field.focused(), field.selection() == caret else { return false }
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return false }
            guard !Task.isCancelled, current() else { return false }
            switch check() {
            case .ready: return true
            case .length: continue
            default: return false
            }
        }
        return false
    }

    /// Never treat a blank AX reading as proof that an unrelated field or
    /// part of a larger draft is available. The caller also checks stability.
    func blankInsertion() -> Self? {
        guard range.location == 0, range.length == length, !text.isEmpty,
              let count = field.count(), count == 0 || count == 1 else { return nil }
        let blank = Self(insertionIn: self, count: count)
        return blank.matches() ? blank : nil
    }

    /// The original Drop must have ended the field. Read only that Drop
    /// plus up to 32 UTF-16 units of typing, never an arbitrary new draft.
    /// A separator keeps Edit available. Other typing starts a new Drop.
    func afterTyping() -> Self? {
        guard !text.isEmpty, NSMaxRange(range) == length, field.focused(),
              let selection = field.selection(), selection.length == 0,
              let count = field.count(), count <= Int(Int32.max),
              selection.location > length, selection.location <= count,
              selection.location - length + separator.utf16.count <= 32 else { return nil }
        // An inline break can leave a second <br> under the caret until
        // paste. Never include that placeholder in the editable range.
        // WHY: docs/decisions/2026-12-29-drop-empty-line.md
        let placeholder = selection.location != count
        if placeholder {
            guard count == selection.location + 1, selection.location == length + 1,
                  field.text(NSRange(location: length, length: 2)) == "\n\n" else { return nil }
        }
        let visible = NSRange(location: range.location, length: selection.location - range.location)
        guard let value = field.text(visible), value.utf16.count == visible.length,
              value.utf16.starts(with: text.utf16), let last = value.last else { return nil }
        let suffix = (value as NSString).substring(from: range.length)
        if placeholder && suffix != "\n" { return nil }
        if suffix.allSatisfy(\.isWhitespace) {
            var expanded = Self(original: self, replacement: value)
            if placeholder {
                expanded.length = count
                expanded.mayConsumeEmptyLine = true
            }
            expanded.separator = separator + suffix
            return expanded
        }
        let boundary = TypingBoundary(range: visible, digest: SHA256.hash(data: Data(value.utf8)),
                                      endsWithWhitespace: last.isWhitespace,
                                      needsSeparator: !last.isWhitespace && !"([{«".contains(last))
        return Self(insertionIn: self, count: count, boundary: boundary)
    }

    func withVerifiedSeparator() -> Self? {
        guard let expanded = afterTyping(), !expanded.text.isEmpty, expanded.matches() else { return nil }
        return expanded
    }

    /// Rebuild the edit with the exact local separator instead of the
    /// model-independent space that normally joins a new chunk.
    func replacement(for result: DropEditRequest.Result) -> String? {
        guard !separator.isEmpty else { return result.text }
        if result.action == .edit { return result.text + separator }
        guard let chunk = result.chunk, !chunk.isEmpty else { return nil }
        let addition = chunk.drop(while: { $0 == " " })
        guard !addition.isEmpty else { return nil }
        if result.action == .append {
            guard result.text.utf16.starts(with: previousDictation.utf16) else { return nil }
            return text + addition
        }
        guard let revised = result.revised else { return nil }
        return revised + separator + addition
    }

    /// Keep a separator local across another Edit. If an append crossed a
    /// manually formatted boundary, only the new dictated part is shareable.
    func nextOffer(after result: DropEditRequest.Result, updated: Self) -> Self {
        guard !separator.isEmpty else { return updated }
        var next = updated
        if result.action == .edit {
            next.separator = separator
        } else if !updated.text.utf16.elementsEqual(result.text.utf16) {
            let start = result.action == .append ? range.length
                : (result.revised?.utf16.count ?? 0) + separator.utf16.count
            guard start < updated.range.length else { return self }
            next.text = (updated.text as NSString).substring(from: start)
            next.range = NSRange(location: range.location + start, length: updated.range.length - start)
            next.prefix = nil
        }
        return next
    }

    /// The model may only see the last dictated part after a typed newline.
    /// Keep a local record of the full verified replacement for Escape.
    func retainingPrefix(from whole: Self?) -> Self {
        guard let whole, whole.range.location < range.location else { return self }
        let count = range.location - whole.range.location
        guard count <= whole.range.length else { return self }
        var copy = self
        copy.text = (whole.text as NSString).substring(to: count) + text
        copy.range = NSRange(location: whole.range.location, length: copy.text.utf16.count)
        return copy
    }

    /// The focused editor owns all reads and writes. Only bounds queries
    /// on this temporary copy can be addressed to a descendant.
    func forDisplay() -> Self {
        if let terminal {
            var copy = self
            let bounds = field.bounds
            copy.field.bounds = { terminal.bounds($0, using: bounds) }
            if !text.contains(where: \.isNewline) {
                copy.terminalRowEnds = terminal.rowBreaks + [range.length]
            }
            return copy
        }
        guard let nested = field.nestedBounds, trackingBounds?.isEmpty != false,
              let geometry = nested(range, text) else { return self }
        var copy = self
        copy.field.bounds = geometry.bounds
        // Chromium counts paragraph separators in AXNumberOfCharacters
        // even when the editor and leaf marker ranges end at the caret.
        if let block = geometry.block, NSMaxRange(range) == length || geometry.coversTextEnd {
            let isCodex = DropEditScroll.isCodex(recipient.pid)
            copy.textBlock = {
                guard var current = block() else { return nil }
                if geometry.localStart > 0 {
                    guard let prefix, prefix.length == geometry.localStart,
                          prefix.paragraph.width == current.paragraph.width,
                          prefix.rect.minX - prefix.paragraph.minX ==
                              current.rect.minX - current.paragraph.minX else { return nil }
                    current.prefix = prefix
                } else if let beforeAppend, beforeAppend.paragraph.width == current.paragraph.width {
                    current.beforeAppend = beforeAppend
                }
                current.blankLineAdvance = blankLineAdvance
                current.isCodex = isCodex
                return current
            }
        }
        return copy
    }

    func prepareContinuation() async {
        guard range.length > 4096 else { rememberContinuation(); return }
        guard let continuation, continuation.measurement == nil, field.nestedBounds != nil,
              NSMaxRange(range) == length, let block = forDisplay().textBlock?() else { return }
        let rows = await block.fit(text, style: field.attributes?(range))
        guard !Task.isCancelled, !rows.isEmpty else { return }
        rememberContinuation(fitted: (block, rows))
    }

    /// Retain the measured tail for a later independent Drop in the same paragraph.
    func rememberContinuation(fitted: (TextBlock, [Line])? = nil) {
        guard !Task.isCancelled, let continuation, continuation.measurement == nil,
              let element = field.element, field.nestedBounds != nil,
              NSMaxRange(range) == length, range.length <= 32_000,
              field.bounds(range)?.isEmpty != false, matches(),
              let block = forDisplay().textBlock?() else { return }
        if let (before, _) = fitted {
            guard block.paragraph == before.paragraph, block.rect == before.rect else { return }
        }
        let rows = scroll.position(fitted?.1 ?? block.lines(for: text, style: field.attributes?(range)), in: block)
        guard let last = rows.last, !Task.isCancelled else { return }
        let tail = block.tail
        let bounds = tail?.rect ?? block.rect
        let paragraph = tail?.paragraph ?? block.paragraph
        let firstRow = tail.map { fragment in
            rows.first { NSMaxRange($0.local) > range.length - fragment.length }?.paragraphRow ?? 0
        } ?? 0
        let measured = TextBlock.Prefix(length: tail?.length ?? ((block.prefix?.length ?? 0) + range.length),
                                        rect: bounds, paragraph: paragraph,
                                        rows: last.paragraphRow - firstRow + 1,
                                        lastWidth: last.rect.maxX - bounds.minX + last.trailingWidth,
                                        font: last.resolvedFont, kern: last.kern,
                                        endsInSpace: text.last?.isWhitespace == true,
                                        lineAdvance: last.lineAdvance, lineHeight: last.rect.height)
        continuation.measurement = .init(element: element, pid: recipient.pid, count: length, prefix: measured)
    }

    /// The paste event is asynchronous even after the paste engine returns.
    func confirmed(afterShortening: Bool = false, probe: DropEditDiagnostics.PasteProbe? = nil) async -> Self? {
        probe?.bind(start: range.location, tail: length - NSMaxRange(range),
                    placeholder: hasBlankMarker ? .marker : mayConsumeEmptyLine ? .newline : .none)
        var previousLength: Int?
        for _ in 0..<12 {
            if Task.isCancelled { return nil }
            probe?.beginAttempt()
            var candidate = self
            if let row = field.terminalRow, field.focused(),
               let selection = field.selection(), let count = field.count(),
               let screen = DropEditTerminal(range: range, text: text, expectedCount: length,
                                             count: count, caret: selection, read: field.text, row: row,
                                             origin: terminalOrigin, afterShortening: afterShortening) {
                candidate.terminal = screen
                candidate.length = count
            }
            let end = NSMaxRange(range)
            if hasBlankMarker || mayConsumeEmptyLine {
                // A hint must disappear in full. One trailing line break
                // can remain if the editor still exposes that exact break.
                if length != end + 1 || field.count() == end { candidate.length = end }
                candidate.mayConsumeEmptyLine = true
            }
            candidate.pasteProbe = probe
            let result = candidate.check()
            candidate.pasteProbe = nil
            probe?.record(result)
            if result == .ready {
                // A marker-only blank or a still-visible <br> can take an
                // extra AX update. Pin two identical reads in these cases.
                let needsStability = hasBlankMarker || (mayConsumeEmptyLine && candidate.length != end)
                if !needsStability || previousLength == candidate.length {
                    candidate.hasBlankMarker = false
                    candidate.mayConsumeEmptyLine = false
                    return candidate
                }
                previousLength = candidate.length
            } else {
                previousLength = nil
            }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return nil }
        }
        return nil
    }

    /// Silk and the next repeat both address the visible text. Only a new
    /// suffix may contain generated Markdown. Never reparse the prior draft.
    func displayedReplacement(_ replacement: String, appendOnly: Bool, formatting: SmartFormattingProfile) -> String {
        pastePlan(replacement, appendOnly: appendOnly, formatting: formatting)?.displayed ?? text
    }

    private func pastePlan(_ replacement: String, appendOnly: Bool, formatting: SmartFormattingProfile)
        -> (insertion: String, formatting: SmartFormattingProfile, displayed: String)? {
        guard appendOnly else { return (replacement, .plain, replacement) }
        guard replacement.utf16.starts(with: text.utf16) else { return nil }
        var suffix = (replacement as NSString).substring(from: range.length)
        if let boundary = typingBoundary, text.isEmpty {
            if boundary.endsWithWhitespace { suffix = String(suffix.drop(while: { $0 == " " })) }
            if boundary.needsSeparator, let first = suffix.first, !first.isWhitespace,
               !",.!?;:…)]}»。，！？、".contains(first) { suffix = " " + suffix }
        }
        guard formatting.usesRichPaste, let rich = SmartRichTextPaste.make(suffix) else {
            return (suffix, .plain, text + suffix)
        }
        // A leading code fence consumes the separator as indentation. If rich
        // conversion swallowed it, keep the words apart with a plain paste.
        if suffix.first == " ", rich.plainText.first != " " {
            let separated = " " + rich.plainText
            return (separated, .plain, text + separated)
        }
        return (suffix, formatting, text + rich.plainText)
    }

    /// An interior Unicode correction leaves the caret after the changed
    /// word. Move it once only if the entire result and that exact landing
    /// position are visible on the original field. Never chase a moved caret.
    private func finishCorrection(from selection: NSRange, landing: NSRange,
                                  stillCurrent: @MainActor () -> Bool) async -> Bool {
        for delay in [0, 10, 20, 40, 60, 90, 120, 150] {
            if delay > 0 {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return false }
            }
            guard !Task.isCancelled, stillCurrent(), field.focused() else { return false }
            guard let observed = field.selection() else { continue }
            if observed == caret, matches() { return true }
            guard observed == selection || observed == landing || observed == caret else { return false }
            if observed == landing, check(expectedSelection: landing, selected: false) == .ready {
                return stillCurrent() && field.focused() && field.selection() == landing && field.select(caret)
            }
        }
        return false
    }

    private func inChatPrompt() -> Bool {
        guard field.focused(), field.chatCommand?() == true, let row = field.terminalRow else { return false }
        var span = terminal?.native ?? range
        span.length += terminal?.trailingSpaces ?? 0
        return DropEditTerminal.isChatPrompt(span, row: row, read: field.text)
    }

    /// Select in the chat's input buffer. AXSelectedTextRange in Terminal
    /// selects output for copying and would leave the old words in place.
    private func selectInChat(_ change: DropEditTerminal.ChatChange, using engine: AutoPasteEngine,
                              stillCurrent: @MainActor () -> Bool) async -> Bool {
        guard typingBoundary == nil, inChatPrompt() else { return false }
        var sent = 0
        var last = caret.location
        // Terminal can publish the next cursor position between two AX
        // calls. Use a single selection sample for each check, bounded by
        // the keys actually sent. Do not queue an entire large draft.
        func verified() -> Bool {
            guard !Task.isCancelled, stillCurrent(), field.focused(), field.chatCommand?() == true,
                  let position = field.selection(), position.length == 0,
                  position.location >= change.positions[sent], position.location <= last,
                  field.count() == length, checkContents() == .ready else { return false }
            last = position.location
            return true
        }
        while sent < change.steps {
            let steps = min(change.steps - sent, 5)
            guard verified(), engine.extendChatSelection(by: steps, in: recipient) else { return false }
            sent += steps
            if sent < change.steps && !sent.isMultiple(of: 40) { continue }
            for delay in [0, 10, 20, 40, 60, 90, 120, 150] {
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return false }
                }
                guard verified() else { return false }
                if last == change.positions[sent] { break }
            }
            guard last == change.positions[sent] else { return false }
        }
        return inChatPrompt() && check(expectedSelection: change.landing, selected: false) == .ready
    }

    /// Post once so the editor owns Undo. A continuation leaves previous formatting
    /// intact by inserting only the suffix, then rebinds the whole confirmed draft.
    func replace(with replacement: String, using engine: AutoPasteEngine, appendOnly: Bool = false,
                 formatting: SmartFormattingProfile = .plain,
                 willPost: @escaping @MainActor () -> Void = {},
                 stillCurrent: @escaping @MainActor () -> Bool = { true }) async -> Self? {
        guard !Task.isCancelled, stillCurrent(), !replacement.isEmpty,
              !text.isEmpty || appendOnly,
              replacement.utf16.count <= 32_000, matches() else { return nil }
        if replacement.utf16.elementsEqual(text.utf16) { return self }

        guard let plan = pastePlan(replacement, appendOnly: appendOnly, formatting: formatting),
              !plan.insertion.isEmpty, plan.displayed.utf16.count <= 32_000 else { return nil }
        let chatChange: DropEditTerminal.ChatChange?
        if field.terminalRow != nil, !appendOnly {
            guard inChatPrompt(), let change = DropEditTerminal.ChatChange(
                from: text, to: plan.displayed, range: range, screen: terminal
            ) else { return nil }
            chatChange = change
        } else {
            chatChange = nil
        }

        var updated = Self(original: self, replacement: plan.displayed)
        if let typingBoundary {
            // Measure the new insertion point while it still has its original
            // layout. Carry the local proof through every partial write.
            guard var insertion = Self(recipient: recipient, field: field, text: plan.displayed,
                                       continuation: continuation),
                  insertion.range == updated.range, insertion.length == updated.length,
                  matches() else { return nil }
            insertion.typingBoundary = typingBoundary
            updated = insertion
        }

        // Select only at the posting boundary, after waiting for modifiers
        // and the clipboard. The take can expire during either wait.
        var selected = false
        var replaceRange = range
        var correctionLanding: NSRange?
        let selection = AutoPasteEngine.EditSelection(prepare: {
            guard !Task.isCancelled, stillCurrent() else { return false }
            let status = check()
            if appendOnly, !text.isEmpty, status == .length {
                return await waitForAppendLength(while: stillCurrent)
            }
            guard status == .ready else { return false }
            if appendOnly { return true }
            if let chatChange {
                return await selectInChat(chatChange, using: engine, stillCurrent: stillCurrent)
            }
            guard field.select(replaceRange) else { return false }
            selected = true
            // Some editors publish the AX range on the next run loop. Wait
            // only while the original caret is still there. Never reselect.
            for attempt in 0...15 {
                guard !Task.isCancelled, stillCurrent(), field.focused() else { return false }
                let current = field.selection()
                if current == replaceRange { return check(expectedSelection: replaceRange, selected: true) == .ready }
                guard (current == nil || current == caret), attempt < 15 else { return false }
                do { try await Task.sleep(for: .milliseconds(12)) } catch { return false }
            }
            return false
        }, isCurrent: {
            guard stillCurrent() else { return false }
            if let chatChange {
                return inChatPrompt() && check(expectedSelection: chatChange.landing, selected: false) == .ready
            }
            return check(expectedSelection: appendOnly ? caret : replaceRange, selected: !appendOnly) == .ready
        }, acceptsPrefix: { prefix in
            guard appendOnly, !prefix.isEmpty else { return false }
            let partial = Self(original: self, replacement: text + prefix)
            // Electron posts AX updates after the key event. Do not send
            // another chunk until this editor exposes the exact new prefix.
            for delay in [0, 10, 20, 40, 60] {
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return false }
                }
                guard stillCurrent(), !Task.isCancelled, field.focused() else { return false }
                if partial.matches() { return true }
                if partial.mayConsumeEmptyLine, field.count() == NSMaxRange(partial.range) {
                    var consumed = partial
                    consumed.length = NSMaxRange(partial.range)
                    if consumed.matches() { return true }
                }
            }
            return false
        }, insertDirect: chatChange == nil ? field.insertDirect : nil, willPost: willPost, allowsChunkedInsertion: appendOnly,
           singleEventCorrection: {
            guard !appendOnly, chatChange == nil,
                  let change = DropUnicodeInput.correction(from: text, to: plan.displayed) else { return nil }
            replaceRange = NSRange(location: range.location + change.range.location, length: change.range.length)
            correctionLanding = NSRange(location: replaceRange.location + change.text.utf16.count, length: 0)
            return change.text
        })
        let outcome = await engine.pasteWithOutcome(chatChange?.insertion ?? plan.insertion, formatting: plan.formatting,
                                                    to: recipient, editSelection: selection)
        if outcome.pasted, let landing = correctionLanding, landing != updated.caret {
            guard await updated.finishCorrection(from: replaceRange, landing: landing, stillCurrent: stillCurrent)
            else { return nil }
        }
        let shortened = chatChange != nil && updated.range.length < range.length
        if outcome.pasted, var confirmed = await updated.confirmed(afterShortening: shortened) {
            confirmed.typingBoundary = nil
            // An Edit append rebinds the whole draft. The pre-paste font
            // can still disambiguate its wraps, but the old indent cannot.
            if appendOnly, let prior = continuation?.measurement, prior.expires > .now,
               prior.pid == recipient.pid, let element = field.element, CFEqual(prior.element, element),
               prior.count == length, prior.prefix.length == range.length {
                confirmed.beforeAppend = prior.prefix
            }
            continuation?.measurement = nil
            return confirmed
        }
        if selected, check(expectedSelection: replaceRange, selected: true) == .ready { _ = field.select(caret) }
        return nil
    }
}

extension DropEditTarget.Field {
    static func focusedField(pid: pid_t, requireWindow: Bool = false,
                             diagnostics: DropEditDiagnostics? = nil,
                             onUnavailable: ((DropEditPreflight.Anchor?) -> Void)? = nil) -> Self? {
        guard pid > 0, pid != getpid(), !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            diagnostics?.missedCapture(.focus)
            return nil
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.075)
        guard let object = read(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(object) == AXUIElementGetTypeID() else {
            diagnostics?.missedCapture(.inaccessible)
            return nil
        }
        let element = object as! AXUIElement
        let window = read(app, kAXFocusedWindowAttribute)
        if requireWindow {
            var owner: pid_t = 0
            guard let window, CFGetTypeID(window) == AXUIElementGetTypeID(),
                  AXUIElementGetPid(window as! AXUIElement, &owner) == .success, owner == pid
            else { return nil }
        }
        func hasFocus(systemCheck: Bool) -> Bool? {
            guard !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            else { return false }
            guard let current = sameFocus(app, kAXFocusedUIElementAttribute, element) else { return nil }
            guard current, read(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole
            else { return false }
            if let window {
                guard let same = sameFocus(app, kAXFocusedWindowAttribute, window) else { return nil }
                guard same else { return false }
            }
            if systemCheck {
                // App-scoped AX focus alone can be stale under a nonactivating panel.
                let system = AXUIElementCreateSystemWide()
                guard let owner = read(system, kAXFocusedUIElementAttribute), CFEqual(owner, element) else { return false }
            }
            return true
        }
        var anchor: DropEditPreflight.Anchor?
        if onUnavailable != nil, let window, CFGetTypeID(window) == AXUIElementGetTypeID() {
            anchor = .init(focused: {
                var owner: pid_t = 0
                return AXUIElementGetPid(element, &owner) == .success && owner == pid
                    && AXUIElementGetPid(window as! AXUIElement, &owner) == .success && owner == pid
                    && hasFocus(systemCheck: true) == true
                    && sameFocus(element, kAXWindowAttribute, window) == true
            }, empty: {
                guard (read(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue == 0
                else { return false }
                // A visible nonzero raw selection contradicts an empty field,
                // even when the ordinary logical range lookup failed.
                guard let value = read(element, kAXSelectedTextRangeAttribute) else { return true }
                var raw = CFRange()
                return CFGetTypeID(value) == AXValueGetTypeID()
                    && AXValueGetValue(value as! AXValue, .cfRange, &raw)
                    && raw.location == 0 && raw.length == 0
            }, editor: {
                editor(element, pid: pid, diagnostics: diagnostics) { hasFocus(systemCheck: true) }
            })
        }
        var field = editor(element, pid: pid, diagnostics: diagnostics,
                           unavailable: { onUnavailable?(anchor) }) {
            hasFocus(systemCheck: requireWindow)
        }
        field?.anchor = anchor
        return field
    }

    private static func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func sameFocus(_ app: AXUIElement, _ key: String, _ expected: CFTypeRef) -> Bool? {
        var current: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(app, key as CFString, &current)
        if status == .cannotComplete || status == .noValue { return nil }
        guard status == .success, let current else { return false }
        return CFEqual(current, expected)
    }

    static func editor(_ element: AXUIElement, pid: pid_t, diagnostics: DropEditDiagnostics? = nil,
                       unavailable: (() -> Void)? = nil, focused: @escaping () -> Bool?) -> Self? {
        AXUIElementSetMessagingTimeout(element, 0.075)
        var owner: pid_t = 0
        var writable = DarwinBoolean(false)
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid,
              let role = read(element, kAXRoleAttribute) as? String else {
            diagnostics?.missedCapture(.inaccessible)
            unavailable?()
            return nil
        }
        guard [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role) else {
            diagnostics?.missedCapture(.notTextRole)
            unavailable?()
            return nil
        }
        guard read(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &writable) == .success,
              writable.boolValue else {
            diagnostics?.missedCapture(.notEditable)
            return nil
        }
        func parameter(_ range: NSRange) -> AXValue? {
            var raw = CFRange(location: range.location, length: range.length)
            return AXValueCreate(.cfRange, &raw)
        }
        func query(_ key: String, _ range: NSRange, on node: AXUIElement) -> CFTypeRef? {
            var result: CFTypeRef?
            guard let value = parameter(range),
                  AXUIElementCopyParameterizedAttributeValue(node, key as CFString, value, &result) == .success
            else { return nil }
            return result
        }
        func selection(_ node: AXUIElement) -> NSRange? {
            var raw = CFRange()
            guard let value = read(node, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID(),
                  AXValueGetValue(value as! AXValue, .cfRange, &raw) else { return nil }
            return NSRange(location: raw.location, length: raw.length)
        }
        func string(_ node: AXUIElement, _ range: NSRange) -> String? {
            if let exact = query(kAXStringForRangeParameterizedAttribute, range, on: node) as? String { return exact }
            return (query(kAXAttributedStringForRangeParameterizedAttribute, range, on: node) as? NSAttributedString)?.string
        }
        func bounds(_ node: AXUIElement, _ range: NSRange) -> CGRect? {
            var rect = CGRect.zero
            guard let value = query(kAXBoundsForRangeParameterizedAttribute, range, on: node),
                  CFGetTypeID(value) == AXValueGetTypeID(),
                  AXValueGetValue(value as! AXValue, .cgRect, &rect), !rect.isNull, !rect.isInfinite else { return nil }
            return rect
        }
        func frame(_ node: AXUIElement) -> CGRect? {
            var point = CGPoint.zero
            var size = CGSize.zero
            guard let origin = read(node, kAXPositionAttribute), CFGetTypeID(origin) == AXValueGetTypeID(),
                  AXValueGetValue(origin as! AXValue, .cgPoint, &point),
                  let dimensions = read(node, kAXSizeAttribute), CFGetTypeID(dimensions) == AXValueGetTypeID(),
                  AXValueGetValue(dimensions as! AXValue, .cgSize, &size) else { return nil }
            return CGRect(origin: point, size: size)
        }
        // Chromium can put the caret on the paragraph boundary, leaving
        // the text child at zero. Use the editor offset only when the child
        // accounts for every character. The marker contains no text.
        func markerRange(_ node: AXUIElement) -> AXTextMarkerRange? {
            var marker: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(element, "AXTextMarkerRangeForUIElement" as CFString,
                                                             node, &marker) == .success, let marker,
                  CFGetTypeID(marker) == AXTextMarkerRangeGetTypeID() else { return nil }
            return (marker as! AXTextMarkerRange)
        }
        func markerLength(_ node: AXUIElement) -> Int? {
            var length: CFTypeRef?
            guard let marker = markerRange(node),
                  AXUIElementCopyParameterizedAttributeValue(element, "AXLengthForTextMarkerRange" as CFString,
                                                             marker, &length) == .success else { return nil }
            return (length as? NSNumber)?.intValue
        }
        func localCaret(_ node: AXUIElement, range: NSRange) -> NSRange? {
            let caret = selection(node)
            if let caret, caret.location > 0 { return caret }
            let end = NSMaxRange(range)
            guard selection(element) == NSRange(location: end, length: 0),
                  (read(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue == end,
                  markerLength(node) == end else { return nil }
            return NSRange(location: end, length: 0)
        }
        func paragraphs(_ count: Int) -> Paragraphs? {
            var size = 0
            var values: CFArray?
            guard AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &size) == .success,
                  (2...48).contains(size), let markers = markerLength(element),
                  markers == count - (size - 1),
                  AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, size, &values) == .success,
                  let groups = values as? [AXUIElement], groups.count == size else { return nil }
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(90))
            var lengths = [Int]()
            for group in groups {
                var owner: pid_t = 0
                guard !Task.isCancelled, ContinuousClock.now < deadline,
                      AXUIElementGetPid(group, &owner) == .success, owner == pid,
                      read(group, kAXRoleAttribute) as? String == kAXGroupRole,
                      let length = markerLength(group) else { return nil }
                lengths.append(length)
            }
            return Paragraphs(lengths: lengths, characters: count, markers: markers)
        }
        func groups() -> [AXUIElement]? {
            var size = 0
            var values: CFArray?
            guard AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &size) == .success,
                  (2...48).contains(size),
                  AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, size, &values) == .success,
                  let groups = values as? [AXUIElement], groups.count == size else { return nil }
            return groups
        }
        func emptyGroup(at offset: Int) -> (index: Int, count: Int)? {
            var owner: pid_t = 0
            var node: CFTypeRef?
            var index: CFTypeRef?
            guard let selected = read(element, "AXSelectedTextMarkerRange"),
                  CFGetTypeID(selected) == AXTextMarkerRangeGetTypeID() else { return nil }
            let selectedRange = selected as! AXTextMarkerRange
            let start = AXTextMarkerRangeCopyStartMarker(selectedRange)
            guard CFEqual(start, AXTextMarkerRangeCopyEndMarker(selectedRange)),
                  AXUIElementCopyParameterizedAttributeValue(element, "AXUIElementForTextMarker" as CFString,
                                                             start, &node) == .success, let node,
                  AXUIElementCopyParameterizedAttributeValue(element, "AXIndexForTextMarker" as CFString,
                                                             start, &index) == .success,
                  (index as? NSNumber)?.intValue == 0,
                  let groups = groups(), let i = groups.firstIndex(where: { CFEqual($0, node) }),
                  AXUIElementGetPid(groups[i], &owner) == .success, owner == pid,
                  read(groups[i], kAXRoleAttribute) as? String == kAXGroupRole, markerLength(groups[i]) == 1,
                  string(element, NSRange(location: offset, length: 1)) == "\n" else { return nil }
            return (i, groups.count)
        }
        // A whole leaf gives us unambiguous endpoints even where the
        // native offset also describes a position in an adjacent paragraph.
        func lineSelection(_ line: CodeMirrorLine, raw: NSRange, count: Int) -> (NSRange, AXTextMarkerRange)? {
            var owner: pid_t = 0
            guard let markers = markerLength(element), let groups = groups(), groups.count == line.groupCount else { return nil }
            let group = groups[line.groupIndex]
            guard AXUIElementGetPid(group, &owner) == .success, owner == pid,
                  read(group, kAXRoleAttribute) as? String == kAXGroupRole,
                  let children = read(group, kAXChildrenAttribute) as? [AXUIElement], children.count == 1,
                  let leaf = children.first, read(leaf, kAXRoleAttribute) as? String == kAXStaticTextRole,
                  let size = markerLength(leaf), markerLength(group) == size,
                  let span = markerRange(leaf), let selection = read(element, "AXSelectedTextMarkerRange"),
                  CFGetTypeID(selection) == AXTextMarkerRangeGetTypeID() else { return nil }
            let selected = selection as! AXTextMarkerRange
            let end = AXTextMarkerRangeCopyEndMarker(span)
            let atEnd = CFEqual(AXTextMarkerRangeCopyStartMarker(selected), end)
                && CFEqual(AXTextMarkerRangeCopyEndMarker(selected), end)
            guard let range = line.selection(raw, count: count, markers: markers, leaf: size,
                                            caretAtEnd: atEnd, wholeLeaf: CFEqual(selected, span)) else { return nil }
            return (range, span)
        }
        var initial = true
        var line: CodeMirrorLine?
        // Refresh the mapping on each selection read. Re-prove it at the
        // native selection boundary. A read of a suffix never needs a prefix.
        var offsets: Paragraphs?
        let terminal = role == kAXTextAreaRole &&
            NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.Terminal"
        return Self(selection: {
            guard let raw = selection(element) else { return nil }
            guard raw.location >= 0, raw.length >= 0,
                  raw.location <= Int(Int32.max), raw.length <= Int(Int32.max),
                  let count = (read(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue,
                  count >= 0, count <= Int(Int32.max) else {
                // A failed size read must not hide an observed selection from Escape.
                return line == nil ? nil : CodeMirrorLine.unmapped
            }
            if let line {
                if count == line.outsideCharacters, raw == NSRange(location: line.markerStart, length: 0),
                   let group = emptyGroup(at: raw.location), group.index == line.groupIndex,
                   group.count == line.groupCount, markerLength(element) == line.outsideMarkers + 1 {
                    return NSRange(location: line.logicalStart, length: 0)
                }
                return lineSelection(line, raw: raw, count: count)?.0 ?? CodeMirrorLine.unmapped
            }
            defer { initial = false }
            if initial, raw.length == 0, raw.location > 0, raw.location < count,
               (read(element, "AXDOMClassList") as? [String])?.contains("cm-content") == true,
               let group = emptyGroup(at: raw.location), let markers = markerLength(element),
               markers <= count, markers > raw.location,
               (group.index == group.count - 1) == (markers == raw.location + 1),
               let pair = string(element, NSRange(location: raw.location - 1, length: 2)),
               pair.utf16.count == 2, pair.last == "\n", pair != "\n\n" {
                let origin = CodeMirrorLine(caret: raw.location, count: count, markers: markers,
                                            index: group.index, groups: group.count)
                line = origin
                return NSRange(location: origin.logicalStart, length: 0)
            }
            offsets = NSMaxRange(raw) < count ? paragraphs(count) : nil
            if let offsets { return offsets.logical(raw) }
            return Self.paragraphCaret(raw, count: count, read: { string(element, $0) }) {
                guard markerLength(element) == count, let group = emptyGroup(at: raw.location) else { return false }
                return group.index == group.count - 1
            }
        }, count: {
            (read(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
        }, text: { range in
            if let line { return line.native(range).flatMap { string(element, $0) } }
            guard let offsets else { return string(element, range) }
            return offsets.string(range) { string(element, $0) }
        }, select: { range in
            var raw = range
            if let line {
                guard let count = read(element, kAXNumberOfCharactersAttribute) as? Int,
                      let current = selection(element),
                      let (confirmed, span) = lineSelection(line, raw: current, count: count),
                      line.permits(range, from: confirmed), focused() == true else { return false }
                // A numeric range can include the next line break even if
                // AX reports the exact requested length. Use the leaf itself.
                let end = AXTextMarkerRangeCopyEndMarker(span)
                let target = range.length == 0 ? AXTextMarkerRangeCreate(nil, end, end) : span
                let result = AXUIElementSetAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, target)
                return result == .success || result == .cannotComplete
            } else if let offsets {
                guard let count = (read(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue,
                      offsets == paragraphs(count), let native = offsets.native(range) else { return false }
                raw = native
            }
            guard let value = parameter(raw) else { return false }
            let result = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value)
            // A timeout leaves the outcome unknown. Only an exact read-back
            // permits the paste, even if the request itself returned success.
            return result == .success || result == .cannotComplete
        }, bounds: { bounds(element, $0) }, focused: { focused() == true }, readFocus: focused, attributes: { range in
            query(kAXAttributedStringForRangeParameterizedAttribute, range, on: element) as? NSAttributedString
        }, frame: {
            frame(element)
        }, nestedBounds: { range, text in
            // Chromium contenteditable returns zero bounds on AXTextArea,
            // but exposes a local caret and at least a frame on AXStaticText.
            // WHY: docs/decisions/2026-12-19-drop-edit.md
            var remaining = 48
            var leaves: [(node: AXUIElement, parent: AXUIElement)] = []
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(90))
            func descend(_ node: AXUIElement, parent: AXUIElement, depth: Int) -> Geometry? {
                guard remaining > 0, depth < 8, ContinuousClock.now < deadline,
                      !Task.isCancelled else { return nil }
                remaining -= 1
                if depth > 0 {
                    var childPID: pid_t = 0
                    guard AXUIElementGetPid(node, &childPID) == .success, childPID == pid else { return nil }
                    AXUIElementSetMessagingTimeout(node, 0.05)
                    guard let role = read(node, kAXRoleAttribute) as? String else { return nil }
                    if role == kAXStaticTextRole {
                        leaves.append((node, parent))
                        guard let caret = localCaret(node, range: range),
                              let mapped = Self.mapBounds(range: range, text: text, caret: caret,
                                string: { string(node, $0) }, bounds: { bounds(node, $0) }) else { return nil }
                        let end = NSMaxRange(range)
                        let coversTextEnd = range.length > 0 && caret.location == range.length &&
                            range.location > 0 && markerLength(element) == end && markerLength(node) == range.length
                        return Geometry(bounds: mapped, block: {
                            guard let rect = frame(node), !rect.isEmpty, !rect.isInfinite,
                                  let paragraph = frame(parent), !paragraph.isEmpty, !paragraph.isInfinite
                            else { return nil }
                            return DropEditTarget.TextBlock(rect: rect, paragraph: paragraph)
                        }, localStart: caret.location - range.length, coversTextEnd: coversTextEnd)
                    }
                    guard role == kAXGroupRole || role == "AXLink" else { return nil }
                }
                var count = 0
                var values: CFArray?
                guard AXUIElementGetAttributeValueCount(node, kAXChildrenAttribute as CFString, &count) == .success,
                      count > 0, AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString,
                          max(0, count - remaining), min(count, remaining), &values) == .success,
                      let children = values as? [AXUIElement] else { return nil }
                for child in children.reversed() {
                    if let result = descend(child, parent: node, depth: depth + 1) { return result }
                }
                return nil
            }
            if let single = descend(element, parent: element, depth: 0) { return single }
            // Only the verified end of this editor can span several leaves.
            // Match adjacent nodes in document order, never search by words.
            let end = NSMaxRange(range)
            guard range.length > 0, leaves.count > 1, let last = leaves.first,
                  let caret = selection(last.node), caret.length == 0,
                  caret.location == markerLength(last.node),
                  (read(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue == end,
                  selection(element) == NSRange(location: end - (offsets?.ends.count ?? 0), length: 0)
            else { return nil }
            return Self.fragments(range: range, text: text, available: leaves.count) { index, part in
                guard ContinuousClock.now < deadline, !Task.isCancelled else { return nil }
                let (node, parent) = leaves[index]
                guard let length = markerLength(node), length == part.length,
                      let value = string(node, NSRange(location: 0, length: length)) else { return nil }
                return Fragment(range: part, text: value, bounds: { bounds(node, $0) }, block: {
                    guard let rect = frame(node), let paragraph = frame(parent) else { return nil }
                    return DropEditTarget.TextBlock(rect: rect, paragraph: paragraph)
                })
            }
        }, element: element, insertDirect: { text in
            guard focused() == true else { return false }
            return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
        }, blankLineAdvance: {
            // Read only the first empty paragraph, never the field's padded frame.
            var values: CFArray?
            var childPID: pid_t = 0
            guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, 1, &values) == .success,
                  let paragraph = (values as? [AXUIElement])?.first,
                  AXUIElementGetPid(paragraph, &childPID) == .success, childPID == pid else { return nil }
            AXUIElementSetMessagingTimeout(paragraph, 0.05)
            guard read(paragraph, kAXRoleAttribute) as? String == kAXGroupRole,
                  let height = frame(paragraph)?.height, (9...60).contains(height) else { return nil }
            return height
        }, blankMarker: { caret, count in
            // Cross-check AXNumberOfCharacters against text markers before
            // paste. Never guess a new offset from the post-paste length.
            guard line == nil, offsets == nil, focused() == true,
                  selection(element) == NSRange(location: caret, length: 0),
                  (read(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue == count
            else { return nil }
            if caret > 0 {
                guard count == caret + 1, let last = emptyGroup(at: caret),
                      last.index == last.count - 1 else { return nil }
                return .lastLineBreak
            }
            guard let whole = markerRange(element), let selected = read(element, "AXSelectedTextMarkerRange"),
                  CFGetTypeID(selected) == AXTextMarkerRangeGetTypeID(),
                  CFEqual(whole, selected), CFEqual(AXTextMarkerRangeCopyStartMarker(whole),
                                                   AXTextMarkerRangeCopyEndMarker(whole)),
                  markerLength(element) == 0 else { return nil }
            let label = read(element, kAXPlaceholderValueAttribute) as? String
            return .empty(placeholderLength: label?.utf16.count)
        }, terminalRow: terminal ? { DropEditTerminal.screenRow(element, at: $0) } : nil,
           chatCommand: terminal ? {
            guard let window = read(element, kAXWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID(),
                  let title = read(window as! AXUIElement, kAXTitleAttribute) as? String else { return false }
            return DropEditTerminal.isChatCommand(title)
        } : nil)
    }

    /// Use the leaf's caret, never a search for the dictated words. Earlier
    /// paragraphs and inline formatting can change offsets in either direction.
    static func mapBounds(range: NSRange, text: String, caret: NSRange?,
                          string: (NSRange) -> String?, bounds: @escaping Bounds) -> Bounds? {
        guard let caret, caret.length == 0, caret.location >= range.length,
              caret.location <= NSMaxRange(range) else { return nil }
        let local = NSRange(location: caret.location - range.length, length: range.length)
        guard local.length == 0 || string(local)?.utf16.elementsEqual(text.utf16) == true else { return nil }
        return { part in
            guard part.location >= range.location, part.location <= NSMaxRange(range),
                  part.length >= 0, part.length <= NSMaxRange(range) - part.location else { return nil }
            return bounds(NSRange(location: local.location + (part.location - range.location), length: part.length))
        }
    }
}
