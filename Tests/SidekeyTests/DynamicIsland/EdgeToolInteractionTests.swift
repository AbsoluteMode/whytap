import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class EdgeToolInteractionTests: XCTestCase {
    private let tools: [HoverTool] = [.clipboard, .notes, .inputLang, .tasks, .monitor, .dropMode, .hotkeys, .help]
    private let screen = CGRect(x: -30000, y: -30000, width: 1440, height: 900)

    func testScrollCoversEveryCommandAndKeepsStopAndThePlusReachable() {
        for side in [IslandPosition.top, .right, .bottom, .left] {
            for recording in [false, true] {
                for selection in [tools, [.meetingRecord] + tools, tools + [.meetingRecord], []] {
                    let anchor = EdgeAnchor(side: side, fraction: 0.94)
                    let first = EdgeFanLayout(anchor: anchor, slots: selection, recording: recording, in: screen, offset: -3)
                    XCTAssertEqual(first.window.offset, 0)
                    var seen = Set<HoverTool>()
                    for step in 0...(first.window.maxOffset + 1) {
                        let layout = EdgeFanLayout(anchor: anchor, slots: selection, recording: recording, in: screen, offset: step)
                        XCTAssertEqual(layout.size, first.size)
                        XCTAssertEqual(layout.menuBounds, first.menuBounds)
                        XCTAssertEqual(layout.mirrored, first.mirrored)
                        XCTAssertEqual(layout.window.offset, min(step, first.window.maxOffset))
                        XCTAssertLessThanOrEqual(layout.tools.count, 5)
                        XCTAssertEqual(layout.buttons.last, .add)
                        if recording { XCTAssertTrue(layout.tools.contains(.meetingRecord)) }
                        for tool in selection where !layout.tools.contains(tool) {
                            XCTAssertEqual(layout.rect(.tool(tool), open: true), .zero)
                        }
                        seen.formUnion(layout.tools)
                    }
                    XCTAssertEqual(seen, Set(recording ? selection + [.meetingRecord] : selection))
                }
            }
        }
    }

    func testWheelAndTrackpadHavePredictableBoundaries() {
        var scroll = EdgeFanScroll()
        func step(_ x: CGFloat, _ y: CGFloat, precise: Bool = true, mirrored: Bool = false,
                  began: Bool = false, time: TimeInterval = 2) -> Int {
            scroll.steps(x: x, y: y, precise: precise, mirrored: mirrored, began: began, timestamp: time)
        }
        XCTAssertEqual(step(0, -8, precise: false), 1)
        XCTAssertEqual(step(0, 1, precise: false), -1)
        XCTAssertEqual(step(0, -19), 0)
        XCTAssertEqual(step(0, -15), 1)
        XCTAssertEqual(step(34, 3), -1)
        XCTAssertEqual(step(34, 3, mirrored: true), 1)
        XCTAssertEqual(step(0, -22), 0)
        XCTAssertEqual(step(0, -14, began: true), 0)
        XCTAssertEqual(step(0, -24, time: 3), 0)
        XCTAssertEqual(step(0, 20, time: 3), 0)
        XCTAssertEqual(step(0, 14, time: 3), -1)
    }

    func testRemovingAndSwappingAfterScrollPersistByIdentityAndLeaveToolboxAlone() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: tools)
        let toolbox = store.slots
        let window = EdgeFanWindow(selection: store.edgeTools, recording: false, offset: 3)
        XCTAssertTrue(store.swapEdgeTools(window.tools[0], window.tools[4]))
        XCTAssertTrue(store.removeEdgeTool(.monitor))
        XCTAssertFalse(store.removeEdgeTool(.monitor))
        XCTAssertFalse(store.swapEdgeTools(.monitor, .clipboard))
        XCTAssertFalse(store.swapEdgeTools(.clipboard, .clipboard))
        var expected = toolbox
        expected.swapAt(3, 7)
        expected.removeAll { $0 == .monitor }
        let reopened = HoverLayoutStore(defaults: defaults)
        XCTAssertEqual(reopened.edgeTools, expected)
        XCTAssertEqual(reopened.slots, toolbox)
    }

    func testMovingStraightUpOrDownReachesShorterCommandsAlongTheCurve() {
        let saved: [HoverTool] = [.dropMode, .clipboard, .notes, .calendar, .meetingRecord,
                                  .caseVault, .brightness, .filler, .help, .tasks]
        for side in [IslandPosition.right, .left] {
            for fraction in [0.0, 0.77, 1.0] {
                for offset in [0, 5] {
                    let layout = EdgeFanLayout(anchor: EdgeAnchor(side: side, fraction: fraction),
                        slots: saved, in: screen, mode: .smart, offset: offset)
                    for tool in layout.tools {
                        let source = layout.rect(.tool(tool), open: true)
                        let origin = CGPoint(x: source.midX, y: source.midY)
                        var drag = EdgeToolDrag(source: tool, start: origin, cursor: origin, pickup: layout)
                        for other in layout.tools where other != tool {
                            let row = layout.rect(.tool(other), open: true)
                            drag.move(to: CGPoint(x: origin.x, y: row.midY), in: layout)
                            XCTAssertEqual(drag.destination, other, "\(side) \(fraction) \(tool) to \(other)")
                            let moved = source.offsetBy(dx: drag.translation.width, dy: -drag.translation.height)
                            XCTAssertEqual(moved.midY, row.midY, accuracy: 0.1)
                            XCTAssertTrue(moved.insetBy(dx: -0.5, dy: -0.5).contains(drag.cursor))
                            if side == .right { XCTAssertLessThanOrEqual(abs(moved.maxX - row.maxX), abs(source.maxX - row.maxX) + 1) }
                            else { XCTAssertLessThanOrEqual(abs(moved.minX - row.minX), abs(source.minX - row.minX) + 1) }
                            drag.move(to: CGPoint(x: layout.size.width / 2, y: row.midY), in: layout)
                            XCTAssertNil(drag.destination, "Leaving the column cancels the drop")
                        }
                        drag.move(to: origin, in: layout)
                        XCTAssertNil(drag.destination)
                        drag.move(to: CGPoint(x: origin.x, y: layout.rect(.add, open: true).midY), in: layout)
                        XCTAssertNil(drag.destination)
                    }
                }
            }
        }
    }

    func testScrollKeepsOneLiftedCardAndProtectsStopAndTheAddButton() {
        let anchor = EdgeAnchor(side: .right, fraction: 0.77)
        let saved: [HoverTool] = [.notes, .clipboard, .calendar, .monitor, .meetingRecord, .tasks, .help]
        let first = EdgeFanLayout(anchor: anchor, slots: saved, recording: true, in: screen)
        let last = EdgeFanLayout(anchor: anchor, slots: saved, recording: true, in: screen, offset: 2)
        let model = EdgeFanModel()
        model.layout = first
        let card = first.rect(.tool(.notes), open: true)
        let grip = CGPoint(x: card.midX, y: card.midY)
        var drag = EdgeToolDrag(source: .notes, start: grip, cursor: grip, pickup: first)
        model.lift = drag
        XCTAssertEqual(model.visibleButtons, first.buttons)
        model.layout = last
        XCTAssertFalse(last.tools.contains(.notes))
        XCTAssertEqual(model.visibleButtons.filter { $0 == .tool(.notes) }.count, 1)
        XCTAssertEqual(model.displayLayout(for: .tool(.notes)).rect(.tool(.notes), open: true), card)
        for target in [EdgeFanTarget.tool(.meetingRecord), .add] {
            let frame = last.rect(target, open: true)
            drag.move(to: CGPoint(x: frame.midX, y: frame.midY), in: last)
            XCTAssertNil(drag.destination)
        }
        let help = last.rect(.tool(.help), open: true)
        drag.move(to: CGPoint(x: help.midX, y: help.midY), in: last)
        XCTAssertEqual(drag.destination, .help)
        model.lift = nil
        XCTAssertEqual(model.visibleButtons, last.buttons)
    }

    /// Events go straight to an offscreen panel. Never post events to the OS
    /// or use the real owner's shortcuts, mouse, menu tracking or clipboard.
    func testPanelDistinguishesClickHoldDragCancelAndMenu() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: tools)
        let original = store.slots
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        let panel = EdgeFanPanel(flow: flow, store: store)
        defer { panel.hideFan(); panel.close() }
        var actions: [EdgeFanTarget] = []
        panel.onAction = { actions.append($0) }
        let status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false)
        func open(_ side: IslandPosition) {
            let anchor = EdgeAnchor(side: side, fraction: 0.91)
            panel.present(anchor: anchor, visible: screen, status: status)
            panel.openFan(at: anchor.orbCenter(in: screen))
            XCTAssertTrue(panel.isExpanded)
        }
        func center(_ tool: HoverTool) -> CGPoint {
            let rect = panel.currentLayout.rect(.tool(tool), open: true)
            XCTAssertFalse(rect.isEmpty)
            return CGPoint(x: rect.midX, y: rect.midY)
        }
        func send(_ type: NSEvent.EventType, _ point: CGPoint, flags: NSEvent.ModifierFlags = [], after: TimeInterval = 0) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime + after, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
        }
        func wheel(_ lines: Int32, over point: CGPoint) throws {
            let scroll = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line,
                                             wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0))
            // A standalone CGEvent has no window. Place its unflipped
            // location in the coordinates consumed by this offscreen panel.
            scroll.location = CGPoint(x: point.x, y: try XCTUnwrap(NSScreen.screens.first).frame.maxY - point.y)
            let event = try XCTUnwrap(NSEvent(cgEvent: scroll))
            XCTAssertEqual(event.locationInWindow.x, point.x, accuracy: 1)
            XCTAssertEqual(event.locationInWindow.y, point.y, accuracy: 1)
            panel.sendEvent(event)
        }
        for side in [IslandPosition.left, .right, .bottom, .top] {
            open(side)
            let point = center(.notes)
            let frame = panel.frame
            for offset in 1...3 {
                try wheel(-1, over: point)
                XCTAssertEqual(panel.currentLayout.window.offset, offset)
                XCTAssertTrue(panel.isExpanded)
                XCTAssertEqual(panel.frame, frame)
            }
            XCTAssertEqual(panel.currentLayout.tools, Array(tools.suffix(5)))
            try wheel(1, over: point)
            XCTAssertEqual(panel.currentLayout.window.offset, 2)
            XCTAssertTrue(actions.isEmpty)
            panel.hideFan()
        }
        open(.top)
        XCTAssertEqual(panel.currentLayout.window.offset, 0)
        try send(.leftMouseDown, center(.notes))
        try send(.leftMouseUp, center(.notes))
        XCTAssertEqual(actions, [.tool(.notes)])
        actions.removeAll()

        for side in [IslandPosition.top, .bottom, .right, .left] {
            open(side)
            let first = center(.notes)
            let second = center(.inputLang)
            let before = store.edgeTools
            try send(.leftMouseDown, first)
            try await Task.sleep(for: .milliseconds(310))
            try send(.leftMouseDragged, second)
            XCTAssertEqual(store.edgeTools, before)
            try send(.leftMouseUp, second)
            XCTAssertEqual(store.edgeTools[1], before[2])
            XCTAssertEqual(store.edgeTools[2], before[1])
            XCTAssertEqual(store.slots, original)
            XCTAssertTrue(actions.isEmpty)

            let item = center(.notes)
            let order = store.edgeTools
            try send(.leftMouseDown, item)
            // No run-loop turn between down and up, as on a busy main thread.
            try send(.leftMouseUp, item, after: 0.31)
            XCTAssertTrue(actions.isEmpty, "A long press is never an activation")
            try send(.leftMouseDown, item)
            try await Task.sleep(for: .milliseconds(310))
            try send(.leftMouseDragged, .zero)
            try send(.leftMouseUp, .zero)
            XCTAssertEqual(store.edgeTools, order)
            XCTAssertTrue(actions.isEmpty)
        }

        // Pick up immediately on movement, even before the stationary hold timer.
        // On the second window the same visible rows map to different saved tools.
        for side in [IslandPosition.right, .left, .top, .bottom] {
            open(side)
            try wheel(-1, over: center(.monitor))
            try wheel(-1, over: center(.monitor))
            XCTAssertEqual(panel.currentLayout.window.offset, 2)
            let before = store.edgeTools
            let a = center(before[2])
            let b = center(before[6])
            try send(.leftMouseDown, a)
            try send(.leftMouseDragged, b, after: 0.04)
            XCTAssertEqual(store.edgeTools, before)
            try send(.leftMouseUp, b, after: 0.08)
            var swapped = before
            swapped.swapAt(2, 6)
            XCTAssertEqual(store.edgeTools, swapped, "\(side) quick drag")
            XCTAssertEqual(HoverLayoutStore(defaults: defaults).edgeTools, swapped)
            XCTAssertEqual(panel.currentLayout.window.offset, 2)
            XCTAssertEqual(panel.currentAnchor.side, side)
            XCTAssertTrue(actions.isEmpty)
            panel.hideFan()
        }

        // Keep the lifted card under the pointer when the wheel scrolls
        // its original slot away. Save only on release over a valid tool.
        for side in [IslandPosition.right, .left, .top, .bottom] {
            open(side)
            let before = store.edgeTools
            let a = center(before[0])
            let near = center(before[1])
            try send(.leftMouseDown, a)
            try send(.leftMouseDragged, near, after: 0.05)
            for _ in 0..<3 { try wheel(-1, over: near) }
            XCTAssertEqual(panel.currentLayout.window.offset, 3)
            XCTAssertFalse(panel.currentLayout.tools.contains(before[0]))
            XCTAssertEqual(store.edgeTools, before)
            let b = center(before[7])
            try send(.leftMouseDragged, b, after: 0.35)
            try send(.leftMouseUp, b, after: 0.4)
            var swapped = before
            swapped.swapAt(0, 7)
            XCTAssertEqual(store.edgeTools, swapped, "\(side) scroll during drag")
            XCTAssertEqual(HoverLayoutStore(defaults: defaults).edgeTools, swapped)
            XCTAssertEqual(store.slots, original)
            XCTAssertTrue(actions.isEmpty)
            panel.hideFan()
        }

        open(.left)
        XCTAssertEqual(store.edgeTools, original)
        XCTAssertTrue(actions.isEmpty)

        var selected = 1
        panel.showMenu = { menu, _, _ in
            XCTAssertEqual(menu.items.map(\.title), ["Set Hotkey", "Remove from Edge"])
            menu.performActionForItem(at: selected)
            XCTAssertTrue(actions.isEmpty, "The menu owns the keyboard until it closes")
        }
        try send(.rightMouseDown, center(.notes))
        XCTAssertEqual(store.edgeTools, original.filter { $0 != .notes })
        XCTAssertEqual(store.slots, original)
        selected = 0
        open(.right)
        try wheel(-1, over: center(.monitor))
        try wheel(-1, over: center(.monitor))
        // The menu action dismisses the fan and resets its page on mouse-down.
        let help = center(.help)
        try send(.leftMouseDown, help, flags: .control)
        try send(.leftMouseUp, help)
        XCTAssertEqual(actions, [.hotkey(.help)])
        XCTAssertEqual(store.slots, original)
    }
}
