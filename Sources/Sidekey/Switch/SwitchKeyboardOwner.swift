import AppKit
import ApplicationServices
import Carbon.HIToolbox
import os

/// A window that takes the keyboard while another app stays in front:
/// Raycast, Spotlight, a terminal's hotkey window.
struct SwitchPanel: Equatable {
    let pid: pid_t
    /// Switch stays out of it, as it does when this app is in front.
    let quiet: Bool
}

/// `NSWorkspace` names the app in front. A nonactivating panel over it gets
/// the keys, so the text before the cursor has to be asked of the panel.
// WHY: docs/decisions/2026-12-29-switch-panels.md
enum SwitchKeyboardOwner {
    /// What macOS says about the keyboard.
    struct Answer: Equatable {
        let pid: pid_t
        /// A text cursor stands in this process now.
        let hasCursor: Bool
    }

    enum Reading: Equatable {
        /// The app in front has the keys itself.
        case front
        case panel(SwitchPanel)
        /// No answer in time, as on a busy Mac. What was known before
        /// holds until the next key asks again.
        case unknown

        /// A word typed into `panel` (nil: into the app in front) may still
        /// be edited there: the keyboard is not known to be elsewhere.
        func allowsEdit(in panel: SwitchPanel?) -> Bool {
            switch self {
            case .unknown: return true
            case .front: return panel == nil
            case .panel(let now): return now == panel
            }
        }
    }

    /// Whytap's own panels are followed by `SwitchLocalEditor`, so they
    /// change nothing here. For a moment macOS can name the Dock or the
    /// menu bar: only a process with a text cursor counts. One without a
    /// bundle identifier is unknown: stay out of it.
    static func reading(_ answer: Answer?, front: pid_t?, whytap: pid_t = getpid(),
                        bundleID: (pid_t) -> String?) -> Reading {
        guard let answer, let front else { return .unknown }
        guard answer.pid != front, answer.pid != whytap, answer.hasCursor else { return .front }
        let quiet = bundleID(answer.pid).map(LayoutSwitchController.quietApps.contains) ?? true
        return .panel(SwitchPanel(pid: answer.pid, quiet: quiet))
    }

    static func read() -> Reading {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return reading(ask(front: front), front: front) {
            NSRunningApplication(processIdentifier: $0)?.bundleIdentifier
        }
    }

    // MARK: - Asking

    private static let queue = DispatchQueue(label: "com.rootwise.sidekey.switch-owner", qos: .userInteractive)
    private static let asking = OSAllocatedUnfairLock(initialState: false)
    /// The event tap holds every key of the system while it waits.
    private static let patience: DispatchTimeInterval = .milliseconds(30)

    /// Nil when macOS gives no answer in time. A messaging timeout on the
    /// system-wide element would change the limit for the whole process, so
    /// the wait is bounded here. One stuck question blocks no later key.
    private static func ask(front: pid_t?) -> Answer? {
        guard asking.withLock({ busy in
            defer { busy = true }
            return !busy
        }) else { return nil }
        let answer = OSAllocatedUnfairLock<Answer?>(initialState: nil)
        let answered = DispatchSemaphore(value: 0)
        queue.async {
            let found = focusedApplication().map { pid in
                Answer(pid: pid, hasCursor: pid == front || pid == getpid() || hasCursor(pid))
            }
            answer.withLock { $0 = found }
            asking.withLock { $0 = false }
            answered.signal()
        }
        guard answered.wait(timeout: .now() + patience) == .success else { return nil }
        return answer.withLock { $0 }
    }

    private static func read(_ element: AXUIElement, _ name: String, _ type: CFTypeID) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
              let value, CFGetTypeID(value) == type else { return nil }
        return value
    }

    private static func focusedApplication() -> pid_t? {
        guard let app = read(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute, AXUIElementGetTypeID())
        else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(app as! AXUIElement, &pid) == .success, pid > 0 else { return nil }
        return pid
    }

    /// Reads where the cursor is, never the text.
    private static func hasCursor(_ pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.015)
        guard let field = read(app, kAXFocusedUIElementAttribute, AXUIElementGetTypeID()) else { return false }
        AXUIElementSetMessagingTimeout(field as! AXUIElement, 0.015)
        return read(field as! AXUIElement, kAXSelectedTextRangeAttribute, AXValueGetTypeID()) != nil
    }
}

/// When to ask again. macOS sends no notice when a panel opens or closes,
/// but a shortcut, a click, Escape, Return or a pause comes before it.
/// Asking at every key would add work to all typing.
struct SwitchOwnerWatch {
    static let pause: TimeInterval = 1
    private var due = true
    private var lastKey: TimeInterval = 0

    mutating func mayHaveMoved() { due = true }

    /// True when the owner has to be read before this key is followed.
    mutating func shouldAsk(keyCode: UInt16, modifiers: SwitchSession.Modifiers, now: TimeInterval) -> Bool {
        defer { lastKey = now }
        guard Self.types(keyCode), !modifiers.command, !modifiers.control, !modifiers.option else {
            due = true
            return false
        }
        defer { due = false }
        return due || now - lastKey > Self.pause
    }

    /// Letters, digits, marks, Space and Backspace. Every other key can
    /// move the focus or close the panel.
    private static func types(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case kVK_Return, kVK_Tab, kVK_Escape: return false
        default: return keyCode <= SwitchSession.backspaceKey
        }
    }
}
