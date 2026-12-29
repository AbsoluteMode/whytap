import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Build the entire edit before deleting anything. Copies keep the routing
/// of the physical key. Posting through its tap proxy places the correction
/// before that key (including Return) and any later keys already queued.
// WHY: docs/decisions/2026-12-26-switch-writing.md
enum SwitchKeyDelivery {
    enum Suffix {
        case matches, changed, unavailable

        /// The panel was found a moment ago and may have closed since. Only
        /// the exact text before its cursor shows that it is still there.
        func permits(_ edit: SwitchEdit, in panel: SwitchPanel?, beforeReturn: Bool) -> Bool {
            panel == nil ? permits(edit, beforeReturn: beforeReturn) : self == .matches
        }

        func permits(_ edit: SwitchEdit, beforeReturn: Bool) -> Bool {
            switch self {
            case .matches: return true
            case .changed: return false
            case .unavailable:
                // A field without range access can still correct one
                // just-typed word or remove the space just observed. Never
                // delete an earlier word or submit an unverified change.
                if beforeReturn { return false }
                let original = edit.original
                let word = original.hasSuffix(" ") ? original.dropLast() : original[...]
                return !word.contains(" ")
            }
        }
    }

    /// Ask only for the range immediately before the insertion point,
    /// never the contents of the field. Bound all calls on the tap thread.
    static func suffix(_ original: String, in pid: pid_t) -> Suffix {
        guard pid > 0, pid != getpid(), !IsSecureEventInputEnabled() else { return .changed }
        if original.isEmpty { return .matches }
        let app = AXUIElementCreateApplication(pid)
        // The first request can wake accessibility in the target app.
        // Once awake, a local range lookup normally takes under 1 ms.
        var deadline = ProcessInfo.processInfo.systemUptime + 0.060
        func available(_ element: AXUIElement) -> Bool {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            return remaining > 0 && AXUIElementSetMessagingTimeout(element, Float(remaining)) == .success
        }
        func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard available(element), AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success
            else { return nil }
            return value
        }
        guard let focus = read(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID() else { return .unavailable }
        deadline = min(deadline, ProcessInfo.processInfo.systemUptime + 0.025)
        let field = focus as! AXUIElement
        guard read(field, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else { return .changed }
        // At high typing rates the last letter can still be queued in
        // the editor. Never relax the comparison or follow a focus change.
        for attempt in 0...5 {
            if attempt > 0 {
                guard ProcessInfo.processInfo.systemUptime + 0.003 < deadline else { return .changed }
                usleep(2_000)
                guard let now = read(app, kAXFocusedUIElementAttribute), CFEqual(now, field) else { return .changed }
            }
            var selection = CFRange()
            guard let selected = read(field, kAXSelectedTextRangeAttribute),
                  CFGetTypeID(selected) == AXValueGetTypeID(),
                  AXValueGetValue(selected as! AXValue, .cfRange, &selection) else {
                return attempt == 0 ? .unavailable : .changed
            }
            guard selection.length == 0 else { return .changed }
            let result = check(original, selection: selection) { range in
                var range = range
                var value: CFTypeRef?
                guard let parameter = AXValueCreate(.cfRange, &range), available(field),
                      AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString,
                                                                 parameter, &value) == .success else { return nil }
                return value as? String
            }
            if result == .matches || (attempt == 0 && result == .unavailable) { return result }
        }
        return .changed
    }

    static func check(_ original: String, selection: CFRange, read: (CFRange) -> String?) -> Suffix {
        let length = original.utf16.count
        guard selection.length == 0, selection.location >= length else { return .changed }
        guard let actual = read(CFRange(location: selection.location - length, length: length))
        else { return .unavailable }
        return actual.utf16.elementsEqual(original.utf16) ? .matches : .changed
    }

    static func events(for edit: SwitchEdit, replacing key: CGEvent) -> [CGEvent]? {
        guard !edit.text.contains(where: \.isNewline) else { return nil }
        var events: [CGEvent] = []
        func append(_ code: Int, _ text: String) -> Bool {
            let units = Array(text.utf16)
            for type in [CGEventType.keyDown, .keyUp] {
                guard let event = key.copy() else { return false }
                event.type = type
                event.flags = []
                event.setIntegerValueField(.keyboardEventKeycode, value: Int64(code))
                event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
                event.setIntegerValueField(.eventSourceUserData, value: SpaceHoldMonitor.syntheticEventTag)
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                events.append(event)
            }
            return true
        }
        for _ in 0..<edit.deleteCount {
            guard append(kVK_Delete, "\u{7f}") else { return nil }
        }
        for character in edit.text {
            guard append(character == " " ? kVK_Space : kVK_ANSI_A, String(character)) else { return nil }
        }
        return events
    }
}
