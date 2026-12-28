import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class CaseProtectSettingsTests: XCTestCase {
    func testCaseProtectOffInSettings() async throws {
        let fixture = try await FeaturesFixture(.freshInstall)
        defer { fixture.cleanUp() }
        XCTAssertTrue(fixture.environment.caseProtect.isEnabled)
        fixture.environment.caseProtect.isEnabled = false
        let selection = SettingsWindowSelection(selectedTab: .features)
        selection.open(.caseVault)
        try FeaturesFixture.render(fixture.shell(selection: selection),
                                   size: NSSize(width: 960, height: 820), dark: true,
                                   to: FeaturesFixture.renderDirectory?.appendingPathComponent("case-dark-off.png"))
        XCTAssertFalse(fixture.environment.caseProtect.isEnabled)
    }

    func testCaseProtectSwitchDoesNotOpenCaseAndRespectsDisabledState() throws {
        let protection = CaseProtectSettings(defaults: nil)
        let card = CaseFeatureSettings(protection: protection) { XCTFail("Unexpected Open Case") }
            .frame(width: 640, height: 200, alignment: .bottom)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: card.disabled(false))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else { return XCTFail("No isolated window") }
        func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        }
        // MacRow's trailing inset is 14 pt. Case now uses the compact switch.
        let track = MacSwitch.Size.compact.track.width
        let middle = host.bounds.width - 14 - track / 2
        func send(_ type: NSEvent.EventType, x: CGFloat? = nil) throws {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x ?? middle, y: 29), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            settle()
        }
        settle()
        try send(.leftMouseDown)
        try send(.leftMouseUp)
        XCTAssertFalse(protection.isEnabled)
        try send(.leftMouseDown, x: middle - 8)
        try send(.leftMouseDragged, x: middle + 8)
        try send(.leftMouseUp, x: middle + 8)
        XCTAssertTrue(protection.isEnabled)
        host.rootView = card.disabled(true)
        settle()
        try send(.leftMouseDown)
        try send(.leftMouseUp)
        XCTAssertTrue(protection.isEnabled)
        XCTAssertFalse(NSScreen.screens.contains { $0.frame.intersects(window.frame) })
        XCTAssertFalse(window.isKeyWindow)
    }
}
