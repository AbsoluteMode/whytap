import AppKit
import Combine
import Carbon.HIToolbox
import CoreGraphics
import os

/// Logical answers. Only app connections use the unmodified Y/N keys.
enum CaseApprovalKey: Equatable {
    case yes, no, timed, escape

    var keycap: String {
        switch self {
        case .no: "N"
        case .yes: "Y"
        case .timed: "A"
        case .escape: "Esc"
        }
    }
}

enum CaseApprovalKeyMode: Equatable {
    case connection
    case keys(timed: Bool)
    case confirmation   // Permanent allowlist and project deletion.

    var permitsEscape: Bool { self == .connection || self == .confirmation }

    func answer(keyCode: Int64, flags: CGEventFlags, shortcuts: ConfirmationShortcuts) -> CaseApprovalKey? {
        if self == .connection {
            guard flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty,
                  let key = CaseApprovalKeyFilter.key(forKeyCode: keyCode), key != .timed else { return nil }
            return key
        }
        if keyCode == Int64(kVK_Escape) {
            return permitsEscape && flags.intersection(.confirmationModifiers).isEmpty ? .escape : nil
        }
        guard let code = UInt32(exactly: keyCode) else { return nil }
        switch shortcuts.action(keyCode: code, flags: flags) {
        case .accept: return .yes
        case .decline: return .no
        case .timed: return self == .keys(timed: true) ? .timed : nil
        case nil: return nil
        }
    }
}

enum CaseApprovalKeyTapError: Error {
    /// No event tap (usually Accessibility is not granted). The prompt still works by click.
    case unavailable
}

/// Intercepts the answer keys while an Approve prompt is on screen.
@MainActor
protocol CaseApprovalKeyIntercepting: AnyObject {
    /// `onUnarmedKeyDown` reports that some key went down while unarmed (which key
    /// is never passed on), so the controller can restart its quiet period.
    func start(onKey: @escaping @MainActor (CaseApprovalKey) -> Void,
               onUnarmedKeyDown: @escaping @MainActor () -> Void) throws
    func stop()
    /// Unarmed, every key goes through untouched (until the keyboard is quiet for 300 ms).
    func setArmed(_ armed: Bool, mode: CaseApprovalKeyMode)
    var optionHeld: Bool { get }
}

/// Pure per-event decision of the approval tap: which events are swallowed and
/// which press answers the prompt. Only the current prompt’s enabled answers are swallowed.
struct CaseApprovalKeyFilter {
    struct Decision: Equatable {
        var swallow: Bool
        var key: CaseApprovalKey?
    }

    private static let pass = Decision(swallow: false, key: nil)

    /// Keys whose press we swallowed; their repeats and key-up go with them, so the
    /// app underneath never sees half a keystroke.
    private var held: Set<Int64> = []
    var shortcuts = ConfirmationShortcuts.defaults

    static func key(forKeyCode keyCode: Int64) -> CaseApprovalKey? {
        // WHY: docs/decisions/2026-10-21-case-approval-minutes-input.md
        switch keyCode {
        case Int64(kVK_ANSI_N): .no
        case Int64(kVK_ANSI_Y): .yes
        case Int64(kVK_ANSI_A): .timed
        case Int64(kVK_Escape): .escape
        default: nil
        }
    }

    mutating func decide(type: CGEventType, keyCode: Int64, flags: CGEventFlags, isRepeat: Bool,
                         armed: Bool, mode: CaseApprovalKeyMode, sourceTag: Int64 = 0) -> Decision {
        guard sourceTag != SpaceHoldMonitor.syntheticEventTag else { return Self.pass }
        switch type {
        case .keyUp:
            return held.remove(keyCode) != nil ? Decision(swallow: true, key: nil) : Self.pass
        case .keyDown:
            if held.contains(keyCode) { return Decision(swallow: true, key: nil) }
            // A repeat of a key held down before the prompt (or before arming) stays with the app.
            guard !isRepeat, armed else { return Self.pass }
            guard let key = mode.answer(keyCode: keyCode, flags: flags, shortcuts: shortcuts) else { return Self.pass }
            held.insert(keyCode)
            return Decision(swallow: true, key: key)
        default:
            return Self.pass
        }
    }
}

/// Active session event tap for the approval keys, on its own thread, installed
/// only while the approval queue is non-empty. Follows `SpaceHoldMonitor`: keycode
/// match, swallow by returning nil. Nothing about any key is logged or stored.
@MainActor
final class CaseApprovalKeyTap: CaseApprovalKeyIntercepting {
    /// A tap macOS keeps disabling with no event in between is given up, as in SpaceHoldMonitor.
    static let maxConsecutiveReenables = 3

    private var session: CaseApprovalKeyTapSession?
    private var observation: AnyCancellable?

    func start(onKey: @escaping @MainActor (CaseApprovalKey) -> Void,
               onUnarmedKeyDown: @escaping @MainActor () -> Void) throws {
        stop()
        let session = CaseApprovalKeyTapSession(onKey: onKey, onUnarmedKeyDown: onUnarmedKeyDown)
        session.owner = self
        observation = HotkeyPreferences.shared.$confirmations.removeDuplicates().sink { [weak session] shortcuts in
            session?.input.withLock {
                $0.filter.shortcuts = shortcuts
                $0.revision &+= 1
            }
        }
        activeCaseApprovalKeyTapSession.withLock { $0 = session }
        guard session.thread.installTap(callback: caseApprovalKeyTapCallback) != nil else {
            activeCaseApprovalKeyTapSession.withLock { if $0 === session { $0 = nil } }
            observation = nil
            throw CaseApprovalKeyTapError.unavailable
        }
        self.session = session
    }

    func stop() {
        guard let session else { return }
        observation = nil
        self.session = nil
        activeCaseApprovalKeyTapSession.withLock { if $0 === session { $0 = nil } }
        session.thread.enableTap(false)
    }

    var optionHeld: Bool { session != nil && NSEvent.modifierFlags.contains(.option) }

    func setArmed(_ armed: Bool, mode: CaseApprovalKeyMode) {
        session?.input.withLock {
            $0.armed = armed
            $0.mode = mode
            $0.revision &+= 1
        }
    }

    fileprivate func tapWasDisabled(_ disabled: CaseApprovalKeyTapSession, attempt: Int) {
        guard session === disabled else { return }
        // Re-enabling a tap without Accessibility lags all input, so it is given up;
        // the prompt stays answerable by click.
        if attempt <= Self.maxConsecutiveReenables, AXIsProcessTrusted() {
            disabled.thread.enableTap(true)
        } else {
            stop()
        }
    }
}

/// The installed tap, for the C callback, which cannot capture it.
private let activeCaseApprovalKeyTapSession = OSAllocatedUnfairLock<CaseApprovalKeyTapSession?>(initialState: nil)

/// One installed tap. State is locked because the callback runs on the tap thread.
private final class CaseApprovalKeyTapSession: @unchecked Sendable {
    let thread = SpaceHoldMonitor.TapThread(queueLabel: "com.rootwise.sidekey.case-approval-tap")
    let onKey: @MainActor (CaseApprovalKey) -> Void
    let onUnarmedKeyDown: @MainActor () -> Void
    struct Input {
        var armed = false
        var mode = CaseApprovalKeyMode.connection
        var revision = 0
        var filter = CaseApprovalKeyFilter()
    }
    let input = OSAllocatedUnfairLock(initialState: Input())
    let reenables = OSAllocatedUnfairLock(initialState: 0)
    /// Main thread only.
    weak var owner: CaseApprovalKeyTap?

    init(onKey: @escaping @MainActor (CaseApprovalKey) -> Void,
         onUnarmedKeyDown: @escaping @MainActor () -> Void) {
        self.onKey = onKey
        self.onUnarmedKeyDown = onUnarmedKeyDown
    }
}

private func caseApprovalKeyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                        userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let unchanged = Unmanaged.passUnretained(event)
    guard let session = activeCaseApprovalKeyTapSession.withLock({ $0 }) else { return unchanged }
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        let attempt = session.reenables.withLock { count in
            count += 1
            return count
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { session.owner?.tapWasDisabled(session, attempt: attempt) }
        }
        return unchanged
    }
    guard type == .keyDown || type == .keyUp else { return unchanged }
    // A key Whytap typed itself (Switch retyping a word, Drop's Backspaces) is
    // not the person's answer: Switch types letters with the key code of "A".
    // WHY: .project-docs/decisions/2026-11-29-layout-switch.md
    let tag = event.getIntegerValueField(.eventSourceUserData)
    guard tag != SpaceHoldMonitor.syntheticEventTag else { return unchanged }
    if type == .keyDown && HotkeyRecordingCapture.isActive { return unchanged }
    if pinnedCaseConsumesEscape(type, event) { return nil }
    session.reenables.withLock { $0 = 0 }
    let (decision, armed, revision) = session.input.withLock { state in
        let decision = state.filter.decide(
            type: type, keyCode: event.getIntegerValueField(.keyboardEventKeycode),
            flags: event.flags, isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            armed: state.armed, mode: state.mode, sourceTag: tag)
        return (decision, state.armed, state.revision)
    }
    if decision.key != nil { HotkeyFlags.noteConsumedChord() }
    if decision.key != nil || (type == .keyDown && !armed) {
        DispatchQueue.main.async {
            // A click, editor transition or queue advance may have won the race.
            guard activeCaseApprovalKeyTapSession.withLock({ $0 === session }),
                  session.input.withLock({ $0.revision == revision }) else { return }
            if let key = decision.key { session.onKey(key) }
            else { session.onUnarmedKeyDown() }
        }
    }
    return decision.swallow ? nil : unchanged
}
