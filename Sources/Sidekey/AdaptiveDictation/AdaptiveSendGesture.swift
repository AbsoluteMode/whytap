import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// A possible send, pending confirmation that the watched editor cleared.
/// The passive monitor exists only for the current take. Only the gesture
/// leaves this scope, never a key, pointer location or button label.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
enum AdaptiveSendGesture: Equatable {
    case enter, sendButton

    @MainActor
    static func watch(pid: pid_t, _ send: @escaping @MainActor (AdaptiveSendGesture) -> Void) -> (() -> Void)? {
        let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            MainActor.assumeIsolated {
                switch event.type {
                case .keyDown:
                    guard isEnter(event.keyCode, modifiers: event.modifierFlags, repeating: event.isARepeat),
                          canObserve(pid) else { return }
                    send(.enter)
                case .leftMouseDown:
                    // AX calls can block briefly. Check the foreground app again afterwards.
                    guard canObserve(pid), let point = event.cgEvent?.location,
                          hitSendButton(at: point, pid: pid), canObserve(pid) else { return }
                    send(.sendButton)
                default: break
                }
            }
        }
        guard let monitor else { return nil }
        return { NSEvent.removeMonitor(monitor) }
    }

    @MainActor
    private static func canObserve(_ pid: pid_t) -> Bool {
        !IsSecureEventInputEnabled() && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    static func isEnter(_ code: UInt16, modifiers: NSEvent.ModifierFlags, repeating: Bool) -> Bool {
        !repeating && (code == kVK_Return || code == kVK_ANSI_KeypadEnter)
            && modifiers.intersection([.shift, .option]).isEmpty
    }

    static func isSendLabel(_ label: String) -> Bool {
        let name = label.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return ["send", "send message", "send prompt", "submit", "submit prompt",
                "отправить", "отправить сообщение", "отправить запрос"].contains { action in
            name == action || name.hasPrefix(action + " (")
        }
    }

    private static func hitSendButton(at point: CGPoint, pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.075)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
              let hit else { return false }

        func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
            return value
        }
        return matchesButton(hit, pid: pid, owner: { node in
            var id: pid_t = 0
            guard AXUIElementGetPid(node, &id) == .success else { return nil }
            AXUIElementSetMessagingTimeout(node, 0.075)
            return id
        }, string: { attribute($0, $1) as? String }, parent: { node in
            guard let value = attribute(node, kAXParentAttribute),
                  CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        })
    }

    /// A click may land on the button's icon. Stop at the nearest button,
    /// and only inspect its accessibility labels in the watched process.
    static func matchesButton<Node>(_ hit: Node, pid: pid_t, owner: (Node) -> pid_t?,
                                    string: (Node, String) -> String?, parent: (Node) -> Node?) -> Bool {
        var node = hit
        for depth in 0..<4 {
            guard owner(node) == pid else { return false }
            if string(node, kAXRoleAttribute) == kAXButtonRole {
                return [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].contains { key in
                    guard let label = string(node, key) else { return false }
                    return isSendLabel(label)
                }
            }
            guard depth < 3, let next = parent(node) else { return false }
            node = next
        }
        return false
    }
}
