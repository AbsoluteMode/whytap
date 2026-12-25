import XCTest
import SwiftUI
@testable import Sidekey

@MainActor
final class OpenEdgeHotkeyTests: XCTestCase {
    private final class Monitor: HotkeyShortcutMonitoring {
        let shortcut: HotkeyShortcut
        var active = false
        var fail = false

        init(_ shortcut: HotkeyShortcut) { self.shortcut = shortcut }
        func start() throws {
            if fail { throw HotkeyRegistrationError.modifierMonitorUnavailable }
            active = true
        }
        func stop() { active = false }
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "OpenEdgeHotkeyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testRegistrationFollowsPlacementAndRebindingWithoutCapturingNotch() throws {
        let defaults = makeDefaults()
        let preferences = HotkeyPreferences(defaults: defaults)
        let placement = EdgeFanPreferences(defaults: defaults, center: NotificationCenter())
        let state = AppState()
        placement.mode = .notch
        var monitors: [Monitor] = []
        let subscription = AppDelegate.observeOpenEdgeShortcut(preferences, placement: placement, state: state) { key in
            let monitor = Monitor(key)
            monitors.append(monitor)
            return monitor
        }
        preferences.openEdgeShortcut = .combo(.optionD)
        XCTAssertTrue(monitors.isEmpty)
        placement.mode = .edge
        let first = try XCTUnwrap(monitors.first)
        XCTAssertTrue(first.active)
        XCTAssertEqual(first.shortcut, .combo(.optionD))
        placement.set(.top)
        placement.set(.left, fraction: 0.1)
        XCTAssertEqual(monitors.count, 1)
        preferences.openEdgeShortcut = .combo(.optionPeriod)
        XCTAssertFalse(first.active)
        XCTAssertEqual(monitors.last?.shortcut, .combo(.optionPeriod))
        placement.mode = .notch
        XCTAssertEqual(monitors.last?.active, false)
        XCTAssertEqual(preferences.openEdgeShortcut, .combo(.optionPeriod))
        placement.mode = .edge
        XCTAssertEqual(monitors.last?.active, true)
        preferences.openEdgeShortcut = nil
        XCTAssertEqual(monitors.last?.active, false)
        preferences.openEdgeShortcut = .holdSpace
        XCTAssertEqual(monitors.count, 3)
        preferences.openEdgeShortcut = .combo(.optionD)
        XCTAssertEqual(monitors.last?.active, true)
        state.hotkeyRecordingActive = true
        XCTAssertTrue(monitors.allSatisfy { !$0.active })
        preferences.openEdgeShortcut = .combo(.optionPeriod)
        XCTAssertEqual(monitors.count, 4)
        state.hotkeyRecordingActive = false
        XCTAssertEqual(monitors.last?.shortcut, .combo(.optionPeriod))
        XCTAssertEqual(monitors.last?.active, true)
        subscription.cancel()
        XCTAssertTrue(monitors.allSatisfy { !$0.active })
        placement.mode = .notch
        placement.mode = .edge
        XCTAssertEqual(monitors.count, 5)
    }

    func testUnavailableShortcutDoesNotDropTheSavedChoiceAndRecoversOnRebind() {
        let defaults = makeDefaults()
        let preferences = HotkeyPreferences(defaults: defaults)
        let placement = EdgeFanPreferences(defaults: defaults, center: NotificationCenter())
        let state = AppState()
        placement.mode = .edge
        preferences.openEdgeShortcut = .combo(.optionPeriod)
        let subscription = AppDelegate.observeOpenEdgeShortcut(preferences, placement: placement, state: state) { key in
            let monitor = Monitor(key)
            monitor.fail = key == .combo(.optionPeriod)
            return monitor
        }
        defer { subscription.cancel() }
        XCTAssertTrue(preferences.openEdgeShortcutUnavailable)
        XCTAssertEqual(preferences.openEdgeShortcut, .combo(.optionPeriod))
        preferences.openEdgeShortcut = .combo(.optionD)
        XCTAssertFalse(preferences.openEdgeShortcutUnavailable)
    }

    func testOpenEdgeSettingsOffscreen() throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_EDGE_SEARCH_RENDER_DIR"] else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let prefs = HotkeyPreferences(defaults: makeDefaults())
        for assigned in [false, true] {
            prefs.openEdgeShortcut = assigned ? .combo(.optionD) : nil
            try FeaturesFixture.render(HotkeysSettingsView(preferences: prefs),
                size: CGSize(width: 638, height: 780), dark: true,
                to: directory.appendingPathComponent(assigned ? "assigned.png" : "unassigned.png"), settle: 0.1)
        }
    }

    func testNewAndRestoredSettingsHelpConflictsClearAndReset() throws {
        let defaults = makeDefaults()
        let preferences = HotkeyPreferences(defaults: defaults)
        var config = preferences.configuration
        XCTAssertNil(config.openEdgeShortcut)
        XCTAssertFalse(HelpWindowContent.hotkeyRows(for: config).contains { $0.title == "Open Edge" })
        config.openEdgeShortcut = .combo(.optionD)
        try preferences.apply(config)
        let help = try XCTUnwrap(HelpWindowContent.hotkeyRows(for: config, includeAgent: false)
            .first { $0.title == "Open Edge" })
        XCTAssertEqual(help.contents, HotkeyShortcut.combo(.optionD).contents)
        XCTAssertEqual(HotkeyPreferences(defaults: defaults).configuration.openEdgeShortcut, config.openEdgeShortcut)
        let archive = try ConfigBackupRegistry.capture(defaults)
        let restored = makeDefaults()
        try ConfigBackupRegistry.apply(archive, sections: [.hotkeys], to: restored)
        XCTAssertEqual(HotkeyPreferences(defaults: restored).openEdgeShortcut, config.openEdgeShortcut)
        config.toolShortcuts[.brightness] = .combo(.optionD)
        XCTAssertThrowsError(try preferences.apply(config))
        XCTAssertEqual(Set(try XCTUnwrap(config.conflicts.first).actionTitles), ["Display", "Open Edge"])
        config.openEdgeShortcut = nil
        try preferences.apply(config)
        XCTAssertNil(HotkeyPreferences(defaults: defaults).openEdgeShortcut)
        defaults.set(HotkeyShortcut.combo(.optionPeriod).rawValue, forKey: "hotkeys.openEdgeShortcut")
        preferences.reloadFromDefaults()
        XCTAssertEqual(preferences.openEdgeShortcut, .combo(.optionPeriod))
        preferences.resetToDefaults()
        XCTAssertNil(HotkeyPreferences(defaults: defaults).openEdgeShortcut)
        defaults.set(HotkeyShortcut.holdSpace.rawValue, forKey: "hotkeys.openEdgeShortcut")
        XCTAssertNil(HotkeyPreferences(defaults: defaults).openEdgeShortcut)
    }
}
