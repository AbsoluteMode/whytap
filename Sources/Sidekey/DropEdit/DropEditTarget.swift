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
    }

    struct TextBlock {
        let rect: CGRect
        let paragraph: CGRect
        var prefix: Prefix?
        var blankLineAdvance: CGFloat?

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
    let recipient: AutoPasteEngine.RememberedTarget
    private(set) var field: Field
    private(set) var text: String
    private(set) var range: NSRange
    private let continuation: Continuation?
    private var prefix: TextBlock.Prefix?
    private var blankLineAdvance: CGFloat?
    private var length: Int
    // Only the first paste may consume a placeholder. A retained newline
    // stays outside the edit and counts as part of the original blank field.
    // WHY: docs/decisions/2026-12-29-drop-cleared-composer.md
    private enum TrailingBreak { case none, placeholder, retained }
    private var trailingBreak = TrailingBreak.none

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
          continuation: Continuation? = nil) {
        guard !text.isEmpty, text.utf16.count <= 32_000, field.focused(),
              let selection = field.selection(), let count = field.count(),
              count >= 0, count <= Int(Int32.max),
              selection.location >= 0, selection.location <= count,
              selection.length >= 0, selection.length <= count - selection.location else { return nil }
        self.recipient = recipient
        self.field = field
        self.text = text
        self.continuation = continuation
        range = NSRange(location: selection.location, length: text.utf16.count)
        length = count - selection.length + range.length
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
                if added == 0, previous.prefix.length == before.localStart,
                   previous.prefix.rect.size == block.rect.size {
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
        if selection.length == 0, count - selection.location == 1 {
            let suffix = min(count, 2)
            if field.text(NSRange(location: count - suffix, length: suffix)) == (suffix == 1 ? "\n" : "\n\n") {
                trailingBreak = .placeholder
            }
        }
        // The first paste can already exceed the scroll viewport. The empty
        // paragraph still gives us the real distance between two baselines.
        if selection.location == 0, count == 0 || trailingBreak == .placeholder {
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
        length = original.length - original.range.length + range.length
        trailingBreak = original.trailingBreak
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
        if count == range.location + 1 { trailingBreak = .placeholder }
    }

    private var caret: NSRange { NSRange(location: NSMaxRange(range), length: 0) }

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

    func check(expectedSelection: NSRange? = nil) -> Check {
        guard field.focused() else { return .focus }
        guard let selection = field.selection(), let count = field.count() else { return .unreadable }
        if selection == NSRange(location: 0, length: 0),
           count == 0 || (count == 1 && field.text(NSRange(location: 0, length: 1)) == "\n") {
            return text.isEmpty && count == length ? .ready : .empty
        }
        // Returning the caret cannot repair a changed draft.
        guard count == length else { return .length }
        guard selection == (expectedSelection ?? caret) else { return .selection }
        if let boundary = typingBoundary {
            guard let prior = field.text(boundary.range) else { return .unreadable }
            guard SHA256.hash(data: Data(prior.utf8)) == boundary.digest else { return .content }
            if text.isEmpty { return expectedSelection == nil ? .ready : .selection }
        }
        guard !text.isEmpty else { return .selection }
        guard let visible = field.text(range) else { return .unreadable }
        return visible.utf16.elementsEqual(text.utf16) ? .ready : .content
    }

    func matches() -> Bool { check() == .ready }

    /// Never treat a blank AX reading as proof that an unrelated field or
    /// part of a larger draft is available. The caller also checks stability.
    func blankInsertion() -> Self? {
        guard range.location == 0, range.length == length || trailingBreak == .retained, !text.isEmpty,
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
              selection.location > length, selection.location == count,
              selection.location - length + separator.utf16.count <= 32 else { return nil }
        let visible = NSRange(location: range.location, length: selection.location - range.location)
        guard let value = field.text(visible), value.utf16.count == visible.length,
              value.utf16.starts(with: text.utf16), let last = value.last else { return nil }
        let suffix = (value as NSString).substring(from: range.length)
        if suffix.allSatisfy(\.isWhitespace) {
            var expanded = Self(original: self, replacement: value)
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

    /// The focused editor owns all reads and writes. Only bounds queries
    /// on this temporary copy can be addressed to a descendant.
    func forDisplay() -> Self {
        guard let nested = field.nestedBounds, trackingBounds?.isEmpty != false,
              let geometry = nested(range, text) else { return self }
        var copy = self
        copy.field.bounds = geometry.bounds
        // Chromium counts paragraph separators in AXNumberOfCharacters
        // even when the editor and leaf marker ranges end at the caret.
        if let block = geometry.block, NSMaxRange(range) == length || geometry.coversTextEnd {
            copy.textBlock = {
                guard var current = block() else { return nil }
                if geometry.localStart > 0 {
                    guard let prefix, prefix.length == geometry.localStart,
                          prefix.paragraph.width == current.paragraph.width,
                          prefix.rect.minX - prefix.paragraph.minX ==
                              current.rect.minX - current.paragraph.minX else { return nil }
                    current.prefix = prefix
                }
                current.blankLineAdvance = blankLineAdvance
                return current
            }
        }
        return copy
    }

    /// Retain the measured tail for a later independent Drop in the same paragraph.
    func rememberContinuation() {
        guard !Task.isCancelled, let continuation, continuation.measurement == nil,
              let element = field.element, field.nestedBounds != nil,
              NSMaxRange(range) == length, range.length <= 4096,
              field.bounds(range)?.isEmpty != false, matches(),
              let block = forDisplay().textBlock?() else { return }
        let rows = block.lines(for: text, style: field.attributes?(range))
        guard let last = rows.last, !Task.isCancelled else { return }
        let measured = TextBlock.Prefix(length: (block.prefix?.length ?? 0) + range.length,
                                        rect: block.rect, paragraph: block.paragraph,
                                        rows: last.paragraphRow + 1,
                                        lastWidth: last.rect.maxX - block.rect.minX + last.trailingWidth,
                                        font: last.resolvedFont, kern: last.kern,
                                        endsInSpace: text.last?.isWhitespace == true,
                                        lineAdvance: last.lineAdvance, lineHeight: last.rect.height)
        continuation.measurement = .init(element: element, pid: recipient.pid, count: length, prefix: measured)
    }

    /// The paste event is asynchronous even after the paste engine returns.
    func confirmed(timeout: Duration = .milliseconds(600), patchCaret: NSRange? = nil,
                   stillCurrent: () -> Bool = { true }) async -> Self? {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        var expectedPatchCaret = patchCaret
        while !Task.isCancelled, stillCurrent() {
            var candidate = self
            if trailingBreak == .placeholder, field.count() == NSMaxRange(range) {
                candidate.length = NSMaxRange(range)
            }
            let state = candidate.check()
            if state == .ready {
                // Pin the observed length. An extra character alone cannot
                // prove that this Drop was the only content of the composer.
                if trailingBreak != .none {
                    let retained = range.location == 0 && candidate.length == range.length + 1
                        && field.text(NSRange(location: range.length, length: 1)) == "\n"
                    candidate.trailingBreak = retained ? .retained : .none
                }
                return candidate
            }
            // A short correction leaves the caret just after that phrase.
            // Return to the draft end only once, after proving the entire
            // new draft and the exact caret produced by the input event.
            if state == .focus { expectedPatchCaret = nil }
            if state == .selection, let expected = expectedPatchCaret,
               candidate.check(expectedSelection: expected) == .ready, stillCurrent(), !Task.isCancelled,
               field.focused() {
                expectedPatchCaret = nil
                _ = field.select(candidate.caret)
                continue
            }
            let now = ContinuousClock.now
            guard now < deadline else { return nil }
            do { try await Task.sleep(until: min(deadline, now.advanced(by: .milliseconds(50))), clock: .continuous) }
            catch { return nil }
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

    /// Post once so the editor owns Undo. A continuation leaves previous formatting
    /// intact by inserting only the suffix, then rebinds the whole confirmed draft.
    func replace(with replacement: String, using engine: AutoPasteEngine, appendOnly: Bool = false,
                 formatting: SmartFormattingProfile = .plain,
                 singlePatch: DropEditRequest.Patch? = nil,
                 diagnostics: DropEditDiagnostics? = nil,
                 willPost: @escaping @MainActor () -> Void = {},
                 stillCurrent: @escaping @MainActor () -> Bool = { true }) async -> Self? {
        guard !Task.isCancelled, stillCurrent(), !replacement.isEmpty,
              !text.isEmpty || appendOnly,
              replacement.utf16.count <= 32_000, matches() else { return nil }
        if replacement.utf16.elementsEqual(text.utf16) { return self }

        guard let plan = pastePlan(replacement, appendOnly: appendOnly, formatting: formatting),
              !plan.insertion.isEmpty, plan.displayed.utf16.count <= 32_000 else { return nil }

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

        // A short, unique Codex correction can use one targeted input event.
        // Check the full result including any local separator before narrowing
        // the selection. The rest of the draft remains part of every check.
        // WHY: docs/decisions/2026-12-29-drop-codex-edit.md
        let correction: (range: NSRange, text: String)?
        if !appendOnly, let patch = singlePatch, patch.range.length > 0,
           engine.canTypeCorrection(patch.replacement, in: recipient),
           let span = Range(patch.range, in: text),
           text.replacingCharacters(in: span, with: patch.replacement).utf16.elementsEqual(replacement.utf16) {
            correction = (NSRange(location: range.location + patch.range.location, length: patch.range.length),
                          patch.replacement)
        } else {
            correction = nil
        }
        let selectionRange = correction?.range ?? range
        // Select only at the posting boundary, after waiting for modifiers
        // and the clipboard. The take can expire during either wait.
        var selected = false
        var posted = false
        let selection = AutoPasteEngine.EditSelection(prepare: {
            guard !Task.isCancelled, stillCurrent(), matches() else { return false }
            if appendOnly { return true }
            guard field.select(selectionRange) else { return false }
            selected = true
            // Some editors publish the AX range on the next run loop. Wait
            // only while the original caret is still there. Never reselect.
            for attempt in 0...15 {
                guard !Task.isCancelled, stillCurrent(), field.focused() else { return false }
                let current = field.selection()
                if current == selectionRange { return check(expectedSelection: selectionRange) == .ready }
                guard (current == nil || current == caret), attempt < 15 else { return false }
                do { try await Task.sleep(for: .milliseconds(12)) } catch { return false }
            }
            return false
        }, isCurrent: {
            stillCurrent() && check(expectedSelection: appendOnly ? nil : selectionRange) == .ready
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
                if partial.trailingBreak == .placeholder, field.count() == NSMaxRange(partial.range) {
                    var consumed = partial
                    consumed.length = NSMaxRange(partial.range)
                    if consumed.matches() { return true }
                }
            }
            return false
        }, insertDirect: field.insertDirect, willPost: {
            posted = true
            willPost()
        }, allowsChunkedInsertion: appendOnly, singleUnicodeReplacement: correction != nil)
        let outcome = await engine.pasteWithOutcome(correction?.text ?? plan.insertion, formatting: plan.formatting,
                                                    to: recipient, editSelection: selection)
        // A busy renderer can still consume the paste after the first 600 ms.
        // Never collapse its selection or replay input once a write was possible.
        let timing = AutoPasteEngine.RestoreTiming.standard
        let timeout = Duration.milliseconds(timing.fallbackMs + timing.afterReadMs)
        let patchCaret = correction.map { NSRange(location: $0.range.location + $0.text.utf16.count, length: 0) }
        if outcome.pasted, var confirmed = await updated.confirmed(timeout: timeout, patchCaret: patchCaret,
                                                                  stillCurrent: stillCurrent) {
            confirmed.typingBoundary = nil
            continuation?.measurement = nil
            return confirmed
        }
        if posted {
            if let diagnostics, !Task.isCancelled, stillCurrent() {
                diagnostics.unconfirmed(updated.check(), singlePatch: correction != nil,
                                        originalSelected: selected && check(expectedSelection: selectionRange) == .ready)
            }
        } else if selected, check(expectedSelection: selectionRange) == .ready {
            _ = field.select(caret)
        }
        return nil
    }
}

extension DropEditTarget.Field {
    static func focusedField(pid: pid_t) -> Self? {
        guard pid > 0, pid != getpid(), !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.075)
        guard let object = read(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        let element = object as! AXUIElement
        let window = read(app, kAXFocusedWindowAttribute)
        return editor(element, pid: pid) {
            guard !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let current = read(app, kAXFocusedUIElementAttribute), CFEqual(current, element),
                  read(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else { return false }
            if let window {
                guard let current = read(app, kAXFocusedWindowAttribute), CFEqual(current, window) else { return false }
            }
            return true
        }
    }

    private static func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    static func editor(_ element: AXUIElement, pid: pid_t, focused: @escaping () -> Bool) -> Self? {
        AXUIElementSetMessagingTimeout(element, 0.075)
        var owner: pid_t = 0
        var writable = DarwinBoolean(false)
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid,
              let role = read(element, kAXRoleAttribute) as? String,
              [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role),
              read(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &writable) == .success,
              writable.boolValue else { return nil }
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
        func markerLength(_ node: AXUIElement) -> Int? {
            var marker: CFTypeRef?
            var length: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(element, "AXTextMarkerRangeForUIElement" as CFString,
                                                             node, &marker) == .success, let marker,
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
        return Self(selection: { selection(element) }, count: {
            (read(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
        }, text: { string(element, $0) }, select: { range in
            guard let value = parameter(range) else { return false }
            let result = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value)
            // A timeout leaves the outcome unknown. Only an exact read-back
            // permits the paste, even if the request itself returned success.
            return result == .success || result == .cannotComplete
        }, bounds: { bounds(element, $0) }, focused: focused, attributes: { range in
            query(kAXAttributedStringForRangeParameterizedAttribute, range, on: element) as? NSAttributedString
        }, frame: {
            frame(element)
        }, nestedBounds: { range, text in
            // Chromium contenteditable returns zero bounds on AXTextArea,
            // but exposes a local caret and at least a frame on AXStaticText.
            // WHY: docs/decisions/2026-12-19-drop-edit.md
            var remaining = 48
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
            return descend(element, parent: element, depth: 0)
        }, element: element, insertDirect: { text in
            guard focused() else { return false }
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
        })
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
