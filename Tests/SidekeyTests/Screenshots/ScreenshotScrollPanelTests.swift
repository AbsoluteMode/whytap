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
        XCTAssertEqual(label.stringValue, "Scroll slowly")
        XCTAssertFalse(done.isEnabled)
        panel.update(status: .scrolling(width: 3456, height: 2234), canFinish: true, busy: false)
        XCTAssertTrue(done.isEnabled)
        XCTAssertTrue(done.acceptsFirstResponder)
        done.performClick(nil)
        XCTAssertEqual(finished, 1)
        panel.update(status: .building, canFinish: true, busy: true)
        XCTAssertFalse(done.isEnabled)
        XCTAssertFalse(done.acceptsFirstResponder)
        XCTAssertTrue(cancel.isEnabled)
        cancel.performClick(nil)
        XCTAssertEqual(cancelled, 1)
        XCTAssertEqual(finished, 1)
        XCTAssertFalse(panel.isVisible)
    }

    func testStatusAndActionsRemainOnOneLineAtEveryWidthAndDigitCount() throws {
        _ = NSApplication.shared
        let statuses: [ScreenshotScrollStatus] = [
            .preparing, .scrolling(width: 12, height: 19), .scrolling(width: 3456, height: 2234),
            .scrolling(width: 32768, height: 32768), .lostOverlap, .limit, .building
        ]
        // Both sides of the width thresholds for abbreviated text, icons and font.
        for side in [0, 188, 211, 212, 299, 300, 423, 424] {
            let crop = screen.divided(atDistance: CGFloat(side), from: .maxXEdge).remainder
            let panel = ScreenshotScrollPanel(selection: crop, visibleFrame: screen, onDone: {}, onCancel: {})
            defer { panel.close() }
            let surface = try XCTUnwrap(panel.contentView)
            let frame = panel.frame
            if side > 0 { XCTAssertFalse(frame.intersects(crop)) }
            let label = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSTextField }.first)
            let buttons = surface.subviews.compactMap { $0 as? NSButton }
            let positions = buttons.map(\.frame)
            let textFrame = label.frame
            XCTAssertEqual(buttons.map { $0.accessibilityLabel() }, ["Cancel", "Done"])
            XCTAssertEqual(label.maximumNumberOfLines, 1)
            XCTAssertEqual(textFrame.midY, surface.bounds.midY, accuracy: 0.5)
            for button in buttons {
                XCTAssertEqual(button.frame.midY, surface.bounds.midY)
                XCTAssertTrue(surface.bounds.contains(button.frame))
                XCTAssertFalse(button.frame.intersects(textFrame))
                XCTAssertTrue(button.image != nil || !button.title.isEmpty)
            }
            for status in statuses {
                panel.update(status: status, canFinish: true, busy: false)
                surface.layoutSubtreeIfNeeded()
                XCTAssertEqual(frame, panel.frame)
                XCTAssertEqual(label.frame, textFrame)
                XCTAssertEqual(positions, buttons.map(\.frame))
                XCTAssertTrue(surface.bounds.contains(textFrame))
                let natural = (label.stringValue as NSString).size(withAttributes: [.font: try XCTUnwrap(label.font)])
                XCTAssertLessThanOrEqual(ceil(natural.width) + 4, textFrame.width, "\(side): \(status)")
                XCTAssertLessThanOrEqual(label.intrinsicContentSize.height, textFrame.height, "\(side): \(status)")
                if side == 0 { XCTAssertEqual(label.stringValue, status.text()) }
                if status.text().contains("32768") {
                    XCTAssertTrue(label.stringValue.contains("32768"))
                    XCTAssertTrue(label.stringValue.hasSuffix(" px"))
                    XCTAssertEqual(label.accessibilityLabel(), status.text())
                }
            }
            XCTAssertFalse(panel.isVisible)
        }
    }

    func testRenderScrollPanelOffscreen() throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_SHOT_HINT_RENDER_DIR"] else {
            throw XCTSkip("Opt-in native scrolling panel renders")
        }
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (size, margin) in [("wide", 0), ("narrow", 188), ("medium", 300)] {
            let crop = screen.divided(atDistance: CGFloat(margin), from: .maxXEdge).remainder
            let panel = ScreenshotScrollPanel(selection: crop, visibleFrame: screen, onDone: {}, onCancel: {})
            defer { panel.close() }
            let view = try XCTUnwrap(panel.contentView)
            for (theme, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                panel.appearance = NSAppearance(named: name)
                let examples: [(String, ScreenshotScrollStatus)] = [
                    ("ready", .scrolling(width: 32768, height: 32768)),
                    ("sample", .scrolling(width: 1280, height: 7560)), ("retry", .lostOverlap)
                ]
                for (state, status) in examples {
                    panel.update(status: status, canFinish: state != "retry", busy: false)
                    view.layoutSubtreeIfNeeded()
                    let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: image)
                    let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
                    try data.write(to: folder.appendingPathComponent("scroll-panel-\(size)-\(theme)-\(state).png"))
                }
            }
            XCTAssertFalse(panel.isVisible)
        }
    }
}
