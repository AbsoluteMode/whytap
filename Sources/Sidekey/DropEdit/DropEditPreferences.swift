import Foundation

/// Repeating Drop can share the last insertion with Smart's text model,
/// including in Fast. Keep this opt-in independent of both mode and Agent.
/// WHY: docs/decisions/2026-12-19-drop-edit.md
@MainActor
final class DropEditPreferences {
    static let shared = DropEditPreferences()
    nonisolated static let enabledDefaultsKey = "com.sidekey.drop.edit.enabled"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledDefaultsKey) }
        set { defaults.set(newValue, forKey: Self.enabledDefaultsKey) }
    }
}
