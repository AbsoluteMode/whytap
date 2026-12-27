import AppKit
import Carbon
import SwiftUI

extension View {
    /// Opt in one ordinary text control, never a container of unrelated fields.
    /// SwiftUI dispatches this to the focused control before AppKit inserts the key.
    func switchLayoutOnTyping() -> some View {
        onKeyPress(phases: [.down, .repeat]) { _ in
            guard let active = SwitchLocalEditor.active, let event = active.currentEvent() else { return .ignored }
            return active.handle(event) ? .handled : .ignored
        }
    }
}

/// Switch in our own editors. A session tap cannot tell which of a window's
/// fields owns the keyboard. Leave it out of local typing altogether, and
/// commit one synchronous native edit in the field that received the key.
// WHY: .project-docs/decisions/2026-11-29-layout-switch.md
@MainActor
final class SwitchLocalEditor {
    /// Installed only for the lifetime of a successfully started tap.
    static weak var active: SwitchLocalEditor?

    private let tap: SwitchKeyTapping
    private let keyWindow: @MainActor () -> NSWindow?
    fileprivate let currentEvent: @MainActor () -> NSEvent?
    private let secureInput: () -> Bool
    private let blocked: () -> Bool
    private let layout: () -> Int?
    private let select: (Int) -> Void
    private let applied: (SwitchKeyOutcome) -> Void

    private weak var editor: NSTextView?
    /// A window may share one field editor between several text fields.
    private weak var owner: NSView?
    private var nextCaret: Int?
    private var endEditing: NSObjectProtocol?

    init(tap: SwitchKeyTapping,
         keyWindow: @escaping @MainActor () -> NSWindow? = {
             guard let window = DropLocalEditor.keyWindow, window.isVisible else { return nil }
             return window
         },
         currentEvent: @escaping @MainActor () -> NSEvent? = { NSApp.currentEvent },
         secureInput: @escaping () -> Bool = { IsSecureEventInputEnabled() },
         blocked: @escaping () -> Bool, layout: @escaping () -> Int?,
         select: @escaping (Int) -> Void, applied: @escaping (SwitchKeyOutcome) -> Void) {
        self.tap = tap
        self.keyWindow = keyWindow
        self.currentEvent = currentEvent
        self.secureInput = secureInput
        self.blocked = blocked
        self.layout = layout
        self.select = select
        self.applied = applied
        endEditing = NotificationCenter.default.addObserver(
            forName: NSText.didEndEditingNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                if let self, let editor = self.editor, note.object as? NSTextView === editor { self.forget() }
            }
        }
    }

    deinit {
        if let endEditing { NotificationCenter.default.removeObserver(endEditing) }
    }

    func forget() {
        editor = nil
        owner = nil
        nextCaret = nil
        var ended = false
        tap.withSession { session in
            guard session.destination == .local else { return }
            ended = session.canTakeBack
            session.forget()
        }
        if ended { applied(SwitchKeyOutcome(undoEnded: true)) }
    }

    private func control(for view: NSTextView) -> NSView? {
        guard view.isEditable, !view.isHiddenOrHasHiddenAncestor else { return nil }
        guard view.isFieldEditor else { return view }
        guard let field = view.delegate as? NSTextField, !(field is NSSecureTextField),
              !(field.cell is NSSecureTextFieldCell), field.isEnabled, field.isEditable,
              field.currentEditor() === view else { return nil }
        return field
    }

    /// True consumes this event. A rejected correction leaves the original
    /// keystroke alone. Never forward a key after focus moved during insertion.
    func handle(_ event: NSEvent, in recipient: NSTextView? = nil) -> Bool {
        guard !blocked(), !AppState.shared.hotkeyRecordingActive, !AppState.shared.caseApprovalActive,
              !secureInput(), event.type == .keyDown,
              let window = keyWindow(), event.window === window,
              let view = window.firstResponder as? NSTextView, view.window === window,
              recipient == nil || recipient === view, let field = control(for: view),
              !view.hasMarkedText(), view.selectedRanges.count == 1,
              view.selectedRange().length == 0,
              event.cgEvent?.getIntegerValueField(.eventSourceUserData) != SpaceHoldMonitor.syntheticEventTag,
              let index = layout() else {
            forget()
            return false
        }

        let caret = view.selectedRange().location
        if editor !== view || owner !== field || nextCaret != caret {
            forget()
            editor = view
            owner = field
        }
        let flags = event.modifierFlags
        let modifiers = SwitchSession.Modifiers(
            shift: flags.contains(.shift), capsLock: flags.contains(.capsLock),
            command: flags.contains(.command), control: flags.contains(.control), option: flags.contains(.option),
            function: flags.contains(.function), repeated: event.isARepeat)
        var outcome = SwitchKeyOutcome.pass
        tap.withSession { session in
            guard session.destination == .local else { return }
            session.syncSystemLayout(index)
            outcome = session.keyDown(keyCode: event.keyCode, modifiers: modifiers,
                                      now: ProcessInfo.processInfo.systemUptime, local: true)
            // The input source was checked for this very key.
            session.preserveTypedPrefixOnLayoutChange()
        }

        guard let edit = outcome.edit else {
            if outcome.answer != nil || outcome.undoEnded { applied(outcome) }
            nextCaret = outcome.swallow ? caret : caret + (event.keyCode == SwitchSession.backspaceKey
                ? -1 : event.characters?.utf16.count ?? 0)
            return outcome.swallow
        }

        let length = edit.original.utf16.count
        guard caret >= length else { forget(); return false }
        let range = NSRange(location: caret - length, length: length)
        guard matches(edit.original, in: view, at: range) else {
            forget()
            return false
        }
        // Never hold the tap lock while calling AppKit. Bindings, delegates
        // and focus changes can run synchronously inside insertText.
        view.insertText(edit.text, replacementRange: range)
        guard keyWindow() === window, window.firstResponder === view, control(for: view) === field else {
            forget()
            return true
        }
        let inserted = NSRange(location: range.location, length: edit.text.utf16.count)
        guard matches(edit.text, in: view, at: inserted) else {
            let untouched = matches(edit.original, in: view, at: range)
            forget()
            return !untouched
        }
        nextCaret = outcome.swallow ? NSMaxRange(inserted) : nil
        if !outcome.keepsLayout { select(edit.layout) }
        applied(outcome)
        return outcome.swallow
    }

    private func matches(_ text: String, in view: NSTextView, at range: NSRange) -> Bool {
        var actual = NSRange()
        let found = view.attributedSubstring(forProposedRange: range, actualRange: &actual)
        return actual == range && found?.string.utf16.elementsEqual(text.utf16) == true
    }
}
