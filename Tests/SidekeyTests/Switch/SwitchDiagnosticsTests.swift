import Foundation
import XCTest
@testable import Sidekey

final class SwitchDiagnosticsTests: XCTestCase {
    @MainActor
    func testOnlyChangesWriteDefaultsAndMissingValuesAreRestored() throws {
        let suite = "switch-diagnostics-" + UUID().uuidString
        let defaults = try XCTUnwrap(RecordingDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tap = TestTap()
        let controller = LayoutSwitchController(defaults: defaults, tap: tap)
        let traceKey = "sidekey.debug.layoutSwitchTrace"
        let lineKey = "sidekey.debug.layoutSwitch"
        defaults.set(true, forKey: LayoutSwitchController.diagnosticsKey)
        defaults.writes = []

        var line = controller.diagnostics()
        XCTAssertEqual(defaults.writes, [traceKey, lineKey])
        XCTAssertEqual(defaults.string(forKey: traceKey), "")
        XCTAssertTrue(defaults.string(forKey: lineKey) == line)

        // The active app and layout are live inputs, even for an idle tap.
        for _ in 0..<10 {
            defaults.writes = []
            let next = controller.diagnostics()
            XCTAssertEqual(defaults.writes, line.utf8.elementsEqual(next.utf8) ? [] : [lineKey])
            line = next
        }

        tap.eventCount += 1
        defaults.writes = []
        let changed = controller.diagnostics()
        XCTAssertEqual(defaults.writes, [lineKey])
        XCTAssertTrue(defaults.string(forKey: lineKey) == changed)

        defaults.set("stale", forKey: traceKey)
        defaults.writes = []
        let repaired = controller.diagnostics()
        XCTAssertEqual(defaults.writes, changed.utf8.elementsEqual(repaired.utf8) ? [traceKey] : [traceKey, lineKey])
        XCTAssertEqual(defaults.string(forKey: traceKey), "")

        defaults.removeObject(forKey: traceKey)
        defaults.set(42, forKey: lineKey)
        defaults.writes = []
        let restored = controller.diagnostics()
        XCTAssertEqual(defaults.writes, [traceKey, lineKey])
        XCTAssertEqual(defaults.string(forKey: traceKey), "")
        XCTAssertTrue(defaults.object(forKey: lineKey) as? String == restored)
    }

    private final class RecordingDefaults: UserDefaults, @unchecked Sendable {
        var writes: [String] = []
        override func set(_ value: Any?, forKey key: String) {
            writes.append(key)
            super.set(value, forKey: key)
        }
    }

    @MainActor
    private final class TestTap: SwitchKeyTapping {
        var eventCount = 0
        func start(session: SwitchSession, select: @escaping @MainActor (Int) -> Void,
                   applied: @escaping @MainActor (SwitchKeyOutcome) -> Void,
                   onFailure: @escaping @MainActor () -> Void) -> Bool { false }
        func stop() {}
        func withSession(_ body: (SwitchSession) -> Void) {}
    }
}
