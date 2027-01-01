import AppKit
import Carbon.HIToolbox

/// The three answers are a single settings value. Never publish half of a
/// swap, where the same press could mean both "allow" and "deny".
// WHY: docs/decisions/2026-12-29-confirmation-drops.md
enum ConfirmationAction: String, CaseIterable, Identifiable {
    case accept, decline, timed
    var id: Self { self }

    var title: String {
        switch self {
        case .accept: "Confirm"
        case .decline: "Decline"
        case .timed: "Temporary access"
        }
    }

    var detail: String {
        switch self {
        case .accept: "Accept a request or save a suggestion."
        case .decline: "Decline a request or skip a suggestion."
        case .timed: "Allow access to all keys in a Case project for the time shown."
        }
    }

    var icon: String {
        switch self {
        case .accept: "checkmark"
        case .decline: "xmark"
        case .timed: "timer"
        }
    }
}

struct ConfirmationShortcuts: Equatable, Codable {
    var accept: HotkeyTapCombo
    var decline: HotkeyTapCombo
    var timed: HotkeyTapCombo

    static let defaults = Self(
        accept: .init(keyCode: UInt32(kVK_ANSI_Y), modifiers: UInt32(optionKey), keyTitle: "Y"),
        decline: .init(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(optionKey), keyTitle: "N"),
        timed: .init(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey), keyTitle: "A")
    )

    subscript(_ action: ConfirmationAction) -> HotkeyTapCombo {
        get {
            switch action {
            case .accept: accept
            case .decline: decline
            case .timed: timed
            }
        }
        set {
            switch action {
            case .accept: accept = newValue
            case .decline: decline = newValue
            case .timed: timed = newValue
            }
        }
    }

    /// These prompts can appear while someone types in a different app.
    /// A letter, capital letter, or a modifier on its own must not answer.
    static func canUse(_ combo: HotkeyTapCombo) -> Bool {
        let required = UInt32(controlKey | cmdKey | optionKey)
        return combo.modifiers & required != 0
            && combo.modifiers & ~(required | UInt32(shiftKey)) == 0
            && combo.keyCode < 127 && combo.keyCode != UInt32(kVK_Escape)
            && !(UInt32(kVK_RightCommand)...UInt32(kVK_Function)).contains(combo.keyCode)
            && !combo.keyTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isValid: Bool {
        let keys = ConfirmationAction.allCases.map { self[$0] }
        return keys.allSatisfy(Self.canUse) && Set(keys).count == keys.count
    }

    static func load(_ raw: String?) -> Self {
        guard let raw, let value = try? JSONDecoder().decode(Self.self, from: Data(raw.utf8)),
              value.isValid else { return .defaults }
        return value
    }

    var saved: String? {
        guard isValid, let data = try? JSONEncoder().encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func action(keyCode: UInt32, flags: CGEventFlags) -> ConfirmationAction? {
        ConfirmationAction.allCases.first { self[$0].keyCode == keyCode && self[$0].matchesConfirmationFlags(flags) }
    }

    func agentDecision(keyCode: UInt32, flags: NSEvent.ModifierFlags) -> Bool? {
        let flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
        if keyCode == UInt32(kVK_Escape), flags.intersection(.confirmationModifiers).isEmpty { return false }
        switch action(keyCode: keyCode, flags: flags) {
        case .accept: return true
        case .decline: return false
        default: return nil
        }
    }
}

extension CGEventFlags {
    static let confirmationModifiers: CGEventFlags = [.maskAlternate, .maskControl, .maskShift, .maskCommand, .maskSecondaryFn]
}

extension HotkeyTapCombo {
    func matchesConfirmationFlags(_ flags: CGEventFlags) -> Bool {
        var mask = CGEventFlags.confirmationModifiers
        // macOS also sets Fn on the dedicated arrow, navigation and function keys.
        if Self.nonTypingBareKeyCodes.contains(keyCode) { mask.remove(.maskSecondaryFn) }
        return flags.intersection(mask) == cgEventFlags
    }
}
