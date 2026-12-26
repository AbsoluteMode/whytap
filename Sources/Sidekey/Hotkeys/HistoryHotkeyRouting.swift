import Carbon.HIToolbox
import CoreGraphics
import os

/// The Drop and Escape taps run away from AppKit. Publish only the combo
/// Carbon actually owns and whether the History drawer has the keyboard.
/// No tap needs to consult preferences or synchronously wait for main.
enum HistoryHotkeyRouting {
    private static let registered = OSAllocatedUnfairLock<HotkeyTapCombo?>(initialState: nil)
    private static let key = OSAllocatedUnfairLock(initialState: false)

    @MainActor static func setShortcut(_ combo: HotkeyTapCombo?) {
        registered.withLock { $0 = combo }
    }

    @MainActor static func setKey(_ active: Bool) {
        key.withLock { $0 = active }
    }

    static var isKey: Bool { key.withLock { $0 } }

    /// Only the modifiers of the active Hold gesture belong to Drop.
    /// Carbon still matches the registered shortcut against the actual flags.
    @MainActor static var heldDropModifiers: CGEventFlags {
        guard isKey, AppState.shared.phase == .recording else { return [] }
        let config = HotkeyPreferences.shared.configuration
        guard config.normalizedDropGesture == .hold, case .combo(let combo) = config.dropVoiceShortcut else { return [] }
        return combo.cgEventFlags.intersection(SpaceHoldMonitor.functionalModifierMask)
    }

    static func ownsPress(_ code: CGKeyCode, flags: CGEventFlags, isRepeat: Bool,
                          heldDropModifiers: CGEventFlags = []) -> Bool {
        let modifiers = flags.intersection(SpaceHoldMonitor.functionalModifierMask)
        if let combo = registered.withLock({ $0 }), combo.keyCode == code, combo.cgEventFlags == modifiers {
            return !isRepeat
        }
        guard modifiers.subtracting(heldDropModifiers).isEmpty, isKey else { return false }
        switch Int(code) {
        case kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow: return true
        case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape: return !isRepeat
        default: return false
        }
    }

    /// The nonactivating panel can accept navigation during speech. Once
    /// speech ends, the external field must have its keyboard back for paste.
    static func yieldsKeyboard(_ phase: AppPhase) -> Bool {
        phase.dropInFlight && phase != .recording
    }
}
