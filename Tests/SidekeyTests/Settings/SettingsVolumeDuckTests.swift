import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class SettingsVolumeDuckTests: XCTestCase {
    func test_volumeDuckToggle_persistsToUserDefaults() {
        let suiteName = "test.volumeduck.toggle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default (unset) reads true.
        let config = VolumeDuckConfig(defaults: defaults)
        XCTAssertTrue(config.isEnabled, "unset volume-duck flag should default to on")

        // Writing false persists and reads back false from a fresh instance
        // reading the same suite.
        config.isEnabled = false
        XCTAssertFalse(config.isEnabled)
        let reread = VolumeDuckConfig(defaults: defaults)
        XCTAssertFalse(reread.isEnabled, "stored false must survive a re-read")

        // Toggling back on persists too.
        config.isEnabled = true
        XCTAssertTrue(VolumeDuckConfig(defaults: defaults).isEnabled)
    }
}
