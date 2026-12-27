import AppKit
import ApplicationServices
import Carbon

/// Read the selection in the focused app, including read-only text. There
/// is no Copy fallback: the Translate shortcut must leave the clipboard alone.
enum TranslationSelection {
    private enum ReadError: Error { case unavailable }

    @MainActor
    static func capture() -> String? {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(), DropLocalEditor.keyWindow == nil,
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid > 0, pid != getpid() else { return nil }

        // The hotkey waits for this snapshot before opening the panel. Give
        // all AX messages one short deadline, scoped to these objects only.
        let deadline = ProcessInfo.processInfo.systemUptime + 0.1
        func ready(_ element: AXUIElement) -> Bool {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            return remaining > 0 && AXUIElementSetMessagingTimeout(element, Float(remaining)) == .success
        }
        func read(_ element: AXUIElement, _ key: String) throws -> CFTypeRef? {
            guard ready(element) else { throw ReadError.unavailable }
            var value: CFTypeRef?
            switch AXUIElementCopyAttributeValue(element, key as CFString, &value) {
            case .success: return value
            case .attributeUnsupported, .noValue: return nil
            default: throw ReadError.unavailable
            }
        }

        let app = AXUIElementCreateApplication(pid)
        guard let focused = try? read(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return nil }
        guard let selection = try? selectedText(attribute: { try read(element, $0) }, stringForRange: { range in
            guard ready(element) else { return nil }
            var value: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, range, &value
            ) == .success else { return nil }
            return value as? String
        }), !selection.isEmpty else { return nil }
        guard !IsSecureEventInputEnabled(), DropLocalEditor.keyWindow == nil,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let current = try? read(app, kAXFocusedUIElementAttribute), CFEqual(current, element) else { return nil }
        return selection
    }

    static func selectedText(attribute: (String) throws -> CFTypeRef?,
                             stringForRange: (AXValue) -> String?) rethrows -> String? {
        guard let role = try attribute(kAXRoleAttribute) as? String, role != kAXSecureTextFieldSubrole,
              try attribute(kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              (try attribute(NSAccessibility.Attribute.containsProtectedContent.rawValue) as? NSNumber)?.boolValue != true
        else { return nil }
        if let text = try attribute(kAXSelectedTextAttribute) as? String { return text }

        // Some apps expose only a range. Ask for exactly that span, never
        // the whole document or field value.
        guard let value = try attribute(kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let range = value as! AXValue
        var span = CFRange()
        guard AXValueGetValue(range, .cfRange, &span), span.location >= 0, span.length > 0 else { return nil }
        return stringForRange(range)
    }
}
