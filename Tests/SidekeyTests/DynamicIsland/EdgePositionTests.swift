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
        let start = EdgePanelPosition(first)
        let travel = CGSize(width: 196, height: 82)
        XCTAssertEqual(start.moved(by: CGSize(width: -300, height: 100), travel: travel), EdgePanelPosition(x: 0, y: 1))
        XCTAssertEqual(start.moved(by: CGSize(width: 300, height: -100), travel: travel), EdgePanelPosition(x: 1, y: 0))
        XCTAssertEqual(preferences.edge, first)
        let next = start.moved(by: CGSize(width: -132, height: -12), travel: travel).anchor
        preferences.set(next)
        XCTAssertEqual(EdgeFanPreferences(defaults: defaults, center: center).edge, next)
        preferences.set(.bottom, fraction: 0.25)
        XCTAssertEqual(EdgeFanPreferences(defaults: defaults, center: center).edge, EdgeAnchor(side: .bottom, fraction: 0.25))
        XCTAssertEqual(EdgePanelPosition.dropped(at: CGPoint(x: area.midX, y: area.midY), in: area).freePosition,
                       EdgePanelPosition(x: 0.5, y: 0.5))
        XCTAssertEqual(EdgePanelPosition.dropped(at: CGPoint(x: area.midX, y: area.minY), in: area),
                       EdgeAnchor(side: .bottom, fraction: 0.5))
    }

    func testMirroringKeepsTheStripAndActiveRingsOnThePointer() {
        for area in [area, CGRect(x: -900, y: 150, width: 640, height: 400)] {
            for dx: CGFloat in [-90, -1, 0, 1, 90] {
                let cursor = CGPoint(x: area.midX + dx, y: area.midY + 53)
                for inset in [EdgeFanLayout.lightInset, EdgeInputLayout.diameter / 2,
                              EdgeInputLayout.margin + EdgeInputLayout.diameter / 2] {
                    let anchor = EdgePanelPosition.dropped(at: cursor, in: area, inset: inset)
                    let boundary = anchor.orbCenter(in: area)
                    XCTAssertEqual(boundary.x + (anchor.side == .left ? inset : -inset), cursor.x, accuracy: 0.5)
                    XCTAssertEqual(boundary.y, cursor.y, accuracy: 0.5)
                }
            }
            for edge in [IslandPosition.left, .right, .bottom, .top] {
                let anchor = EdgeAnchor(side: edge, fraction: 0.5)
                XCTAssertEqual(EdgePanelPosition.dropped(at: anchor.orbCenter(in: area), in: area), anchor)
            }
        }
    }

    func testControlsAndInputStayOnScreenOnOldAndFreePlacements() {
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

    func testStripAndExpandedRingFollowThePointerWithoutActivatingOrReordering() throws {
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
            for dx: CGFloat in [300, 2, 1, 0, -1, -2, -240, 100] {
                let cursor = CGPoint(x: area.midX + dx, y: area.midY + dx / 4)
                try send(.leftMouseDragged, at: cursor)
                XCTAssertEqual(preferences.edge, before)
                XCTAssertFalse(panel.isExpanded)
                XCTAssertEqual(control(false).midX, cursor.x, accuracy: 0.5)
                XCTAssertEqual(control(false).midY, cursor.y - offset, accuracy: 0.5)
            }
            let finish = CGPoint(x: area.midX - 80, y: area.midY - 130)
            try send(.leftMouseUp, at: finish)
            XCTAssertEqual(control(false).midX, finish.x, accuracy: 0.5)
            XCTAssertEqual(control(false).midY, finish.y - offset, accuracy: 0.5)
            XCTAssertEqual(panel.currentAnchor, preferences.edge)
            XCTAssertEqual(EdgeFanPreferences(defaults: defaults, center: NotificationCenter()).edge, preferences.edge)
            let saved = preferences.edge
            try send(.leftMouseDown, at: finish)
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
