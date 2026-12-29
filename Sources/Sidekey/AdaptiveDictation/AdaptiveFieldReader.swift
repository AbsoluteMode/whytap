import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// The field a take is pasted into, captured at the paste boundary, right
/// before Cmd+V.
struct AdaptiveFieldHandle {
    let pid: pid_t
    let element: AXUIElement
    fileprivate let processIdentity: String?
    fileprivate let capturedFacts: AdaptiveFieldFacts?

    init(pid: pid_t, element: AXUIElement, processIdentity: String? = nil, capturedFacts: AdaptiveFieldFacts? = nil) {
        self.pid = pid
        self.element = element
        self.processIdentity = processIdentity
        self.capturedFacts = capturedFacts
    }
}

/// Captures, watches and reads the field a take went into. Every check runs
/// on the field's identity and security metadata before its text is touched;
/// each read is a range bounded by the length the field reports, only from the
/// element that still has keyboard focus. Reads stay in memory; nothing is
/// logged.
@MainActor
protocol AdaptiveFieldAccess: AnyObject {
    /// The focused field of the frontmost target app, if the gate allows it.
    /// Reads no text.
    func capture(pid: pid_t) -> AdaptiveFieldHandle?
    /// Why the last capture returned nil, as a fixed name.
    var lastRefusal: String? { get }
    /// A failed focus lookup while Cmd+V is in flight can be retried before
    /// the first read. Never adopt another element.
    func pasteFocus(_ handle: AdaptiveFieldHandle) -> AdaptivePasteFocus
    /// The field's text; `.focusLeft` when keyboard focus verifiably moved
    /// away (another element or app, the app quit); `.unreadable` when the
    /// same field is still focused but cannot be read now (an AX failure,
    /// changed security metadata, a field over the transfer bound).
    func read(_ handle: AdaptiveFieldHandle) -> AdaptiveFieldRead
    /// Sending may take focus before the gesture arrives. Check only the
    /// original editor's length, without reading any text or selection.
    /// Only an identified Send click can skip the Return window check.
    func countAfterSend(_ handle: AdaptiveFieldHandle, gesture: AdaptiveSendGesture?) -> Int?
    /// Tells when the field's value changes, when focus leaves it and when it
    /// goes away. Carries no text. nil when the app offers no notifications:
    /// the observation then polls.
    func watch(_ handle: AdaptiveFieldHandle,
               onChange: @escaping @MainActor (AdaptiveFieldChange) -> Void) -> AdaptiveFieldWatch?
    /// Electron and Chromium apps build their accessibility tree only on
    /// request. When the target app's focused element is not a readable field,
    /// asks that app (only it) to expose its fields; the lease undoes it.
    func exposeFields(pid: pid_t) -> AdaptiveAccessibilityLease?
}

extension AdaptiveFieldAccess {
    var lastRefusal: String? { nil }
    func countAfterSend(_ handle: AdaptiveFieldHandle, gesture: AdaptiveSendGesture?) -> Int? { nil }
}

enum AdaptivePasteFocus { case confirmed, pending, lost, denied }

enum AdaptiveFieldRead: Equatable {
    /// The field's text and, when the field reports it, the end of its
    /// selection (the caret, UTF-16 offset): right after a paste it sits at
    /// the end of the pasted text.
    case text(String, caret: Int? = nil)
    case focusLeft
    case unreadable
}

/// The system-wide focus lookup, with a confirmed absence told apart from a
/// failed query (timeout, IPC error).
enum AdaptiveFocus {
    case element(AXUIElement)
    case none
    case cannotComplete
    case failed
}

/// Metadata from the frontmost target, used only when macOS cannot complete
/// its system-wide query. The editor must independently report keyboard focus
/// in the same window that the application reports as focused.
struct AdaptiveAppFocus {
    let element: AXUIElement
    let window: AXUIElement
    let editorWindow: AXUIElement
    let frontmost: Bool
    let focused: Bool
}

enum AdaptiveFieldChange: Equatable {
    case value
    case focusLeft
    case removed
}

@MainActor
protocol AdaptiveFieldWatch: AnyObject {
    func cancel()
}

/// Undoes what `exposeFields` turned on. Releasing twice does nothing.
@MainActor
final class AdaptiveAccessibilityLease {
    let pid: pid_t
    private var undo: (() -> Void)?

    init(pid: pid_t, undo: @escaping () -> Void) {
        self.pid = pid
        self.undo = undo
    }

    func release() {
        undo?()
        undo = nil
    }
}

/// Upper bound on a field's text Adaptive Dictation reads (UTF-16 units).
enum AdaptiveFieldLimits {
    static let maxFieldLength = 20_000
}

@MainActor
final class AXAdaptiveFieldAccess: AdaptiveFieldAccess {
    nonisolated static let messagingTimeout: Float = 0.25

    /// The Accessibility and workspace calls the access makes; tests replace
    /// them. Each returns nil on any failure.
    struct System {
        var frontmostPID: () -> pid_t?
        /// The system-wide focused element (keyboard focus).
        var focusedElement: () -> AXUIElement?
        var elementPID: (AXUIElement) -> pid_t?
        var isRunning: (pid_t) -> Bool
        /// Identity and security metadata only: never the field's text.
        var facts: (AXUIElement, pid_t) -> AdaptiveFieldFacts
        /// `AXNumberOfCharacters`; nil when the field does not report it.
        var characterCount: (AXUIElement) -> Int?
        /// `AXStringForRange`: transfers only the requested range.
        var string: (AXUIElement, CFRange) -> String?
        /// `AXSelectedTextRange`; nil when the field does not report it.
        var selection: ((AXUIElement) -> CFRange?)? = nil
        /// A Boolean attribute of the app element; nil when it cannot be read.
        var appFlag: (pid_t, String) -> Bool?
        /// Sets a Boolean attribute of the app element; true on success.
        var setAppFlag: (pid_t, String, Bool) -> Bool
        /// The running process behind a pid (bundle and launch time); nil
        /// when none runs. A reused pid gives a different identity.
        var processIdentity: (pid_t) -> String?
        /// AX notifications on the field (value, removal) and on its app (focus).
        var watch: @MainActor (AdaptiveFieldHandle, @escaping @MainActor (AdaptiveFieldChange) -> Void) -> AdaptiveFieldWatch?
        /// The focus lookup with a failed query told apart from no focused
        /// element. Without it, `focusedElement` nil counts as none.
        var focus: (() -> AdaptiveFocus)? = nil
        /// Secure event input right now, without an AX call (it cannot
        /// block). Without it, the app element's metadata is asked.
        var secureInput: (() -> Bool)? = nil
        var appFocus: ((pid_t) -> AdaptiveAppFocus?)? = nil
        /// Return can move focus to a non-editor in the same window.
        var sendWindow: ((AdaptiveFieldHandle) -> Bool)? = nil
    }

    /// Electron answers `AXManualAccessibility`; Chromium browsers and other
    /// web views `AXEnhancedUserInterface`. Tried in this order.
    static let exposeAttributes = ["AXManualAccessibility", "AXEnhancedUserInterface"]

    private let system: System

    init(system: System = .live) { self.system = system }

    private(set) var lastRefusal: String?

    func capture(pid: pid_t) -> AdaptiveFieldHandle? {
        lastRefusal = nil
        guard system.frontmostPID() == pid else { lastRefusal = "notFrontmost"; return nil }
        let identity = system.processIdentity(pid)
        let element: AXUIElement
        switch lookupFocus(for: pid) {
        case .cannotComplete, .failed: lastRefusal = "axError"; return nil
        case .none: lastRefusal = "noFocusedElement"; return nil
        case .element(let focused):
            guard system.elementPID(focused) == pid, system.frontmostPID() == pid else {
                lastRefusal = "focusInOtherApp"
                return nil
            }
            element = focused
        }
        let facts = system.facts(element, pid)
        if let refusal = AdaptiveFieldGate.refusal(facts) {
            lastRefusal = refusal
            return nil
        }
        return AdaptiveFieldHandle(pid: pid, element: element, processIdentity: identity, capturedFacts: facts)
    }

    /// The same element still has keyboard focus: its app is frontmost, the
    /// focus query confirms that same element, and the gate still allows
    /// it. An app keeps its own focused element while another app is in
    /// front, so that alone is not focus.
    func pasteFocus(_ handle: AdaptiveFieldHandle) -> AdaptivePasteFocus {
        let pid = handle.pid
        guard let identity = handle.processIdentity, let captured = handle.capturedFacts,
              system.processIdentity(pid) == identity, system.frontmostPID() == pid,
              system.elementPID(handle.element) == pid else { return .lost }
        guard !secureInputActive(pid) else { return .denied }
        let before = focusLoss(handle)
        if before == .focusLeft { return .lost }
        let facts = system.facts(handle.element, pid)
        guard facts == captured, AdaptiveFieldGate.allowsRead(facts) else { return .denied }
        let after = focusLoss(handle)
        guard after != .focusLeft, system.processIdentity(pid) == identity,
              system.frontmostPID() == pid else { return .lost }
        guard !secureInputActive(pid) else { return .denied }
        return before == nil && after == nil ? .confirmed : .pending
    }

    /// Why the field may not be read now, or nil when it may. The gate's
    /// metadata calls can block; focus is confirmed both before and after
    /// them, so the last thing checked is keyboard focus.
    private func stop(_ handle: AdaptiveFieldHandle) -> AdaptiveFieldRead? {
        if let lost = focusLoss(handle) { return lost }
        let gate = allowed(handle.element, pid: handle.pid)
        if let lost = focusLoss(handle) { return lost }
        return gate ? nil : .unreadable
    }

    /// nil while the field has keyboard focus. Focus left only when that is
    /// verified: the process is gone, another app is in front, or another
    /// element has focus. A lookup that fails or reports no focused element
    /// proves nothing, so it is unreadable and the kept text is dropped.
    private func focusLoss(_ handle: AdaptiveFieldHandle) -> AdaptiveFieldRead? {
        guard system.isRunning(handle.pid) else { return .focusLeft }
        guard let front = system.frontmostPID() else { return .unreadable }
        guard front == handle.pid else { return .focusLeft }
        switch lookupFocus(for: handle.pid) {
        case .element(let current): return CFEqual(current, handle.element) ? nil : .focusLeft
        case .none, .cannotComplete, .failed: return .unreadable
        }
    }

    // WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
    private func lookupFocus(for pid: pid_t? = nil) -> AdaptiveFocus {
        guard let focus = system.focus else {
            return system.focusedElement().map { .element($0) } ?? .none
        }
        let result = focus()
        // Never override a reported focus, a confirmed absence, or another
        // AX error. Exposure of a web app's fields still needs system focus.
        guard case .cannotComplete = result, let pid else { return result }
        guard system.frontmostPID() == pid, !secureInputActive(pid),
              let app = system.appFocus?(pid), app.frontmost, app.focused,
              CFEqual(app.window, app.editorWindow),
              system.elementPID(app.element) == pid, system.elementPID(app.window) == pid,
              system.frontmostPID() == pid, !secureInputActive(pid) else { return .failed }
        return .element(app.element)
    }

    // WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
    func read(_ handle: AdaptiveFieldHandle) -> AdaptiveFieldRead {
        if let stop = stop(handle) { return stop }
        // The transfer is bounded before it happens: the field must report
        // its length, and only that range is requested. A field that does
        // not report it, or cannot return a range, is not read at all.
        guard let length = system.characterCount(handle.element),
              length >= 0, length <= AdaptiveFieldLimits.maxFieldLength else { return stop(handle) ?? .unreadable }
        // The length query can block; focus may move meanwhile. Confirm
        // keyboard focus and the gate again right before the transfer.
        if let stop = stop(handle) { return stop }
        if length == 0 { return .text("") }
        guard let text = system.string(handle.element, CFRange(location: 0, length: length)),
              text.utf16.count == length else {
            // Send can clear the editor while the range request is in flight.
            // Only a fresh zero count can supply one of the two blank reads.
            if let stop = stop(handle) { return stop }
            let count = system.characterCount(handle.element)
            if let stop = stop(handle) { return stop }
            return count == 0 ? .text("") : .unreadable
        }
        // Where the caret is tells a new paste from an identical older draft.
        // Only a collapsed selection (a caret, no selected text) inside the
        // text counts.
        let caret = system.selection?(handle.element).flatMap { range -> Int? in
            range.length == 0 && range.location >= 0 && range.location <= (text as NSString).length
                ? range.location : nil
        }
        // A field that lost focus during the transfer is not used.
        if let stop = stop(handle) { return stop }
        return .text(text, caret: caret)
    }

    func countAfterSend(_ handle: AdaptiveFieldHandle, gesture: AdaptiveSendGesture?) -> Int? {
        guard let identity = handle.processIdentity, let captured = handle.capturedFacts else { return nil }
        let pid = handle.pid
        func sameApp() -> Bool {
            system.isRunning(pid) && system.processIdentity(pid) == identity
                && system.frontmostPID() == pid && system.secureInput?() != true
        }
        // Both metadata and count can block. Recheck the process and gate
        // around the count, without ever following focus to a new element.
        func sameEditor() -> Bool {
            guard sameApp(), system.elementPID(handle.element) == pid else { return false }
            let facts = system.facts(handle.element, pid)
            guard facts == captured, AdaptiveFieldGate.allowsRead(facts) else { return false }
            if gesture != .sendButton, system.sendWindow?(handle) != true { return false }
            return sameApp()
        }
        guard sameEditor(), let count = system.characterCount(handle.element),
              (0...AdaptiveFieldLimits.maxFieldLength).contains(count), sameEditor() else { return nil }
        return count
    }

    func watch(_ handle: AdaptiveFieldHandle,
               onChange: @escaping @MainActor (AdaptiveFieldChange) -> Void) -> AdaptiveFieldWatch? {
        system.watch(handle, onChange)
    }

    // WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
    func exposeFields(pid: pid_t) -> AdaptiveAccessibilityLease? {
        guard let approved = exposureTarget(pid) else { return nil }
        for attribute in Self.exposeAttributes {
            // Only an attribute known to be off. One already on (VoiceOver,
            // the user, another tool) stays theirs; one that cannot be read
            // is never changed, so there is no guessed value to restore.
            guard system.appFlag(pid, attribute) == false else { continue }
            // The flag read can block: the approval is taken again from
            // scratch (process, focus, gate, front) and must be the same.
            // That pass blocks too, so the flag must still read off (another
            // client may have turned it on: then it is theirs) and the same
            // focus, process and front app are confirmed once more, last.
            guard let now = exposureTarget(pid), now.same(as: approved),
                  system.appFlag(pid, attribute) == false,
                  stillHolds(approved, pid: pid) else { return nil }
            guard system.setAppFlag(pid, attribute, true) else { continue }
            // Electron accepts the request and turns its tree on a moment
            // later; until then the attribute still reads off.
            let seenOn = system.appFlag(pid, attribute) == true
            let identity = approved.identity
            return AdaptiveAccessibilityLease(pid: pid) { [system] in
                // Undone only for the same process, checked again after the
                // blocking read, and only while the value is still Whytap's:
                // on, or an accepted enable that was never seen applied
                // (writing off cancels it). Off after it was on means someone
                // else turned it off; unreadable means unknown. Both stay.
                guard system.processIdentity(pid) == identity else { return }
                let value = system.appFlag(pid, attribute)
                guard system.processIdentity(pid) == identity else { return }
                guard value == true || (value == false && !seenOn) else { return }
                _ = system.setAppFlag(pid, attribute, false)
            }
        }
        return nil
    }

    /// What the exposure approval rests on: the frontmost process and its
    /// focused element, or a confirmed absence of one (nil).
    private struct ExposureTarget {
        let identity: String
        let focused: AXUIElement?

        func same(as other: ExposureTarget) -> Bool {
            guard identity == other.identity else { return false }
            switch (focused, other.focused) {
            case (nil, nil): return true
            case let (a?, b?): return CFEqual(a, b)
            default: return false
            }
        }
    }

    /// The focus of `pid` for exposure: `.some(element)`, `.some(nil)` for a
    /// confirmed absence (Electron before its tree is on reports none), or
    /// nil when the lookup failed or focus is in another process. A failed
    /// lookup is never taken as "no field".
    private func exposureFocus(_ pid: pid_t) -> AXUIElement?? {
        switch lookupFocus() {
        case .cannotComplete, .failed: return nil
        case .none: return .some(nil)
        case .element(let element): return system.elementPID(element) == pid ? .some(element) : nil
        }
    }

    /// Focus (element or confirmed absence), process, front app and no
    /// secure input, checked in that order: the focus lookup is the last
    /// blocking AX call, and the checks after it cannot block.
    private func stillHolds(_ target: ExposureTarget, pid: pid_t) -> Bool {
        guard let focused = exposureFocus(pid),
              ExposureTarget(identity: target.identity, focused: focused).same(as: target) else { return false }
        return system.processIdentity(pid) == target.identity && system.frontmostPID() == pid
            && !secureInputActive(pid)
    }

    private func secureInputActive(_ pid: pid_t) -> Bool {
        if let secureInput = system.secureInput { return secureInput() }
        return system.facts(AXUIElementCreateApplication(pid), pid).secureEventInput
    }

    /// nil unless every check passes. The metadata query blocks, so focus,
    /// process and the front app are confirmed again after it.
    private func exposureTarget(_ pid: pid_t) -> ExposureTarget? {
        guard system.frontmostPID() == pid, let identity = system.processIdentity(pid),
              let focused = exposureFocus(pid) else { return nil }
        let facts = system.facts(focused ?? AXUIElementCreateApplication(pid), pid)
        // A readable field needs nothing; a field the gate refuses for its
        // app, a password, secure input or an error never gets the app's
        // tree turned on.
        if AdaptiveFieldGate.allowsRead(facts) { return nil }
        guard AdaptiveFieldGate.mayExpose(facts) else { return nil }
        let target = ExposureTarget(identity: identity, focused: focused)
        return stillHolds(target, pid: pid) ? target : nil
    }

    /// The system-wide focused element, only when it belongs to `pid` and
    /// that app is frontmost: the element that has keyboard focus now.
    private func focusedElement(ofFrontmost pid: pid_t) -> AXUIElement? {
        guard system.frontmostPID() == pid, case .element(let element) = lookupFocus(),
              system.elementPID(element) == pid else { return nil }
        return element
    }

    private func allowed(_ element: AXUIElement, pid: pid_t) -> Bool {
        AdaptiveFieldGate.allowsRead(system.facts(element, pid))
    }
}

extension AXAdaptiveFieldAccess.System {
    static var live: Self {
        Self(
            frontmostPID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            focusedElement: {
                if case .element(let element) = liveFocus() { return element }
                return nil
            },
            elementPID: { element in
                var owner: pid_t = 0
                return AXUIElementGetPid(element, &owner) == .success ? owner : nil
            },
            isRunning: { NSRunningApplication(processIdentifier: $0)?.isTerminated == false },
            facts: { element, pid in
                let role = metadata(element, kAXRoleAttribute as CFString)
                let subrole = metadata(element, kAXSubroleAttribute as CFString)
                return AdaptiveFieldFacts(
                    bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                    isOwnProcess: pid == ProcessInfo.processInfo.processIdentifier,
                    role: role.value,
                    subrole: subrole.value,
                    secureEventInput: IsSecureEventInputEnabled(),
                    accessibilityError: role.failed || subrole.failed
                )
            },
            characterCount: { element in
                var count: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &count) == .success
                else { return nil }
                return count as? Int
            },
            string: { element, range in
                var range = range
                guard let rangeValue = AXValueCreate(.cfRange, &range) else { return nil }
                var value: CFTypeRef?
                guard AXUIElementCopyParameterizedAttributeValue(
                    element, kAXStringForRangeParameterizedAttribute as CFString, rangeValue, &value
                ) == .success else { return nil }
                return value as? String
            },
            selection: { element in
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
                      let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
                var range = CFRange()
                guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
                return range
            },
            appFlag: { pid, attribute in
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(appElement(pid), attribute as CFString, &value) == .success
                else { return nil }
                return (value as? NSNumber)?.boolValue
            },
            setAppFlag: { pid, attribute, flag in
                AXUIElementSetAttributeValue(appElement(pid), attribute as CFString,
                                             (flag ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef) == .success
            },
            processIdentity: { pid in
                guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }
                return "\(app.bundleIdentifier ?? "-")@\(app.launchDate?.timeIntervalSince1970 ?? 0)"
            },
            watch: { handle, onChange in AXAdaptiveFieldWatch(handle: handle, onChange: onChange) },
            focus: liveFocus,
            secureInput: { IsSecureEventInputEnabled() },
            appFocus: liveAppFocus,
            sendWindow: liveSendWindow
        )
    }

    private static func liveFocus() -> AdaptiveFocus {
        let systemWide = AXUIElementCreateSystemWide()
        // A busy app must not stall the main thread for AX's default 6 s.
        AXUIElementSetMessagingTimeout(systemWide, AXAdaptiveFieldAccess.messagingTimeout)
        var ref: CFTypeRef?
        switch AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &ref) {
        case .success:
            guard let raw = ref, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return .failed }
            let element = raw as! AXUIElement
            AXUIElementSetMessagingTimeout(element, AXAdaptiveFieldAccess.messagingTimeout)
            return .element(element)
        case .noValue: return .none
        case .cannotComplete: return .cannotComplete
        default: return .failed
        }
    }

    /// Two bounded metadata calls. No value, range or selection is requested.
    private static func liveAppFocus(_ pid: pid_t) -> AdaptiveAppFocus? {
        func attributes(_ node: AXUIElement, _ names: [String]) -> [AnyObject]? {
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(node, names as CFArray, .stopOnError, &raw) == .success,
                  let values = raw as? [AnyObject], values.count == names.count else { return nil }
            return values
        }
        guard let app = attributes(appElement(pid), [kAXFrontmostAttribute, kAXFocusedUIElementAttribute,
                                                      kAXFocusedWindowAttribute]),
              (app[0] as? Bool) == true, CFGetTypeID(app[1]) == AXUIElementGetTypeID(),
              CFGetTypeID(app[2]) == AXUIElementGetTypeID() else { return nil }
        let element = app[1] as! AXUIElement
        AXUIElementSetMessagingTimeout(element, AXAdaptiveFieldAccess.messagingTimeout)
        guard let editor = attributes(element, [kAXFocusedAttribute, kAXWindowAttribute]),
              let focused = editor[0] as? Bool, CFGetTypeID(editor[1]) == AXUIElementGetTypeID() else { return nil }
        return AdaptiveAppFocus(element: element, window: app[2] as! AXUIElement,
                                editorWindow: editor[1] as! AXUIElement, frontmost: true, focused: focused)
    }

    /// Do not attribute a Return from a different editor or window to this
    /// one. Only role and window metadata are needed, never the new value.
    private static func liveSendWindow(_ handle: AdaptiveFieldHandle) -> Bool {
        func element(_ node: AXUIElement, _ name: String) -> AXUIElement? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            let result = value as! AXUIElement
            AXUIElementSetMessagingTimeout(result, AXAdaptiveFieldAccess.messagingTimeout)
            return result
        }
        let app = appElement(handle.pid)
        guard let window = element(handle.element, kAXWindowAttribute),
              let front = element(app, kAXFocusedWindowAttribute), CFEqual(window, front),
              let focus = element(app, kAXFocusedUIElementAttribute) else { return false }
        if CFEqual(focus, handle.element) { return true }
        var pid: pid_t = 0
        guard AXUIElementGetPid(focus, &pid) == .success, pid == handle.pid else { return false }
        if CFEqual(focus, front) { return true }
        guard let owner = element(focus, kAXWindowAttribute), CFEqual(owner, front),
              let role = metadata(focus, kAXRoleAttribute as CFString).value,
              !role.isEmpty, role != kAXUnknownRole else { return false }
        return !AdaptiveFieldGate.textRoles.contains(role)
    }

    private static func appElement(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXAdaptiveFieldAccess.messagingTimeout)
        return app
    }

    /// A string attribute; an attribute the element does not have is nil,
    /// any other AX failure (IPC, timeout) is an error and fails the gate.
    private static func metadata(_ element: AXUIElement, _ name: CFString) -> (value: String?, failed: Bool) {
        var ref: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name, &ref) {
        case .success: return (ref as? String, false)
        case .noValue, .attributeUnsupported: return (nil, false)
        default: return (nil, true)
        }
    }
}

/// AX notifications for one field: its value changed, it was removed, or the
/// app's focused element changed. Runs on the main run loop; no text travels
/// with a notification.
@MainActor
final class AXAdaptiveFieldWatch: AdaptiveFieldWatch {
    private final class Sink {
        let onChange: @MainActor (AdaptiveFieldChange) -> Void
        init(_ onChange: @escaping @MainActor (AdaptiveFieldChange) -> Void) { self.onChange = onChange }
    }

    private var observer: AXObserver?
    private let sink: Sink
    private let field: AXUIElement
    private let app: AXUIElement

    init?(handle: AdaptiveFieldHandle, onChange: @escaping @MainActor (AdaptiveFieldChange) -> Void) {
        sink = Sink(onChange)
        field = handle.element
        app = AXUIElementCreateApplication(handle.pid)
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let sink = Unmanaged<Sink>.fromOpaque(refcon).takeUnretainedValue()
            let change: AdaptiveFieldChange
            switch notification as String {
            case kAXValueChangedNotification: change = .value
            case kAXUIElementDestroyedNotification: change = .removed
            default: change = .focusLeft
            }
            MainActor.assumeIsolated { sink.onChange(change) }
        }
        guard AXObserverCreate(handle.pid, callback, &created) == .success, let created else { return nil }
        let refcon = Unmanaged.passUnretained(sink).toOpaque()
        let added = [
            AXObserverAddNotification(created, field, kAXValueChangedNotification as CFString, refcon),
            AXObserverAddNotification(created, field, kAXUIElementDestroyedNotification as CFString, refcon),
            AXObserverAddNotification(created, app, kAXFocusedUIElementChangedNotification as CFString, refcon),
        ]
        // Without value notifications the observation only polls.
        guard added[0] == .success else {
            Self.remove(created, field: field, app: app)
            return nil
        }
        observer = created
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
    }

    func cancel() {
        guard let observer else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        Self.remove(observer, field: field, app: app)
        self.observer = nil
    }

    private static func remove(_ observer: AXObserver, field: AXUIElement, app: AXUIElement) {
        AXObserverRemoveNotification(observer, field, kAXValueChangedNotification as CFString)
        AXObserverRemoveNotification(observer, field, kAXUIElementDestroyedNotification as CFString)
        AXObserverRemoveNotification(observer, app, kAXFocusedUIElementChangedNotification as CFString)
    }
}
