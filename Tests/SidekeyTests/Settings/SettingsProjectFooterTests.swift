import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// Offscreen checks of the Settings footer's update button. The window is
/// never ordered front.
@MainActor
final class SettingsProjectFooterTests: XCTestCase {
    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        AppState.shared.updateAvailable = nil
        AppState.shared.screenshotActive = false
    }

    override func tearDown() {
        AppState.shared.updateAvailable = nil
        AppState.shared.screenshotActive = false
        super.tearDown()
    }

    func test_onlyEnabledFooterActionsShowAPointingHand() {
        let controller = UpdateController(appState: .shared, updatesEnabled: false,
                                          downloadAction: {}, installAction: {})
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: SettingsProjectFooter(identity: .current, updateController: controller, openHelp: {}))
        window.contentView = host
        defer { window.contentView = nil }

        func cursorViews(in view: NSView) -> Int {
            let own = String(reflecting: type(of: view)).hasSuffix("SettingsFooterLinkCursor.CursorView")
                && !view.bounds.isEmpty ? 1 : 0
            return own + view.subviews.reduce(0) { $0 + cursorViews(in: $1) }
        }
        func layout() {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            host.layoutSubtreeIfNeeded()
        }

        layout()
        XCTAssertEqual(cursorViews(in: host), 3, "no update: only the Whytap, GitHub and Help links")

        controller.handleDiscovered(version: "2.2.27", build: "2000")
        layout()
        XCTAssertEqual(cursorViews(in: host), 4, "the three links and enabled Update")

        controller.updateFromSettings()
        layout()
        XCTAssertEqual(controller.settingsOffer?.action, .downloading)
        XCTAssertEqual(cursorViews(in: host), 3, "disabled Updating… has no pointing hand")

        AppState.shared.screenshotActive = true
        controller.applyDriverStage(.readyToInstall)
        layout()
        XCTAssertEqual(controller.settingsOffer?.action, .restart)
        XCTAssertEqual(cursorViews(in: host), 4, "enabled Restart has the pointing hand again")
    }
    /// The three links sit one per row in the narrow sidebar, left-aligned and
    /// wide enough for their whole labels (a row of three truncated "Whytap"
    /// and "GitHub"). Set WHYTAP_FOOTER_SNAPSHOT to a path to also write a PNG.
    func test_linksAreStackedVerticallyWithFullLabels() throws {
        let selection = SettingsWindowSelection(selectedTab: .other)
        selection.query = "microphone"
        let host = NSHostingView(rootView: SettingsProjectFooter(identity: .current) {
            selection.visit(.help)
        }
            .frame(width: 200).background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 160)
        let window = NSWindow(contentRect: host.frame.offsetBy(dx: -20_000, dy: -20_000),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else { return XCTFail("No isolated window") }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()

        func cursorFrames(in view: NSView) -> [NSRect] {
            var found: [NSRect] = []
            if String(reflecting: type(of: view)).hasSuffix("SettingsFooterLinkCursor.CursorView"), !view.bounds.isEmpty {
                found.append(view.convert(view.bounds, to: nil))
            }
            return found + view.subviews.flatMap { cursorFrames(in: $0) }
        }
        let rows = cursorFrames(in: host).sorted { $0.maxY > $1.maxY }
        XCTAssertEqual(rows.count, 3, "Whytap, GitHub and Help")
        for row in rows {
            XCTAssertEqual(row.minX, rows[0].minX, accuracy: 0.5, "left-aligned")
            XCTAssertGreaterThan(row.width, 90, "room for the icon and the whole label")
        }
        for (upper, lower) in zip(rows, rows.dropFirst()) {
            XCTAssertGreaterThanOrEqual(upper.minY, lower.maxY - 0.5, "one link per row, no overlap")
        }

        // Window coordinates run bottom-up. The right edge of the last row
        // must open the built-in Help page as well as its icon and label.
        let help = try XCTUnwrap(rows.last)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: help.maxX - 12, y: help.midY), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(selection.page, .help)
        XCTAssertTrue(selection.query.isEmpty)
        XCTAssertFalse(window.isKeyWindow)

        if let path = ProcessInfo.processInfo.environment["WHYTAP_FOOTER_SNAPSHOT"],
           let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }

    /// Help is the last link, as is usual on macOS (owner, 2026-11-27):
    /// Whytap, GitHub, Help from top to bottom.
    func test_helpIsTheLastFooterLink() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("Sources/Sidekey/Settings/SettingsProjectFooter.swift"),
                              encoding: .utf8)
        let marker = "SettingsFooterLink(title: \""
        let titles = text.components(separatedBy: marker).dropFirst()
            .compactMap { $0.split(separator: "\"", maxSplits: 1).first.map(String.init) }
        XCTAssertEqual(titles, ["Whytap", "GitHub", "Help"])
    }
}
