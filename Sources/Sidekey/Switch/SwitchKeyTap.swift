import AppKit
import ApplicationServices
import Carbon.HIToolbox
import os

/// The key tap behind Switch, as the controller sees it.
@MainActor
protocol SwitchKeyTapping: AnyObject {
    /// Installs the tap. `select` makes a layout of the pair active before a
    /// replacement is typed; `applied` reports a typed replacement.
    func start(session: SwitchSession,
               select: @escaping @MainActor (Int) -> Void,
               applied: @escaping @MainActor (SwitchKeyOutcome) -> Void,
               onFailure: @escaping @MainActor () -> Void) -> Bool
    func stop()
    /// Runs `body` on the session under the tap's lock.
    func withSession(_ body: (SwitchSession) -> Void)
    /// Events the tap has received; -1 with no tap.
    var eventCount: Int { get }
}

/// Active session event tap for Switch, on its own thread, installed only
/// while the feature is on. It sits at the tail of the session taps, so it
/// sees a key only after Drop's hold-Space tap and the Case prompt had their
/// say and never counts a key they kept. It reads which key was pressed to
/// follow the word being typed; nothing about any key is logged or stored,
/// and the words it holds live in memory only until the next click, shortcut
/// or app change.
// WHY: .project-docs/decisions/2026-11-29-layout-switch.md
@MainActor
final class SwitchKeyTap: SwitchKeyTapping {
    static let maxConsecutiveReenables = 3
    /// Pause after each synthetic key event: apps drop or reorder a burst.
    nonisolated static let eventGapMicroseconds: UInt32 = 1_500

    private var session: SwitchKeyTapSession?

    func start(session core: SwitchSession,
               select: @escaping @MainActor (Int) -> Void,
               applied: @escaping @MainActor (SwitchKeyOutcome) -> Void,
               onFailure: @escaping @MainActor () -> Void) -> Bool {
        stop()
        // A test host is not an app: it must never install a global key filter.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
        let session = SwitchKeyTapSession(core: core, select: select, applied: applied, onFailure: onFailure)
        session.owner = self
        activeSwitchKeyTapSession.withLock { $0 = session }
        let mask = CGEventMask((1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue))
        guard session.thread.installTap(mask: mask, placement: .tailAppendEventTap,
                                        callback: switchKeyTapCallback) != nil else {
            activeSwitchKeyTapSession.withLock { if $0 === session { $0 = nil } }
            return false
        }
        self.session = session
        return true
    }

    func stop() {
        guard let session else { return }
        self.session = nil
        activeSwitchKeyTapSession.withLock { if $0 === session { $0 = nil } }
        session.thread.enableTap(false)
    }

    var eventCount: Int { session?.events.withLock { $0 } ?? -1 }

    /// Globe and Caps Lock can switch the input source without a keyDown.
    /// A modifier alone never changes the tracked layout or ends undo.
    nonisolated static func canSwitchLayout(_ event: CGEvent) -> Bool {
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        return (key == kVK_Function || key == kVK_CapsLock)
            && event.getIntegerValueField(.eventSourceUserData) != SpaceHoldMonitor.syntheticEventTag
    }

    func withSession(_ body: (SwitchSession) -> Void) {
        guard let session else { return }
        session.lock.lock()
        defer { session.lock.unlock() }
        body(session.core)
    }

    fileprivate func tapWasDisabled(_ disabled: SwitchKeyTapSession, attempt: Int) {
        guard session === disabled else { return }
        if attempt <= Self.maxConsecutiveReenables, AXIsProcessTrusted() {
            disabled.thread.enableTap(true)
        } else {
            stop()
            disabled.onFailure()
        }
    }

    /// Types an edit into the app in front: Backspaces, then the text as
    /// Unicode key events, so neither the clipboard nor the active layout is
    /// involved. Every event carries Whytap's marker, which this tap and
    /// Drop's skip.
    nonisolated static func type(_ edit: SwitchEdit, stillFocused: () -> Bool) {
        let source = CGEventSource(stateID: .hidSystemState)
        func post(_ keyCode: CGKeyCode, characters: String?) {
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { continue }
                // The person may still hold Shift or Option from their own key.
                event.flags = []
                if let characters {
                    let units = Array(characters.utf16)
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                }
                event.setIntegerValueField(.eventSourceUserData, value: SpaceHoldMonitor.syntheticEventTag)
                event.post(tap: .cghidEventTap)
                usleep(eventGapMicroseconds)
            }
        }
        for _ in 0..<edit.deleteCount {
            guard stillFocused() else { return }
            post(CGKeyCode(kVK_Delete), characters: nil)
        }
        for character in edit.text {
            guard stillFocused() else { return }
            post(character == " " ? CGKeyCode(kVK_Space) : 0, characters: String(character))
        }
    }
}

private let activeSwitchKeyTapSession = OSAllocatedUnfairLock<SwitchKeyTapSession?>(initialState: nil)

/// One installed tap. The core is locked because the callback runs on the tap thread.
private final class SwitchKeyTapSession: @unchecked Sendable {
    let thread = SpaceHoldMonitor.TapThread(queueLabel: "com.rootwise.sidekey.switch-tap")
    let core: SwitchSession
    let lock = NSLock()
    let select: @MainActor (Int) -> Void
    let applied: @MainActor (SwitchKeyOutcome) -> Void
    let onFailure: @MainActor () -> Void
    let reenables = OSAllocatedUnfairLock(initialState: 0)
    /// Events the tap callback received, of any kind.
    let events = OSAllocatedUnfairLock(initialState: 0)
    /// Main thread only.
    weak var owner: SwitchKeyTap?

    init(core: SwitchSession,
         select: @escaping @MainActor (Int) -> Void,
         applied: @escaping @MainActor (SwitchKeyOutcome) -> Void,
         onFailure: @escaping @MainActor () -> Void) {
        self.core = core
        self.select = select
        self.applied = applied
        self.onFailure = onFailure
    }
}

private func switchKeyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                  userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let unchanged = Unmanaged.passUnretained(event)
    guard let session = activeSwitchKeyTapSession.withLock({ $0 }) else { return unchanged }
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        let attempt = session.reenables.withLock { count in
            count += 1
            return count
        }
        // Keys went by unseen: what the core remembers is not what is before
        // the cursor any more, and nothing may be retyped from it.
        session.lock.lock()
        session.core.forget()
        session.lock.unlock()
        DispatchQueue.main.async {
            MainActor.assumeIsolated { session.owner?.tapWasDisabled(session, attempt: attempt) }
        }
        return unchanged
    }
    // Modifier changes pass through untouched. In particular, Shift must
    // never enter the mouse/focus reset path below.
    if type == .flagsChanged {
        if SwitchKeyTap.canSwitchLayout(event) {
            session.lock.lock()
            if session.core.destination == .external { session.core.preserveTypedPrefixOnLayoutChange() }
            session.lock.unlock()
        }
        return unchanged
    }
    session.reenables.withLock { $0 = 0 }
    session.events.withLock { $0 += 1 }
    guard type == .keyDown else {
        // A click moves the cursor: what was typed is no longer before it.
        session.lock.lock()
        let couldTakeBack = session.core.canTakeBack
        session.core.forget()
        session.lock.unlock()
        if couldTakeBack {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { session.applied(SwitchKeyOutcome(undoEnded: true)) }
            }
        }
        return unchanged
    }
    // Whytap's own typing (this tap's replacements, Drop's Backspaces).
    guard !HotkeyRecordingCapture.isActive else { return unchanged }
    guard event.getIntegerValueField(.eventSourceUserData) != SpaceHoldMonitor.syntheticEventTag else {
        return unchanged
    }
    // When macOS already identifies our process, stay out even if a key
    // window notification has not run yet.
    guard event.getIntegerValueField(.eventTargetUnixProcessID) != Int64(getpid()) else { return unchanged }
    session.lock.lock()
    guard session.core.destination == .external else {
        session.lock.unlock()
        return unchanged
    }
    let flags = event.flags
    let modifiers = SwitchSession.Modifiers(
        shift: flags.contains(.maskShift), capsLock: flags.contains(.maskAlphaShift),
        command: flags.contains(.maskCommand), control: flags.contains(.maskControl),
        option: flags.contains(.maskAlternate))
    // What this press types in the layout macOS is really using.
    var length = 0
    var units = [UniChar](repeating: 0, count: 4)
    event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &units)
    let printed = String(utf16CodeUnits: units, count: min(length, 4))
    let outcome = session.core.keyDown(keyCode: UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
                                       modifiers: modifiers, printed: printed, now: ProcessInfo.processInfo.systemUptime)
    if outcome.swallow && (modifiers.option || modifiers.command) { HotkeyFlags.noteConsumedChord() }
    let revision = session.core.focusRevision
    session.lock.unlock()
    if let edit = outcome.edit {
        @Sendable func stillFocused() -> Bool {
            guard activeSwitchKeyTapSession.withLock({ $0 === session }) else { return false }
            session.lock.lock()
            defer { session.lock.unlock() }
            return session.core.focusRevision == revision
        }
        // The layout first, so the person's next keys already print in it;
        // the replacement itself is typed as characters and does not depend on it.
        // Waited for only briefly: this callback holds every key of the
        // system, and a busy main thread must not hold them with it. The
        // replacement is typed as characters either way; the layout follows.
        if !outcome.keepsLayout {
            let selected = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                if stillFocused() { MainActor.assumeIsolated { session.select(edit.layout) } }
                selected.signal()
            }
            _ = selected.wait(timeout: .now() + .milliseconds(150))
        }
        SwitchKeyTap.type(outcome.keepsLayout ? edit.changedSuffix : edit, stillFocused: stillFocused)
        DispatchQueue.main.async {
            if stillFocused() { MainActor.assumeIsolated { session.applied(outcome) } }
        }
    } else if outcome.answer != nil || outcome.undoEnded {
        DispatchQueue.main.async { MainActor.assumeIsolated { session.applied(outcome) } }
    }
    return outcome.swallow ? nil : unchanged
}
