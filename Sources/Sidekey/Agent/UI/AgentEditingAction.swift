import AppKit
import Carbon.HIToolbox

/// Pure-logic classifier for the agent answer surface's editing key
/// equivalents. Maps a key-equivalent `NSEvent` to the responder-chain
/// selector that should handle it, or `nil` if the event is not one of
/// the editing shortcuts we forward.
///
/// Sidekey runs at `.accessory` activation policy (LSUIElement) so it has
/// no main menu. The Edit menu's Copy item normally owns Cmd+C and routes
/// it via `NSApplication.sendAction(_:to:from:)` to whichever responder
/// implements `copy(_:)`. Without that menu the same Cmd+C keystroke is
/// rejected unless a host replays the dispatch manually — which is what the
/// Dynamic Island answer panel's local key monitor does using this
/// classifier. Split out so the host stays a one-liner and the rule is
/// unit-testable without spinning up an `NSPanel`.
///
/// Recognised events:
/// - Cmd+C → `NSText.copy(_:)`
/// - Cmd+A → `NSResponder.selectAll(_:)`
///
/// Cmd+X / Cmd+V are intentionally absent — the answer surface is
/// read-only. Any modifier combo other than plain Cmd is rejected
/// so Cmd+Shift+C and friends stay available for other features.
///
/// Matching is done on the physical `event.keyCode` (Carbon
/// `kVK_ANSI_C` / `kVK_ANSI_A`) rather than on
/// `charactersIgnoringModifiers`, so the shortcut is
/// **layout-independent**: on a Cyrillic ЙЦУКЕН layout the same
/// physical "C" key emits "с" (U+0441 Cyrillic Es) and "A" emits
/// "ф" (U+0444 Cyrillic Ef). A string-compare on those characters
/// silently broke Cmd+C/Cmd+A for Russian-speaking users — keyCode
/// is the source-of-truth for "which physical key was pressed".
enum AgentEditingAction {
    static func action(for event: NSEvent) -> Selector? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags == .command else { return nil }
        switch Int(event.keyCode) {
        case kVK_ANSI_C:
            return #selector(NSText.copy(_:))
        case kVK_ANSI_A:
            return #selector(NSResponder.selectAll(_:))
        default:
            return nil
        }
    }
}

/// A selectable SwiftUI Text uses a shared AppKit field editor. Follow the
/// clicked field, never the newest answer or another window's responder.
@MainActor
final class AgentAnswerSelection {
    private weak var field: NSTextField?

    init?(at point: NSPoint, in window: NSWindow, region: CGRect?) {
        guard region?.contains(point) == true, let host = window.contentView,
              let hit = host.hitTest(host.superview?.convert(point, from: nil) ?? point) else { return nil }
        let field = (hit as? NSTextField) ?? ((hit as? NSTextView)?.delegate as? NSTextField)
        guard let field, field.window === window, field.isEnabled,
              field.isSelectable, !field.isEditable else { return nil }
        self.field = field
    }

    func editor(in window: NSWindow) -> NSTextView? {
        guard let field, field.window === window, !field.isHiddenOrHasHiddenAncestor,
              let editor = field.currentEditor() as? NSTextView,
              window.firstResponder === editor, editor.isSelectable, !editor.isEditable else { return nil }
        return editor
    }

    /// A double-click on an inline code value should select the address,
    /// including its dots or colons. Keep normal word and drag selection.
    func selectInlineValue(in window: NSWindow) {
        guard let editor = editor(in: window), let text = editor.textStorage else { return }
        let word = editor.selectedRange()
        guard word.length > 0, word.location < text.length else { return }
        var range = NSRange()
        guard let font = text.attribute(.font, at: word.location, effectiveRange: &range) as? NSFont,
              font.isFixedPitch || font.fontDescriptor.symbolicTraits.contains(.monoSpace),
              NSMaxRange(word) <= NSMaxRange(range), range.length > word.length,
              (text.string as NSString).rangeOfCharacter(from: .whitespacesAndNewlines, options: [], range: range).location == NSNotFound
        else { return }
        editor.setSelectedRange(range)
    }

    func handle(_ event: NSEvent, in window: NSWindow, pasteboard: NSPasteboard = .general) -> Bool {
        guard event.window === window, let action = AgentEditingAction.action(for: event),
              let editor = editor(in: window) else { return false }
        if action == #selector(NSResponder.selectAll(_:)) {
            editor.selectAll(nil)
        } else {
            let range = editor.selectedRange()
            let text = editor.string as NSString
            guard range.length > 0, NSMaxRange(range) <= text.length else { return false }
            CodeBlockCopyAction.copy(text.substring(with: range), into: pasteboard)
        }
        return true
    }
}
