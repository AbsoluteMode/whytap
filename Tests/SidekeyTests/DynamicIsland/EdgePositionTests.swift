import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgePositionTests: XCTestCase {
    private let area = CGRect(x: -30000, y: -30000, width: 1440, height: 900)
    private let tools: [HoverTool] = [.dropMode, .clipboard, .notes, .meetingRecord, .calendar, .tasks, .caseVault]

    func testSavedFreePositionDocksWithoutRewritingItUntilTheNextMove() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "sidekey.dynamicIsland.freePosition"
        defaults.set([0.5, 0.5], forKey: key)
        let center = NotificationCenter()
        let preferences = EdgeFanPreferences(defaults: defaults, center: center)
        let display = IslandScreenCache.shared.selectedDescriptor().visibleFrame
        let midpoint = CGPoint(x: display.midX, y: display.midY)
        XCTAssertEqual(preferences.edge, .nearest(to: midpoint, in: display))
        XCTAssertEqual(defaults.array(forKey: key) as? [Double], [0.5, 0.5])
        let next = EdgeAnchor(side: .top, fraction: 0.25)
        preferences.set(next)
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertEqual(EdgeFanPreferences(defaults: defaults, center: center).edge, next)
    }

    func testPreviousCoordinatesUseTheClosestEdgeOfTheSelectedDisplay() {
        for (x, y, side) in [(0.02, 0.5, IslandPosition.left), (0.98, 0.5, .right),
                              (0.5, 0.97, .top), (0.5, 0.03, .bottom)] {
            XCTAssertEqual(EdgeAnchor.legacyPlacement(x: x, y: y, in: area), EdgeAnchor(side: side, fraction: 0.5))
        }
        let middle = EdgeAnchor.legacyPlacement(x: 0.5, y: 0.5, in: area)
        XCTAssertTrue(middle.side.horizontal)
        XCTAssertEqual(middle.fraction, 0.5)
    }

    func testPreviewDragAndKeyboardStayOnThePerimeter() {
        let start = EdgeAnchor(side: .right, fraction: 0.5)
        let travel = CGSize(width: 196, height: 82)
        func moved(_ x: CGFloat, _ y: CGFloat) -> EdgeAnchor {
            start.draggedInPreview(by: CGSize(width: x, height: y), travel: travel)
        }
        XCTAssertEqual(moved(-8, 0), start)
        XCTAssertEqual(moved(-98, -6), EdgeAnchor(side: .top, fraction: 0.5))
        XCTAssertEqual(moved(-98, 6), EdgeAnchor(side: .bottom, fraction: 0.5))
        XCTAssertEqual(moved(-196, 0), EdgeAnchor(side: .left, fraction: 0.5))
        XCTAssertEqual(moved(-350, 100).previewPosition, .zero)
        XCTAssertEqual(moved(100, -240).previewPosition, CGPoint(x: 1, y: 1))
        XCTAssertEqual(start.nudged(toward: .left, step: 0.02), EdgeAnchor(side: .left, fraction: 0.5))
        XCTAssertEqual(start.nudged(toward: .top, step: 0.1), EdgeAnchor(side: .right, fraction: 0.6))
        let corner = EdgeAnchor(side: .right, fraction: 1)
        XCTAssertEqual(corner.nudged(toward: .top, step: 0.02), EdgeAnchor(side: .top, fraction: 1))
        XCTAssertEqual(corner.draggedInPreview(by: .zero, travel: travel), corner)
    }

    func testControlsAndInputStayOnScreenOnEverySide() {
        for area in [area, CGRect(x: -2000, y: 15, width: 640, height: 400), CGRect(x: -872.5, y: 110.5, width: 800, height: 510)] {
            let anchors = [IslandPosition.left, .right, .top, .bottom].flatMap { side in
                [0.0, 0.24, 0.5, 0.75, 1.0].map { EdgeAnchor(side: side, fraction: $0) }
            }
            for anchor in anchors {
                for selected in [[], tools, HoverTool.allCases] {
                    for search in [nil, EdgeFanSearch(savedOffset: 0)] {
                        let layout = EdgeFanLayout(anchor: anchor, slots: selected, in: area, search: search)
                        let frame = anchor.fanFrame(in: area, size: layout.size)
                        let label = "\(area.size) \(anchor) \(selected.count) search=\(search != nil)"
                        XCTAssertTrue(area.contains(frame), label)
                        let ring = anchor.inputLayout(in: area).ring
                        let localRing = layout.input.ring.offsetBy(dx: frame.minX, dy: frame.minY)
                        XCTAssertEqual(ring, localRing, label)
                        XCTAssertTrue(area.contains(anchor.inputLayout(in: area).composer), label)
                        for item in layout.buttons {
                            let r = layout.rect(item, open: true)
                            XCTAssertEqual(layout.target(at: CGPoint(x: r.midX, y: r.midY), open: true), item, label)
                        }
                    }
                }
            }
        }
    }

    func testStripAndExpandedRingFollowTheClosestEdgeWithoutActivatingOrReordering() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = EdgeFanPreferences(defaults: defaults, center: NotificationCenter())
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: tools)
        let initial = store.edgeTools
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        let panel = EdgeFanPanel(flow: flow, store: store, appState: AppState(), placement: preferences)
        defer { panel.hideFan(); panel.close() }
        var actions: [EdgeFanTarget] = []
        panel.onAction = { actions.append($0) }
        func send(_ type: NSEvent.EventType, at screen: CGPoint) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: panel.convertPoint(fromScreen: screen),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
        }
        let status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false)
        for expanded in [false, true] {
            preferences.set(.right, fraction: 0.55)
            let before = preferences.edge
            panel.present(anchor: before, visible: area, status: status)
            if expanded {
                panel.openFan(at: before.orbCenter(in: area))
                XCTAssertTrue(panel.isExpanded)
                XCTAssertNotNil(panel.currentSearch)
                XCTAssertEqual(panel.menuBounds, panel.convertToScreen(panel.currentLayout.menuBounds))
                let ring = panel.convertToScreen(panel.currentLayout.rect(.orb, open: true))
                // Former handle centres must pass clicks through to the app behind the fan.
                for inset: CGFloat in [7, 281] {
                    let point = CGPoint(x: panel.frame.maxX - inset, y: ring.midY + 52)
                    _ = panel.route(point)
                    XCTAssertTrue(panel.ignoresMouseEvents)
                }
            }
            func control(_ open: Bool) -> CGRect {
                panel.convertToScreen(panel.currentLayout.rect(.orb, open: open))
            }
            let source = control(expanded)
            let offset: CGFloat = expanded ? 0 : 9
            let down = CGPoint(x: source.midX, y: source.midY + offset)
            XCTAssertTrue(panel.route(down))
            try send(.leftMouseDown, at: down)
            let path: [(CGFloat, CGFloat, IslandPosition)] = [
                (660, 110, .right), (450, 65, .right), (85, 320, .top), (-80, 0, .top),
                (-600, 100, .left), (-630, -120, .left), (0, -360, .bottom)
            ]
            for (dx, dy, side) in path {
                let cursor = CGPoint(x: area.midX + dx, y: area.midY + dy + offset)
                try send(.leftMouseDragged, at: cursor)
                XCTAssertEqual(preferences.edge, before)
                XCTAssertFalse(panel.isExpanded)
                XCTAssertEqual(panel.currentAnchor.side, side)
                let light = control(false)
                if side.horizontal {
                    let y = side == .bottom ? area.minY + EdgeFanLayout.lightInset : area.maxY - EdgeFanLayout.lightInset
                    XCTAssertEqual(light.midX, cursor.x, accuracy: 0.5)
                    XCTAssertEqual(light.midY, y, accuracy: 0.5)
                } else {
                    let x = side == .left ? area.minX + EdgeFanLayout.lightInset : area.maxX - EdgeFanLayout.lightInset
                    XCTAssertEqual(light.midX, x, accuracy: 0.5)
                    XCTAssertEqual(light.midY, cursor.y - offset, accuracy: 0.5)
                }
            }
            let finish = CGPoint(x: area.midX - 80, y: area.midY - 130)
            try send(.leftMouseUp, at: finish)
            XCTAssertEqual(panel.currentAnchor.side, .bottom)
            XCTAssertEqual(control(false).midX, finish.x, accuracy: 0.5)
            XCTAssertEqual(control(false).midY, area.minY + EdgeFanLayout.lightInset, accuracy: 0.5)
            XCTAssertEqual(panel.currentAnchor, preferences.edge)
            XCTAssertEqual(EdgeFanPreferences(defaults: defaults, center: NotificationCenter()).edge, preferences.edge)
            let saved = preferences.edge
            try send(.leftMouseDown, at: CGPoint(x: control(false).midX, y: control(false).midY))
            try send(.leftMouseDragged, at: down)
            XCTAssertNotNil(panel.dragAnchor)
            let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
            panel.sendEvent(escape)
            try send(.leftMouseUp, at: down)
            XCTAssertNil(panel.dragAnchor)
            XCTAssertEqual(panel.currentAnchor, saved)
            XCTAssertEqual(preferences.edge, saved)
            XCTAssertTrue(actions.isEmpty)
            XCTAssertEqual(store.edgeTools, initial)
            panel.hideFan()
        }
    }
}
