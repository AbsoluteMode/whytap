import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgePositionTests: XCTestCase {
    private let area = CGRect(x: -30000, y: -30000, width: 1440, height: 900)
    private let tools: [HoverTool] = [.dropMode, .clipboard, .notes, .meetingRecord, .calendar, .tasks, .caseVault]

    func testPlacementIsLocalClampedAndOnlyCommitsWhenTheDragEnds() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = NotificationCenter()
        let preferences = EdgeFanPreferences(defaults: defaults, center: center)
        let first = preferences.edge
        XCTAssertNil(first.freePosition)
        let drag = EdgeGripDrag(start: .zero, anchor: first, area: area)
        XCTAssertEqual(drag.placement(at: CGPoint(x: -10000, y: 10000)).freePosition, EdgePanelPosition(x: 0, y: 1))
        XCTAssertEqual(drag.placement(at: CGPoint(x: 10000, y: -10000)).freePosition, EdgePanelPosition(x: 1, y: 0))
        XCTAssertEqual(preferences.edge, first)
        let next = drag.placement(at: CGPoint(x: -850, y: -74))
        preferences.set(next)
        XCTAssertEqual(EdgeFanPreferences(defaults: defaults, center: center).edge, next)
        preferences.set(.bottom, fraction: 0.25)
        XCTAssertEqual(EdgeFanPreferences(defaults: defaults, center: center).edge, EdgeAnchor(side: .bottom, fraction: 0.25))
        XCTAssertEqual(EdgePanelPosition.dropped(at: CGPoint(x: area.midX, y: area.midY), in: area).freePosition,
                       EdgePanelPosition(x: 0.5, y: 0.5))
        XCTAssertEqual(EdgePanelPosition.dropped(at: CGPoint(x: area.midX, y: area.minY), in: area),
                       EdgeAnchor(side: .bottom, fraction: 0.5))
    }

    func testBothGripsClearSearchAndButtonsOnOldAndFreePlacements() {
        for area in [area, CGRect(x: -2000, y: 15, width: 640, height: 400), CGRect(x: -872.5, y: 110.5, width: 800, height: 510)] {
            var anchors = [IslandPosition.left, .right, .top, .bottom].flatMap { side in
                [0.0, 0.5, 1.0].map { EdgeAnchor(side: side, fraction: $0) }
            }
            for x: CGFloat in [0, 0.24, 0.5, 0.75, 1] {
                for y: CGFloat in [0, 0.5, 1] {
                    anchors.append(EdgePanelPosition(x: x, y: y).anchor)
                }
            }
            for anchor in anchors {
                for selected in [[], tools, HoverTool.allCases] {
                    for search in [nil, EdgeFanSearch(savedOffset: 0)] {
                        let layout = EdgeFanLayout(anchor: anchor, slots: selected, in: area, search: search)
                        let frame = anchor.fanFrame(in: area, size: layout.size)
                        let label = "\(area.size) \(anchor) \(selected.count) search=\(search != nil)"
                        XCTAssertTrue(area.contains(frame), label)
                        XCTAssertEqual(layout.gripRects.count, 2, label)
                        for grip in layout.gripRects {
                            let point = CGPoint(x: grip.midX, y: grip.midY)
                            XCTAssertNil(layout.target(at: point, open: true), label)
                            XCTAssertTrue(area.contains(grip.offsetBy(dx: frame.minX, dy: frame.minY)), label)
                        }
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

    func testPanelMovesByEitherGripWithoutActivatingOrReorderingAndEscapeCancels() throws {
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
        for (index, delta) in [CGPoint(x: -840, y: -80), CGPoint(x: 540, y: 185), CGPoint(x: -300, y: -100)].enumerated() {
            let before = preferences.edge
            panel.present(anchor: before, visible: area, status: status)
            panel.openFan(at: before.orbCenter(in: area))
            XCTAssertTrue(panel.isExpanded)
            XCTAssertNotNil(panel.currentSearch)
            let grip = try XCTUnwrap(index == 1 ? panel.currentLayout.gripRects.last : panel.currentLayout.gripRects.first)
            let point = panel.convertPoint(toScreen: CGPoint(x: grip.midX, y: grip.midY))
            let finish = CGPoint(x: point.x + delta.x, y: point.y + delta.y)
            XCTAssertTrue(panel.route(point))
            XCTAssertFalse(panel.ignoresMouseEvents)
            try send(.leftMouseDown, at: point)
            try send(.leftMouseDragged, at: finish)
            XCTAssertEqual(preferences.edge, before)
            XCTAssertNotEqual(panel.currentAnchor, before)
            XCTAssertTrue(panel.isExpanded)
            let grabbed = panel.currentLayout.gripRects[index == 1 ? 1 : 0]
            let movedGrip = panel.convertPoint(toScreen: CGPoint(x: grabbed.midX, y: grabbed.midY))
            XCTAssertEqual(movedGrip.x, finish.x, accuracy: 1, "The grip must stay under the mouse after mirroring")
            XCTAssertEqual(movedGrip.y, finish.y, accuracy: 1)
            let preview = panel.currentAnchor
            if index == 2 {
                let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\u{1B}",
                    charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
                panel.sendEvent(escape)
            }
            try send(.leftMouseUp, at: finish)
            XCTAssertEqual(preferences.edge, index == 2 ? before : preview)
            XCTAssertEqual(panel.currentAnchor, preferences.edge)
            XCTAssertTrue(actions.isEmpty)
            XCTAssertEqual(store.edgeTools, initial)
            panel.hideFan()
        }
    }
}
