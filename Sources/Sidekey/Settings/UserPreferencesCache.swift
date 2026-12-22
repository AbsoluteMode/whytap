import Foundation
import OSLog

/// Only fixed labels reach the local log. An external change means a read
/// observed a value that did not come through this cache's setter.
enum DropModeSource: String {
    case hotkey, island, settings, appControl, external
}

/// Local store of the user's Drop mode and the capability opt-in flags.
///
/// The Dynamic Island drop-mode control reads this for a fast, synchronous
/// view of the current mode (and to flip it). Both modes use the same
/// realtime transcription pipeline for Drop; the mode only decides whether
/// the transcript runs through the cleanup LLM before the paste.
///
/// Mirrors the `PrivacyPreferences` storage pattern: namespaced
/// UserDefaults keys (`sidekey.preferences.*`), an injectable `UserDefaults`
/// instance for tests, and `@MainActor` so the singleton is naturally safe
/// to call from AppKit + SwiftUI contexts.
@MainActor
final class UserPreferencesCache {
    private static let modeLog = OSLog(subsystem: "com.rootwise.sidekey", category: "drop-mode")
    static let shared = UserPreferencesCache { source, old, new in
        os_log("mode change source=%{public}@ from=%{public}@ to=%{public}@",
               log: modeLog, type: .default, source.rawValue, old.rawValue, new.rawValue)
    }

    private enum Key {
        /// Stored as the raw `TranscriptionMode` string (`"fast"` / `"smart"`).
        static let transcriptionMode = "sidekey.preferences.transcriptionMode"
        /// Capability opt-in flags (default OFF — `UserDefaults.bool(forKey:)`
        /// returns `false` for an absent key).
        static let agentEnabled = "sidekey.preferences.agentEnabled"
        static let meetingsEnabled = "sidekey.preferences.meetingsEnabled"
        static let googleEnabled = "sidekey.preferences.googleEnabled"
    }

    private let defaults: UserDefaults
    private let report: ((DropModeSource, TranscriptionMode, TranscriptionMode) -> Void)?
    private var lastObservedMode: TranscriptionMode
    private var writingSource: DropModeSource?

    /// Designated initialiser takes a `UserDefaults` instance so tests
    /// can isolate writes to a UUID-named suite. Production callers use
    /// `UserPreferencesCache.shared`, which binds to
    /// `UserDefaults.standard`.
    init(defaults: UserDefaults = .standard,
         report: ((DropModeSource, TranscriptionMode, TranscriptionMode) -> Void)? = nil) {
        self.defaults = defaults
        self.report = report
        lastObservedMode = Self.storedMode(in: defaults)
    }

    private static func storedMode(in defaults: UserDefaults) -> TranscriptionMode {
        defaults.string(forKey: Key.transcriptionMode).flatMap(TranscriptionMode.init(rawValue:)) ?? .fast
    }

    /// Current Drop mode. Returns `.fast` on first launch or when a stale /
    /// corrupted value somehow ended up in defaults.
    var currentMode: TranscriptionMode {
        let mode = Self.storedMode(in: defaults)
        recordChange(to: mode, source: writingSource ?? .external)
        return mode
    }

    private func recordChange(to mode: TranscriptionMode, source: DropModeSource) {
        let old = lastObservedMode
        guard old != mode else { return }
        lastObservedMode = mode
        report?(source, old, mode)
    }

    /// Persists `mode` to `UserDefaults`. The next `currentMode` read
    /// (on the same or any other instance) reflects the new value.
    func setMode(_ mode: TranscriptionMode, source: DropModeSource = .settings) {
        let previousMode = currentMode
        // An observer can read currentMode inside set(). Attribute the actual
        // stored transition to its caller once, even on a synchronous read.
        let enclosingSource = writingSource
        writingSource = source
        defaults.set(mode.rawValue, forKey: Key.transcriptionMode)
        recordChange(to: Self.storedMode(in: defaults), source: source)
        writingSource = enclosingSource
        guard mode != previousMode else { return }
        NotificationCenter.default.post(name: .sidekeyDropModeChanged, object: self)
    }

    // MARK: - Capability opt-in flags

    /// Whether the user has opted in to the agent (R-Cmd) capability.
    /// Defaults to `false`.
    var currentAgentEnabled: Bool { defaults.bool(forKey: Key.agentEnabled) }
    func setAgentEnabled(_ on: Bool) {
        guard on != currentAgentEnabled else { return }
        defaults.set(on, forKey: Key.agentEnabled)
        NotificationCenter.default.post(name: .sidekeyCapabilityFlagsChanged, object: nil)
    }

    /// Whether the user has opted in to Meeting Notes. Defaults to `false`.
    var currentMeetingsEnabled: Bool { defaults.bool(forKey: Key.meetingsEnabled) }
    func setMeetingsEnabled(_ on: Bool) {
        guard on != currentMeetingsEnabled else { return }
        defaults.set(on, forKey: Key.meetingsEnabled)
        NotificationCenter.default.post(name: .sidekeyCapabilityFlagsChanged, object: nil)
    }

    /// Whether the user has opted in to the Google search capability.
    /// Defaults to `false`.
    var currentGoogleEnabled: Bool { defaults.bool(forKey: Key.googleEnabled) }
    func setGoogleEnabled(_ on: Bool) {
        guard on != currentGoogleEnabled else { return }
        defaults.set(on, forKey: Key.googleEnabled)
        NotificationCenter.default.post(name: .sidekeyCapabilityFlagsChanged, object: nil)
    }
}

extension Notification.Name {
    /// Every mode control observes the same synchronous stored preference.
    static let sidekeyDropModeChanged = Notification.Name("sidekey.dropMode.changed")
    /// Posted by `UserPreferencesCache` whenever a capability flag
    /// (agent/meetings/google) actually changes value. AppDelegate
    /// listens to reconcile subsystem arming.
    static let sidekeyCapabilityFlagsChanged = Notification.Name("sidekey.capabilityFlags.changed")
}
