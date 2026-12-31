import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class EdgeTasksPointerPanelTests: XCTestCase {
    private final class Island: NSPanel {
        var clicks: [NSEvent] = []
        override func sendEvent(_ event: NSEvent) { clicks.append(event) }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    func testOnlyTheOpenTasksDrawerIsCovered() {
        func presentation(_ tool: HoverTool, open: Bool = true, shown: Bool = true) -> EdgePresentation {
            let fan = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false,
                                    drawerOpen: open, command: tool)
            return EdgePresentation(fan: fan, showsIsland: shown, wide: false, leading: false)
        }
        XCTAssertTrue(EdgeTasksPointerPanel.covers(presentation(.tasks)))
        XCTAssertFalse(EdgeTasksPointerPanel.covers(presentation(.calendar)))
        XCTAssertFalse(EdgeTasksPointerPanel.covers(presentation(.tasks, open: false)))
        XCTAssertFalse(EdgeTasksPointerPanel.covers(presentation(.tasks, shown: false)))
        XCTAssertFalse(EdgeTasksPointerPanel.covers(nil))
    }

    func testMissedStatusClickReachesTheIslandAtItsOriginalPosition() throws {
        _ = NSApplication.shared
        let host = CGRect(x: -22000, y: -22000, width: 700, height: 520)
        let island = Island(contentRect: host, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        island.isReleasedWhenClosed = false
        island.ignoresMouseEvents = true
        let compact = CGRect(x: host.minX + 170, y: host.maxY - 38, width: 310, height: 38)
        let zone = IslandHoverPanelHitZone(compactFrame: compact,
            bandHeight: TodoHoverView.contentHeight + IslandDropModeControl.detachedPanelGap)
        let drawer = zone.drawerFrame
        let panel = EdgeTasksPointerPanel(frame: drawer)
        defer { panel.dismiss(); panel.close(); island.close() }
        panel.follow(island, drawer: drawer)
        XCTAssertTrue(panel.parent === island)
        XCTAssertFalse(panel.canBecomeKey || panel.canBecomeMain || panel.hasShadow || panel.ignoresMouseEvents)
        XCTAssertEqual(panel.frame, drawer)
        XCTAssertFalse(panel.frame.intersects(zone.transitionFrame))
        XCTAssertFalse(panel.frame.intersects(compact))
        let point = CGPoint(x: 113, y: drawer.height - 223)
        let expected = island.convertPoint(fromScreen: CGPoint(x: drawer.minX + point.x, y: drawer.minY + point.y))
        let sequence: [NSEvent.EventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseUp]
        for type in sequence {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [.shift],
                timestamp: 20, windowNumber: panel.windowNumber, context: nil, eventNumber: 7, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
        }
        XCTAssertEqual(island.clicks.map(\.type), sequence)
        for event in island.clicks {
            XCTAssertEqual(event.windowNumber, island.windowNumber)
            XCTAssertEqual(event.locationInWindow, expected)
            XCTAssertTrue(event.modifierFlags.contains(.shift))
            XCTAssertEqual(event.timestamp, 20)
        }
        let smaller = CGRect(x: drawer.minX, y: drawer.maxY - 106, width: 310, height: 106)
        panel.follow(island, drawer: smaller)
        XCTAssertEqual(panel.frame, smaller)
        XCTAssertFalse(panel.frame.contains(island.convertPoint(toScreen: expected)))
        panel.dismiss()
        XCTAssertNil(panel.parent)
        XCTAssertFalse(panel.isVisible)
    }
}
