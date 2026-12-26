import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeDragScrollTests: XCTestCase {
    private let tools: [HoverTool] = [.notes, .clipboard, .monitor, .inputLang, .help, .tasks, .dropMode]
    private let area = CGRect(x: -30000, y: -30000, width: 1440, height: 900)

    func testScrollBandsFollowTheEndSlotsAndIgnoreUnrelatedControls() throws {
        for side in [IslandPosition.right, .left] {
            for size in [area.size, CGSize(width: 336, height: 600), CGSize(width: 800, height: 245)] {
                let frame = CGRect(origin: area.origin, size: size)
                let layout = EdgeFanLayout(anchor: EdgeAnchor(side: side, fraction: 0.5), slots: tools,
                                           in: frame, offset: 1, search: EdgeFanSearch(savedOffset: 1))
                let source = layout.tools[2]
                let r = layout.rect(.tool(source), open: true)
                let start = CGPoint(x: r.midX, y: r.midY)
                var lift = EdgeToolDrag(source: source, start: start, cursor: start, pickup: layout)
                for step in [-1, 1] {
                    let end = step == 1 ? layout.tools[4] : layout.tools[0]
                    let slot = layout.rect(.tool(end), open: true)
                    lift.move(to: CGPoint(x: slot.midX, y: slot.midY + CGFloat(step) * 7), in: layout)
                    let slow = try XCTUnwrap(lift.edge)
                    lift.move(to: CGPoint(x: slot.midX, y: slot.midY - CGFloat(step) * 14), in: layout)
                    let fast = try XCTUnwrap(lift.edge)
                    XCTAssertEqual(lift.destination, end)
                    XCTAssertEqual(fast.step, step)
                    XCTAssertLessThan(fast.interval, slow.interval)
                    XCTAssertGreaterThanOrEqual(fast.interval, .milliseconds(230))
                    XCTAssertLessThan(slow.interval, .milliseconds(500))
                    if layout.singleColumn {
                        let edgeX = side == .left ? 0 : layout.size.width
                        for point in [CGPoint(x: edgeX, y: slot.midY),
                                      CGPoint(x: slot.midX, y: slot.midY - CGFloat(step) * 23),
                                      CGPoint(x: edgeX, y: slot.midY - CGFloat(step) * 23)] {
                            lift.move(to: point, in: layout)
                            XCTAssertEqual(lift.edge?.step, step)
                            XCTAssertEqual(lift.destination, end)
                        }
                    }
                    for target in [EdgeFanTarget.add, .orb, .search, .tool(source)] {
                        let other = layout.rect(target, open: true)
                        lift.move(to: CGPoint(x: other.midX, y: other.midY), in: layout)
                        XCTAssertNil(lift.edge)
                        XCTAssertNil(lift.destination)
                    }
                    lift.move(to: CGPoint(x: -1, y: slot.midY), in: layout)
                    XCTAssertNil(lift.edge)
                    XCTAssertNil(lift.destination)
                }
            }
        }
    }

    func testLongListScrollsPastSearchAndAddWithoutTurningThemIntoDropTargets() throws {
        let saved = tools + [.meetingRecord, .outputLang, .hotkeys, .brightness, .caseVault, .vocab, .filler]
        for side in [IslandPosition.left, .right] {
            for fraction: CGFloat in [0, 0.47, 1] {
                for step in [-1, 1] {
                    let anchor = EdgeAnchor(side: side, fraction: fraction)
                    func page(_ offset: Int) -> EdgeFanLayout {
                        EdgeFanLayout(anchor: anchor, slots: saved, in: area, offset: offset,
                                      search: EdgeFanSearch(savedOffset: offset))
                    }
                    let pickup = page(step < 0 ? saved.count - EdgeFanWindow.limit : 0)
                    let source = step < 0 ? saved.last! : saved.first!
                    let card = pickup.rect(.tool(source), open: true)
                    let start = CGPoint(x: card.midX, y: card.midY)
                    let y: CGFloat = step < 0 ? pickup.size.height : 0
                    let limit = CGPoint(x: start.x, y: y)
                    let button = pickup.rect(step < 0 ? .search : .add, open: true)
                    let control = CGPoint(x: button.midX, y: button.midY)
                    for pointer in [control, limit, CGPoint(x: start.x, y: y - CGFloat(step) * 20)] {
                        var lift = EdgeToolDrag(source: source, start: start, cursor: start, pickup: pickup)
                        lift.move(to: pointer, in: pickup, preview: true)
                        var cancelled = lift
                        cancelled.move(to: pointer, in: pickup)
                        XCTAssertNil(cancelled.destination, "A quick release past the end row cancels")
                        for distance in 0...pickup.window.maxOffset {
                            let current = page(pickup.window.offset + step * distance)
                            lift.move(to: pointer, in: current, preview: true)
                            XCTAssertEqual(lift.edge?.step, step)
                            XCTAssertEqual(lift.destination, step < 0 ? current.tools.first : current.tools.last)
                            XCTAssertFalse(lift.frame(in: current, magnified: true).intersects(button))
                        }
                        let end = page(step < 0 ? 0 : pickup.window.maxOffset)
                        lift.move(to: pointer, in: end)
                        if pointer == limit {
                            let target = try XCTUnwrap(lift.destination)
                            let rest = saved.filter { $0 != source }
                            XCTAssertEqual(end.window.moving(source, to: target),
                                           step < 0 ? [source] + rest : rest + [source])
                        } else {
                            XCTAssertNil(lift.destination, "Releasing outside or on Search/Add cancels")
                        }
                    }
                }
            }
        }
    }

    func testDragLaneStopsAfterOneCardOfOvershootAndOnSidewaysExit() {
        for side in [IslandPosition.right, .left] {
            let layout = EdgeFanLayout(anchor: EdgeAnchor(side: side, fraction: 0.5), slots: tools,
                                       in: area, offset: 2, search: EdgeFanSearch(savedOffset: 2))
            let card = layout.rect(.tool(.dropMode), open: true)
            let start = CGPoint(x: card.midX, y: card.midY)
            var lift = EdgeToolDrag(source: .dropMode, start: start, cursor: start, pickup: layout)
            let top = layout.size.height + EdgeFanLayout.buttonHeight
            for exit in [CGPoint(x: start.x, y: top + 1),
                         CGPoint(x: side == .left ? layout.size.width : 0, y: layout.size.height),
                         CGPoint(x: start.x, y: layout.size.height / 2)] {
                lift.move(to: CGPoint(x: start.x, y: top), in: layout, preview: true)
                XCTAssertEqual(lift.edge?.step, -1)
                lift.move(to: exit, in: layout, preview: true)
                XCTAssertNil(lift.edge)
            }
        }
    }

    /// Drive the offscreen AppKit panel once per pointer movement. The long
    /// stretches of this drag deliberately deliver no events at all.
    func testOneGrabTraversesBothEndsAndStopsInTheMiddle() async throws {
        for side in [IslandPosition.right, .left] {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = HoverLayoutStore(defaults: defaults)
            store.replaceEditableSlots(with: tools + [.meetingRecord])
            store.removeEdgeTool(.settings)
            let saved = store.edgeTools
            let state = AppState()
            state.updateMeetingRecordingState(audioLevel: 0, duration: 7, paused: false)
            let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                            agentProviderBrand: { nil })
            let panel = EdgeFanPanel(flow: flow, store: store, appState: state)
            defer { panel.hideFan(); panel.close() }
            let anchor = EdgeAnchor(side: side, fraction: 0.5)
            let visible = side == .left ? CGRect(origin: area.origin, size: CGSize(width: 336, height: 600)) : area
            panel.present(anchor: anchor, visible: visible, status: .init(permitsHover: true, recording: true, dimmed: false))
            panel.openFan(at: anchor.orbCenter(in: visible))
            let model = try XCTUnwrap(panel.contentView as? NSHostingView<EdgeFanView>).rootView.model
            panel.onAction = { _ in XCTFail("Dragging should never run a command") }
            model.scroll(2)
            let initial = panel.currentLayout
            XCTAssertEqual(initial.window.offset, 2)
            let r = initial.rect(.tool(.dropMode), open: true)
            let first = initial.rect(.tool(initial.tools[0]), open: true)
            let last = CGPoint(x: r.midX, y: r.midY)
            let top = CGPoint(x: first.midX, y: first.maxY - 3)
            let bottom = CGPoint(x: last.x, y: r.minY + 3)
            let center = CGPoint(x: last.x, y: (r.midY + first.midY) / 2)
            func send(_ type: NSEvent.EventType, _ p: CGPoint) throws {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                panel.sendEvent(event)
            }
            func reach(_ goal: Int) async throws {
                let deadline = ContinuousClock.now.advanced(by: .seconds(2))
                while panel.currentLayout.window.offset != goal, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(15))
                }
                XCTAssertEqual(panel.currentLayout.window.offset, goal)
                let lift = try XCTUnwrap(model.lift)
                XCTAssertEqual(model.visibleButtons.filter { $0 == .tool(.dropMode) }.count, 1)
                let held = lift.frame(in: model.displayed, magnified: true)
                XCTAssertTrue(CGRect(origin: .zero, size: initial.size).contains(held))
                XCTAssertFalse(held.intersects(model.displayed.rect(.add, open: true)))
                XCTAssertEqual(store.edgeTools, saved)
            }
            try send(.leftMouseDown, last)
            try send(.leftMouseDragged, top)
            XCTAssertEqual(panel.currentLayout.window.offset, 2)
            try await reach(1)
            try send(.leftMouseDragged, center)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(panel.currentLayout.window.offset, 1)
            try send(.leftMouseDragged, top)
            try await reach(0)
            XCTAssertEqual(model.displayed.tools.first, .dropMode)
            try send(.leftMouseDragged, bottom)
            try await reach(2)
            XCTAssertEqual(model.displayed.tools.last, .dropMode)
            try send(.leftMouseDragged, top)
            try await reach(1)
            model.searchCommand(.cancel)
            try send(.leftMouseUp, top)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertNil(model.lift)
            XCTAssertEqual(panel.currentLayout.window.offset, 2)
            XCTAssertEqual(store.edgeTools, saved)
            // A stationary pointer just beyond Search must keep scrolling.
            // Repeated moves on the other side must not reset the dwell timer.
            // Exercise both sides of the ordinary hover boundary. The
            // panel can close after committing a drop in its outer margin.
            let edgeY = side == .left ? initial.size.height - 1 : initial.menuBounds.maxY - 1
            let edge = CGPoint(x: last.x, y: edgeY)
            try send(.leftMouseDown, last)
            try send(.leftMouseDragged, edge)
            if side == .left {
                let deadline = ContinuousClock.now.advanced(by: .seconds(2))
                while panel.currentLayout.window.offset != 0 && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(16))
                    try send(.leftMouseDragged, edge)
                }
                XCTAssertEqual(panel.currentLayout.window.offset, 0)
            }
            try await reach(0)
            XCTAssertEqual(panel.currentLayout.labels, initial.labels)
            try send(.leftMouseUp, edge)
            XCTAssertNil(model.lift)
            XCTAssertEqual(HoverLayoutStore(defaults: defaults).edgeTools, [.dropMode] + saved.filter { $0 != .dropMode })
            XCTAssertEqual(panel.isExpanded, initial.menuBounds.contains(edge))
            if !panel.isExpanded {
                // Outside search only the pinned commands have labels.
                XCTAssertEqual(panel.currentLayout.labels, initial.labels.filter { initial.window.savedTools.contains($0.key) })
                panel.openFan(at: anchor.orbCenter(in: visible))
            }
            XCTAssertEqual(panel.currentLayout.tools.first, .dropMode)
            XCTAssertEqual(panel.currentLayout.labels, initial.labels)
            XCTAssertEqual(store.slots, saved + [.settings])
        }
    }

    /// A diagonal drag from Drop can put the pointer beside a narrow
    /// command or just beyond it while the lifted card still covers it.
    func testDropAtDisplayEdgeCrossesTheWholeListWithoutAnotherDragEvent() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: [.dropMode, .clipboard, .notes, .meetingRecord, .calendar,
                                         .monitor, .help, .brightness, .tasks, .inputLang])
        store.removeEdgeTool(.settings)
        let saved = store.edgeTools
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        let panel = EdgeFanPanel(flow: flow, store: store, appState: AppState())
        defer { panel.hideFan(); panel.close() }
        panel.onAction = { _ in XCTFail("Dragging must not run a command") }
        let anchor = EdgeAnchor(side: .right, fraction: 0.6)
        panel.present(anchor: anchor, visible: area, status: .init(permitsHover: true, recording: false, dimmed: false))
        let frame = panel.frame
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(panel))
        panel.setFrame(frame, display: false)
        panel.openFan(at: anchor.orbCenter(in: area))
        let model = try XCTUnwrap(panel.contentView as? NSHostingView<EdgeFanView>).rootView.model
        let initial = panel.currentLayout
        let first = initial.rect(.tool(.dropMode), open: true)
        let last = initial.rect(.tool(.calendar), open: true)
        let x = initial.size.width - 6
        let bottom = CGPoint(x: x, y: last.minY - 7)
        let top = CGPoint(x: x, y: first.maxY + 7)
        func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            _ = panel.route(panel.convertPoint(toScreen: point))
            // The outside-click monitor reads the physical mouse. Deliver the
            // initial press to the panel, then all drag and release events via AppKit.
            if type == .leftMouseDown { panel.sendEvent(event) } else { NSApp.sendEvent(event) }
        }
        try send(.leftMouseDown, CGPoint(x: first.maxX - 26, y: first.midY - 4))
        let ring = initial.rect(.orb, open: true)
        let crossing = CGPoint(x: ring.midX, y: ring.midY)
        try send(.leftMouseDragged, crossing)
        XCTAssertEqual(model.displayed.tools[2], .dropMode)
        try send(.leftMouseUp, crossing)
        XCTAssertEqual(store.edgeTools, saved)
        try send(.leftMouseDown, CGPoint(x: first.maxX - 26, y: first.midY - 4))
        for (point, step) in [(bottom, 1), (top, -1)] {
            try send(.leftMouseDragged, point)
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            for _ in 0..<initial.window.maxOffset {
                let prior = panel.currentLayout.window.offset
                while panel.currentLayout.window.offset == prior && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertEqual(panel.currentLayout.window.offset, prior + step)
                let held = try XCTUnwrap(model.lift).frame(in: model.displayed, magnified: true)
                XCTAssertFalse(held.intersects(initial.rect(.add, open: true)))
                XCTAssertFalse(held.intersects(initial.rect(.search, open: true)))
                XCTAssertEqual(store.edgeTools, saved)
            }
            XCTAssertEqual(step > 0 ? model.displayed.tools.last : model.displayed.tools.first, .dropMode)
        }
        try send(.leftMouseUp, top)
        XCTAssertNil(model.lift)
        XCTAssertEqual(store.edgeTools, saved)
    }
}
