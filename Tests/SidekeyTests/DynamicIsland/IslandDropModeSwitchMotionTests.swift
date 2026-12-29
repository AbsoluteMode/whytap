import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// The fan and hotkey must agree throughout a sequence of quick mode changes.
/// EdgeModeReadoutTests covers the animation and direction at all four edges.
@MainActor
final class IslandDropModeSwitchMotionTests: XCTestCase {
    func testSwitchAnimationHonorsReduceMotion() {
        XCTAssertNil(IslandDropModeControl.switchAnimation(reduceMotion: true))
        XCTAssertNotNil(IslandDropModeControl.switchAnimation(reduceMotion: false))
    }

    func testSwitchingBetweenTheFanAndHotkeyReplacesFeedbackInPlace() async throws {
        let suite = "EdgeDropReadout.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState()
        let bridge = IslandHoverHitBridge()
        bridge.monitorsHotkeyEvents = false
        var mode: TranscriptionMode = .fast
        var presentation: EdgePresentation?
        var actions = IslandActions.noOp
        actions.currentDropMode = { mode }
        actions.toggleDropMode = { source in
            XCTAssertEqual(source, .island)
            mode = IslandDropModeControl.nextMode(after: mode)
            return mode
        }
        let view = IslandView(onEdgeChange: { presentation = $0 }, appState: state,
                              hoverHitBridge: bridge, actions: actions,
                              displayPreferences: DisplayPreferences(defaults: defaults),
                              hoverLayout: HoverLayoutStore(defaults: defaults))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: IslandHoverPanelHitZone.hostWidth(compactWidth: 310), height: 671),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
        }
        try await settle()
        for index in 0..<4 {
            let expected = IslandDropModeControl.nextMode(after: mode)
            if index.isMultiple(of: 2) {
                bridge.edgeActions.send(.tool(.dropMode))
            } else {
                mode = expected
                state.publishDropModeHotkeyToggle(mode)
            }
            try await settle()
            let current = try XCTUnwrap(presentation)
            XCTAssertEqual(mode, expected)
            XCTAssertEqual(current.fan?.dropMode, expected)
            XCTAssertEqual(current.feedback.mode, expected)
            XCTAssertFalse(current.showsIsland)
            XCTAssertFalse(bridge.dispatchEnabled)
        }
        XCTAssertFalse(window.isVisible || window.isKeyWindow)
    }
}
