import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Bound before Drop pastes. The only text retained is Drop's own plain string.
/// WHY: docs/decisions/2026-12-19-drop-edit.md
@MainActor
struct DropEditTarget {
    struct Field {
        let selection: () -> NSRange?
        let count: () -> Int?
        let text: (NSRange) -> String?
        let select: (NSRange) -> Bool
        let bounds: (NSRange) -> CGRect?
        let focused: () -> Bool
        var attributes: ((NSRange) -> NSAttributedString?)?
        var frame: (() -> CGRect?)?
    }

    let recipient: AutoPasteEngine.RememberedTarget
    let field: Field
    let text: String
    let range: NSRange
    private var length: Int
    private var mayConsumeEmptyLine = false

    init?(recipient: AutoPasteEngine.RememberedTarget, field: Field, text: String) {
        guard !text.isEmpty, text.utf16.count <= 32_000, field.focused(),
              let selection = field.selection(), let count = field.count(),
              count >= 0, count <= Int(Int32.max),
              selection.location >= 0, selection.location <= count,
              selection.length >= 0, selection.length <= count - selection.location else { return nil }
        self.recipient = recipient
        self.field = field
        self.text = text
        range = NSRange(location: selection.location, length: text.utf16.count)
        length = count - selection.length + range.length
        // A blank contenteditable paragraph can expose its placeholder <br>
        // as a single AX newline. WebKit removes it on the first insertion.
        // A real newline in a native editor can stay, so verify both outcomes.
        if selection.length == 0, count - selection.location == 1 {
            let suffix = min(count, 2)
            mayConsumeEmptyLine = field.text(NSRange(location: count - suffix, length: suffix))
                == (suffix == 1 ? "\n" : "\n\n")
        }
    }

    private init(original: Self, replacement: String) {
        recipient = original.recipient
        field = original.field
        text = replacement
        range = NSRange(location: original.range.location, length: text.utf16.count)
        length = original.length - original.range.length + range.length
    }

    private var caret: NSRange { NSRange(location: NSMaxRange(range), length: 0) }

    func matches(selected: Bool = false) -> Bool {
        field.focused() && field.selection() == (selected ? range : caret)
            && field.count() == length && field.text(range)?.utf16.elementsEqual(text.utf16) == true
    }

    /// The paste event is asynchronous even after the paste engine returns.
    func confirmed() async -> Self? {
        for _ in 0..<12 {
            if Task.isCancelled { return nil }
            var candidate = self
            if mayConsumeEmptyLine, field.count() == NSMaxRange(range) {
                candidate.length = NSMaxRange(range)
            }
            // Pin the observed length for every subsequent check and edit.
            candidate.mayConsumeEmptyLine = false
            if candidate.matches() { return candidate }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return nil }
        }
        return nil
    }

    /// Select only at the posting boundary, after waiting for the clipboard and
    /// modifiers. Use the editor's own paste so Undo works in web composers too.
    func replace(with replacement: String, using engine: AutoPasteEngine) async -> Self? {
        guard !Task.isCancelled, matches() else { return nil }
        if replacement == text { return self }
        var selected = false
        let selection = AutoPasteEngine.EditSelection(prepare: {
            guard !Task.isCancelled, matches(), field.select(range) else { return false }
            selected = true
            // Some editors publish the AX range on the next run loop. Wait
            // only while the original caret is still there. Never reselect.
            for attempt in 0...15 {
                guard !Task.isCancelled, field.focused() else { return false }
                let current = field.selection()
                if current == range { return matches(selected: true) }
                guard current == caret, attempt < 15 else { return false }
                do { try await Task.sleep(for: .milliseconds(12)) } catch { return false }
            }
            return false
        }, isCurrent: {
            matches(selected: true)
        })
        let outcome = await engine.pasteWithOutcome(replacement, to: recipient, editSelection: selection)
        let updated = Self(original: self, replacement: replacement)
        if outcome.pasted, let confirmed = await updated.confirmed() { return confirmed }
        if selected, matches(selected: true) { _ = field.select(caret) }
        return nil
    }
}

extension DropEditTarget.Field {
    static func focusedField(pid: pid_t) -> Self? {
        guard pid > 0, pid != getpid(), !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.075)
        func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
            return value
        }
        guard let object = read(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        let element = object as! AXUIElement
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
        func query(_ key: String, _ range: NSRange) -> CFTypeRef? {
            var result: CFTypeRef?
            guard let value = parameter(range),
                  AXUIElementCopyParameterizedAttributeValue(element, key as CFString, value, &result) == .success
            else { return nil }
            return result
        }
        return Self(selection: {
            var raw = CFRange()
            guard let value = read(element, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID(),
                  AXValueGetValue(value as! AXValue, .cfRange, &raw) else { return nil }
            return NSRange(location: raw.location, length: raw.length)
        }, count: {
            (read(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
        }, text: { range in
            if let exact = query(kAXStringForRangeParameterizedAttribute, range) as? String { return exact }
            return (query(kAXAttributedStringForRangeParameterizedAttribute, range) as? NSAttributedString)?.string
        }, select: { range in
            guard let value = parameter(range) else { return false }
            let result = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value)
            // A timeout leaves the outcome unknown. Only an exact read-back
            // permits the paste, even if the request itself returned success.
            return result == .success || result == .cannotComplete
        }, bounds: { range in
            var rect = CGRect.zero
            guard let value = query(kAXBoundsForRangeParameterizedAttribute, range), CFGetTypeID(value) == AXValueGetTypeID(),
                  AXValueGetValue(value as! AXValue, .cgRect, &rect), !rect.isNull, !rect.isInfinite else { return nil }
            return rect
        }, focused: {
            guard !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let current = read(app, kAXFocusedUIElementAttribute), CFEqual(current, element),
                  read(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else { return false }
            return true
        }, attributes: { range in
            query(kAXAttributedStringForRangeParameterizedAttribute, range) as? NSAttributedString
        }, frame: {
            var point = CGPoint.zero
            var size = CGSize.zero
            guard let origin = read(element, kAXPositionAttribute), CFGetTypeID(origin) == AXValueGetTypeID(),
                  AXValueGetValue(origin as! AXValue, .cgPoint, &point),
                  let dimensions = read(element, kAXSizeAttribute), CFGetTypeID(dimensions) == AXValueGetTypeID(),
                  AXValueGetValue(dimensions as! AXValue, .cgSize, &size) else { return nil }
            return CGRect(origin: point, size: size)
        })
    }
}
