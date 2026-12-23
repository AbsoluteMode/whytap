#if WHYTAP_OWNER_DROP_JOURNAL
import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Bound to the last verified Drop only. No raw key, clipboard, audio,
/// neighbour text or intermediate revision is written to the journal.
/// WHY: docs/decisions/2026-12-23-owner-drop-pairs.md
@MainActor
final class OwnerDropJournal {
    static let shared = OwnerDropJournal()
    private init() {}

    struct Insertion {
        let target: DropEditTarget
        let prior: OwnerDropDraft?
    }

    private struct Session {
        let id = UUID()
        let field: DropEditTarget.Field
        let pid: pid_t
        let bundleID: String
        var draft: OwnerDropDraft
    }

    private var active: Session?
    private var confirmation: Task<Void, Never>?
    private var poll: Task<Void, Never>?
    private var observer: AXObserver?
    private var events: Any?

    private var enabled: Bool {
        Bundle.main.object(forInfoDictionaryKey: "ExodiaLocalBuild") as? String == "arm64" &&
            Bundle.main.object(forInfoDictionaryKey: "ExodiaBuildComposition") != nil &&
            OwnerDropLog.shared.isEnabled
    }

    func prepare(_ text: String, formatting: SmartFormattingProfile,
                 to recipient: AutoPasteEngine.RememberedTarget?) -> Insertion? {
        guard enabled, let recipient, let field = DropEditTarget.Field.focusedField(pid: recipient.pid),
              Self.safe(field) else { return nil }
        let plain = formatting.usesRichPaste ? SmartRichTextPaste.make(text)?.plainText ?? text : text
        guard let target = DropEditTarget(recipient: recipient, field: field, text: plain)
        else { return nil }
        var prior: OwnerDropDraft?
        if let active, active.pid == recipient.pid, let old = active.field.element,
           let current = field.element, CFEqual(old, current), field.selection()?.length == 0,
           let value = Self.read(field), active.draft.canAppend(at: target.range.location, in: value) {
            prior = active.draft
        }
        return Insertion(target: target, prior: prior)
    }

    func posted(_ insertion: Insertion?) {
        stop()
        guard let insertion else { return }
        confirmation = Task {
            guard let target = await insertion.target.confirmed(), !Task.isCancelled else { return }
            start(target, continuing: insertion.prior)
        }
    }

    /// Edit already verified the full visible replacement, including an
    /// appended voice take. Its displayed result becomes the new baseline.
    func revised(_ target: DropEditTarget) {
        stop()
        if enabled { start(target, continuing: nil) }
    }

    private func start(_ target: DropEditTarget, continuing prior: OwnerDropDraft?) {
        let pid = target.recipient.pid
        guard let element = target.field.element,
              let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
              let value = Self.read(target.field),
              let draft = OwnerDropDraft(text: target.text, range: target.range, value: value, continuing: prior)
        else { return }
        let session = Session(field: target.field, pid: pid, bundleID: bundleID, draft: draft)
        active = session
        let sessionID = session.id
        events = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.active?.id == sessionID else { return }
                if event.type == .keyDown {
                    guard Self.isReturn(event.keyCode, modifiers: event.modifierFlags),
                          !event.isARepeat else { return }
                    self.sample(trigger: "return")
                } else if let point = event.cgEvent?.location, Self.isSendButton(point, pid: pid) {
                    self.sample(trigger: "sendButton")
                }
            }
        }
        guard events != nil else { stop(); return }
        // Some web editors omit AX value notifications. Poll those fields
        // too, and double-check focus even if no value change arrives.
        var candidate: AXObserver?
        let callback: AXObserverCallback = { _, element, _, _ in
            MainActor.assumeIsolated {
                let journal = OwnerDropJournal.shared
                if let bound = journal.active?.field.element, CFEqual(bound, element) {
                    journal.sample()
                }
            }
        }
        if AXObserverCreate(pid, callback, &candidate) == .success, let candidate,
           AXObserverAddNotification(candidate, element, kAXValueChangedNotification as CFString, nil) == .success {
            observer = candidate
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(candidate), .commonModes)
        }
        schedule()
    }

    private func schedule() {
        poll?.cancel()
        let delay = active?.draft.settling == true ? 90 : (observer == nil ? 150 : 500)
        poll = Task {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            sample()
        }
    }

    private func sample(trigger: String? = nil) {
        guard var session = active else { return }
        let result: OwnerDropDraft.Result
        let now = ProcessInfo.processInfo.systemUptime
        if let current = Self.read(session.field) {
            result = session.draft.observe(current, at: now, trigger: trigger)
        } else if NSWorkspace.shared.frontmostApplication?.processIdentifier == session.pid,
                  Self.safe(session.field), let count = session.field.count() {
            result = session.draft.buttonLostFocus(count: count, clicked: trigger == "sendButton", at: now)
        } else {
            stop()
            return
        }
        guard active?.id == session.id else { return }
        switch result {
        case .observing:
            active = session
            schedule()
        case .discard:
            stop()
        case .submit(let action):
            stop()
            OwnerDropLog.shared.submit(id: session.id, bundleID: session.bundleID,
                                       before: session.draft.before, after: session.draft.latest,
                                       trigger: action, at: Date())
        }
    }

    private func stop() {
        confirmation?.cancel()
        confirmation = nil
        poll?.cancel()
        poll = nil
        if let events { NSEvent.removeMonitor(events) }
        events = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            if let field = active?.field.element {
                AXObserverRemoveNotification(observer, field, kAXValueChangedNotification as CFString)
            }
        }
        observer = nil
        active = nil
    }

    private static func safe(_ field: DropEditTarget.Field) -> Bool {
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

    private static func read(_ field: DropEditTarget.Field) -> String? {
        guard field.focused(), safe(field), let n = field.count(), (0...32_000).contains(n) else { return nil }
        if n == 0 { return "" }
        guard let text = field.text(NSRange(location: 0, length: n)), text.utf16.count == n else { return nil }
        return text
    }

    static func isReturn(_ code: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        (code == kVK_Return || code == kVK_ANSI_KeypadEnter) &&
            modifiers.intersection([.shift, .option]).isEmpty
    }

    static func isSendLabel(_ label: String) -> Bool {
        let name = label.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return ["send", "send message", "send prompt", "submit", "submit prompt",
                "отправить", "отправить сообщение", "отправить запрос"].contains { action in
            name == action || name.hasPrefix(action + " (")
        }
    }

    private static func isSendButton(_ point: CGPoint, pid: pid_t) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.075)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
              var node = hit else { return false }
        for _ in 0..<4 {
            func attribute(_ key: String) -> CFTypeRef? {
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
                return value
            }
            if attribute(kAXRoleAttribute) as? String == kAXButtonRole {
                return [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].contains { key in
                    guard let text = attribute(key) as? String else { return false }
                    return isSendLabel(text)
                }
            }
            guard let parent = attribute(kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
            node = parent as! AXUIElement
        }
        return false
    }
}
#endif
