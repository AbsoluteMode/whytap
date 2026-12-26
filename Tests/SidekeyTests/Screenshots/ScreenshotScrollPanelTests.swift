import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class ScreenshotScrollPanelTests: XCTestCase {
    private let screen = CGRect(x: -1380, y: -320, width: 1280, height: 830)

    func testPlacementUsesClearStripsAndKeepsFullDisplayControlsVisible() {
        let safe = screen.insetBy(dx: 8, dy: 8)
        for crop in [
            screen.divided(atDistance: 70, from: .maxYEdge).remainder,
            screen.divided(atDistance: 70, from: .minYEdge).remainder,
            screen.divided(atDistance: 192, from: .minXEdge).remainder,
            screen.divided(atDistance: 260, from: .maxXEdge).remainder
        ] {
            let rect = ScreenshotScrollPanel.placement(selection: crop, visibleFrame: screen)
            XCTAssertTrue(safe.contains(rect))
            XCTAssertFalse(rect.intersects(crop))
        }
        let full = ScreenshotScrollPanel.placement(selection: screen, visibleFrame: screen)
        XCTAssertTrue(safe.contains(full))
        XCTAssertFalse(full.contains(CGPoint(x: screen.midX, y: screen.midY)))
    }

    func testPanelNeverTakesFocusOrPublishesWhileBusy() throws {
        _ = NSApplication.shared
        var finished = 0, cancelled = 0
        let panel = ScreenshotScrollPanel(selection: screen, visibleFrame: screen,
                                          onDone: { finished += 1 }, onCancel: { cancelled += 1 })
        defer { panel.close() }
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertEqual(panel.sharingType, .none)
        let view = try XCTUnwrap(panel.contentView)
        let buttons = view.subviews.compactMap { $0 as? ScreenshotToolbarButton }
        let done = try XCTUnwrap(buttons.first { $0.title == "Done" })
        let cancel = try XCTUnwrap(buttons.first { $0.title == "Cancel" })
        let label = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(label.stringValue, "Scroll down slowly")
        XCTAssertFalse(done.isEnabled)
        panel.update(status: "Scroll down slowly · 2,234 px", canFinish: true, busy: false)
        XCTAssertTrue(done.isEnabled)
        XCTAssertTrue(done.acceptsFirstResponder)
        done.performClick(nil)
        XCTAssertEqual(finished, 1)
        panel.update(status: "Building screenshot…", canFinish: true, busy: true)
        XCTAssertFalse(done.isEnabled)
        XCTAssertFalse(done.acceptsFirstResponder)
        XCTAssertTrue(cancel.isEnabled)
        cancel.performClick(nil)
        XCTAssertEqual(cancelled, 1)
        XCTAssertEqual(finished, 1)
        XCTAssertFalse(panel.isVisible)
    }

    func testChangingStatusNeverMovesControlsOrOverlapsButtonsInASideStrip() throws {
        _ = NSApplication.shared
        let crop = screen.divided(atDistance: 188, from: .maxXEdge).remainder
        let panel = ScreenshotScrollPanel(selection: crop, visibleFrame: screen, onDone: {}, onCancel: {})
        defer { panel.close() }
        let surface = try XCTUnwrap(panel.contentView)
        let frame = panel.frame
        let label = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSTextField }.first)
        let buttons = surface.subviews.compactMap { $0 as? NSButton }
        let positions = buttons.map(\.frame)
        XCTAssertEqual(positions.count, 2)
        for status in ["Scroll down slowly · 32,768 px", "Lost overlap · Scroll back up slowly",
                       "Limit reached · Finish this capture", "Preparing capture…"] {
            panel.update(status: status, canFinish: true, busy: false)
            surface.layoutSubtreeIfNeeded()
            XCTAssertEqual(label.stringValue, status)
            XCTAssertEqual(frame, panel.frame)
            XCTAssertTrue(surface.bounds.contains(label.frame))
            XCTAssertEqual(positions, buttons.map(\.frame))
            for position in positions {
                XCTAssertTrue(surface.bounds.contains(position))
                XCTAssertFalse(position.intersects(label.frame))
            }
        }
        XCTAssertFalse(panel.isVisible)
    }
}
