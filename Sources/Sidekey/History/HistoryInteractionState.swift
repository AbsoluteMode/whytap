import AppKit
import Foundation

/// The filters shared by the History surfaces.
enum HistoryStripMode: String, CaseIterable, Equatable {
    case agent
    case drop
    case clipboard
}

@MainActor
final class HistoryInteractionState {
    private static let lastModeDefaultsKey = "sidekey.history.lastMode"
    private let userDefaults: UserDefaults
    private var lastFilter: HistoryStripMode?
    /// The destination shown by this opening. A later Drop can replace
    /// the engine's remembered recipient without changing this selection.
    var target: AutoPasteEngine.RememberedTarget?
    var targetAppName: String? { target?.name }

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        lastFilter = userDefaults.string(forKey: Self.lastModeDefaultsKey)
            .flatMap(HistoryStripMode.init(rawValue:))
    }

    func rememberedFilter() -> HistoryStripMode {
        lastFilter ?? .clipboard
    }

    func rememberFilter(_ filter: HistoryStripMode) {
        lastFilter = filter
        userDefaults.set(filter.rawValue, forKey: Self.lastModeDefaultsKey)
    }
}

/// Bind to the window and element the editor actually exposes. Chromium
/// may expose only a window, or neither. Preserve the existing PID fallback
/// in that case. Never ask for text, selections, or window titles.
@MainActor
enum HistoryFocus {
    static func capture(_ application: NSRunningApplication) -> AutoPasteEngine.ReturnedField {
        let pid = application.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.075)
        func focused(_ key: String) -> AXUIElement? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, key as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        let window = focused(kAXFocusedWindowAttribute)
        let field = focused(kAXFocusedUIElementAttribute)
        return AutoPasteEngine.ReturnedField {
            guard !application.isTerminated,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
            if let window {
                guard let current = focused(kAXFocusedWindowAttribute), CFEqual(current, window) else { return false }
            }
            if let field {
                guard let current = focused(kAXFocusedUIElementAttribute), CFEqual(current, field) else { return false }
            }
            return true
        }
    }
}

/// A one-shot handoff for the original, still-mounted History drawer.
/// A closure or editor from another opening must never acquire focus.
@MainActor
struct HistoryKeyboardHandoff {
    private weak var keys: HistoryHoverKeyMonitor?
    private weak var field: AutoPasteEngine.ReturnedField?

    mutating func yield(keys: HistoryHoverKeyMonitor?, field: AutoPasteEngine.ReturnedField?) {
        self.keys = keys
        self.field = field
    }

    mutating func resume(keys current: HistoryHoverKeyMonitor?, field currentField: AutoPasteEngine.ReturnedField?,
                         drawerActive: Bool, keyboardAvailable: Bool) -> Bool {
        defer { self = Self() }
        guard drawerActive, keyboardAvailable, let keys, keys === current,
              let field, field === currentField else { return false }
        return field.focused()
    }
}
