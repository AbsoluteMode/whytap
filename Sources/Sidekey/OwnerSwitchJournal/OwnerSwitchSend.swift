#if WHYTAP_OWNER_SWITCH_JOURNAL
import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// A submit gesture plus two empty readings of the same editor. This is
/// evidence of submission only. No gesture survives new text.
struct OwnerSwitchSend {
    enum Result: Equatable { case observe, discard, submit(String) }
    private var gesture: (time: TimeInterval, name: String)?
    private var cleared: TimeInterval?
    var settling: Bool { gesture != nil || cleared != nil }
    var clicked: Bool { gesture?.name == "sendButton" }

    mutating func inspect(empty: Bool, changed: Bool, trigger: String?, now: TimeInterval) -> Result {
        if let gesture, now - gesture.time > 1.5 { self.gesture = nil }
        if !empty {
            guard cleared == nil else { return .discard }
            if changed { gesture = nil }
            if let trigger { gesture = (now, trigger) }
            return .observe
        }
        let start = cleared ?? now
        cleared = start
        if let trigger, gesture == nil, now - start <= 0.12 { gesture = (now, trigger) }
        guard now - start >= 0.08 else { return .observe }
        if let gesture { return .submit(gesture.name) }
        return now - start >= 0.12 ? .discard : .observe
    }

    private static func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func parent(_ node: AXUIElement) -> AXUIElement? {
        guard let parent = attribute(node, kAXParentAttribute),
              CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
        return (parent as! AXUIElement)
    }

    private static func sendButton(_ node: AXUIElement) -> Bool {
        guard attribute(node, kAXRoleAttribute) as? String == kAXButtonRole else { return false }
        return [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].contains { key in
            guard let text = attribute(node, key) as? String else { return false }
            return isSendLabel(text)
        }
    }

    static func clickedSend(_ point: CGPoint, pid: pid_t, editor: AXUIElement) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.075)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
              var node = hit, let window = attribute(editor, kAXWindowAttribute),
              let other = attribute(node, kAXWindowAttribute), CFEqual(other, window) else { return false }
        for _ in 0..<4 {
            if sendButton(node) { return true }
            guard let next = parent(node) else { break }
            node = next
        }
        return false
    }

    static func safe(_ field: DropEditTarget.Field) -> Bool {
        guard let element = field.element, !IsSecureEventInputEnabled() else { return false }
        var role: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &role) {
        case .success:
            guard let name = role as? String else { return false }
            return name != kAXSecureTextFieldSubrole && name != "AXSearchField"
        case .attributeUnsupported, .noValue: return true
        default: return false
        }
    }

    static func isSendLabel(_ label: String) -> Bool {
        let name = label.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return ["send", "send message", "send prompt", "submit prompt",
                "отправить", "отправить сообщение", "отправить запрос"].contains { action in
            name == action || name.hasPrefix(action + " (")
        }
    }

    /// Web chats can qualify in any browser. Recognize unlabeled multiline
    /// editors in native chat clients and small containers with a Send button.
    static func isComposer(_ node: AXUIElement, bundleID: String) -> Bool {
        guard let role = attribute(node, kAXRoleAttribute) as? String,
              role == kAXTextAreaRole || role == kAXTextFieldRole else { return false }
        let labels = [kAXPlaceholderValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute]
            .compactMap { attribute(node, $0) as? String }.joined(separator: " ").lowercased()
        if ["search", "поиск", "password", "пароль", "token", "api key"].contains(where: labels.contains) {
            return false
        }
        if ["message", "prompt", "reply", "сообщени", "ответить", "спросите", "ask anything",
            "chat input", "follow-up"].contains(where: labels.contains) { return true }
        if role == kAXTextAreaRole,
           ["com.openai.codex", "com.openai.chat", "com.anthropic.claudefordesktop", "ru.keepcoder.Telegram",
            "org.telegram.desktop", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.apple.MobileSMS",
            "com.apple.iChat", "net.whatsapp.WhatsApp", "org.whispersystems.signal-desktop"].contains(bundleID) {
            return true
        }
        // Only immediate siblings in a small container. Never scan a conversation.
        var current = node
        for _ in 0..<3 {
            guard let container = parent(current) else { break }
            var count = 0
            var children: CFArray?
            if AXUIElementGetAttributeValueCount(container, kAXChildrenAttribute as CFString, &count) == .success,
               (1...12).contains(count),
               AXUIElementCopyAttributeValues(container, kAXChildrenAttribute as CFString, 0, count, &children) == .success,
               let nodes = children as? [AXUIElement], nodes.contains(where: sendButton) { return true }
            current = container
        }
        return false
    }
}
#endif
