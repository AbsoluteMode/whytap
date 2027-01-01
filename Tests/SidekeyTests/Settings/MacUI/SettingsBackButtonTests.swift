import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class SettingsBackButtonTests: XCTestCase {
    func testCapsuleAcceptsClicksOnBothInsetsAndRespectsDisabledState() throws {
        var count = 0
        let button = SettingsBackButton(title: "Meeting Notes") { count += 1 }
        let host = NSHostingView(rootView: button.disabled(false))
        let size = host.fittingSize
        XCTAssertEqual(size.height, 30)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else { return XCTFail("No isolated window") }

        func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        func click(at x: CGFloat) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: size.height / 2), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
                settle()
            }
        }

        settle()
        try click(at: 5)
        XCTAssertEqual(count, 1)
        try click(at: size.width - 5)
        XCTAssertEqual(count, 2)
        host.rootView = button.disabled(true)
        settle()
        try click(at: size.width / 2)
        XCTAssertEqual(count, 2)
        XCTAssertFalse(window.isKeyWindow)
    }
}
