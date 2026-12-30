import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class TodoPanelResizeTests: XCTestCase {
    private let desktop = CGRect(x: -22000, y: -22000, width: 1400, height: 1000)
    private let start = CGRect(x: -21700, y: -21600, width: 400, height: 320)
    private typealias Handle = TodoResizeHandle

    private func send(_ type: NSEvent.EventType, at screenPoint: CGPoint, to panel: TodoFloatingPanel) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: panel.convertPoint(fromScreen: screenPoint),
            modifierFlags: [], timestamp: 1, windowNumber: panel.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1))
        panel.sendEvent(event)
    }

    func testAllEdgesAndCornersThroughPanelEvents() throws {
        _ = NSApplication.shared
        let screen = desktop
        let panel = TodoFloatingPanel(frame: start, screens: { [screen] })
        defer { panel.close() }
        var cursors: [NSCursor] = []
        panel.setCursor = { cursors.append($0) }
        var finished = 0
        panel.resizeEnded = { _ in finished += 1 }
        let cases: [(Handle, CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (.left, 10, 160, -1, 0), (.right, 390, 160, 1, 0),
            (.bottom, 200, 10, 0, -1), (.top, 200, 310, 0, 1),
            ([.left, .bottom], 10, 24, -1, -1), ([.right, .bottom], 376, 10, 1, -1),
            ([.left, .top], 24, 310, -1, 1), ([.right, .top], 390, 296, 1, 1)
        ]
        if #available(macOS 15, *) {
            let positions: [NSCursor.FrameResizePosition] = [
                .left, .right, .bottom, .top, .bottomLeft, .bottomRight, .topLeft, .topRight
            ]
            for (item, position) in zip(cases, positions) {
                XCTAssertEqual(item.0.cursor, NSCursor.frameResize(position: position, directions: .all))
            }
        }
        for (index, item) in cases.enumerated() {
            let (handle, x, y, dx, dy) = item
            panel.setFrame(start, display: false)
            let origin = panel.convertPoint(toScreen: CGPoint(x: x, y: y))
            func pointer(_ offset: CGFloat) -> CGPoint {
                CGPoint(x: origin.x + offset * dx, y: origin.y + offset * dy)
            }
            cursors.removeAll()
            try send(.mouseMoved, at: origin, to: panel)
            XCTAssertEqual(cursors.last, handle.cursor)
            try send(.leftMouseDown, at: origin, to: panel)
            XCTAssertEqual(panel.resize?.handle, handle)
            XCTAssertFalse(panel.canBecomeKey)
            XCTAssertFalse(panel.drag.active)
            XCTAssertEqual(panel.frame, start)
            for offset: CGFloat in [1, 2, 20, 100, -500, -30, 50] {
                try send(.leftMouseDragged, at: pointer(offset), to: panel)
                let w = dx == 0 ? start.width : max(310, start.width + offset)
                let h = dy == 0 ? start.height : max(panel.minSize.height, start.height + offset)
                XCTAssertEqual(panel.frame, CGRect(x: dx < 0 ? start.maxX - w : start.minX,
                                                    y: dy < 0 ? start.maxY - h : start.minY, width: w, height: h))
                XCTAssertEqual(panel.resize?.handle, handle)
                XCTAssertFalse(panel.isKeyWindow || panel.isVisible)
            }
            try send(.leftMouseUp, at: pointer(60), to: panel)
            XCTAssertNil(panel.resize)
            XCTAssertFalse(panel.canBecomeKey)
            XCTAssertEqual(finished, index + 1)
            XCTAssertEqual(panel.frame.width, start.width + abs(dx) * 60)
            XCTAssertEqual(panel.frame.height, start.height + abs(dy) * 60)
        }
    }

    func testResizeKeepsAnExplicitFieldEditButCannotStartOne() throws {
        _ = NSApplication.shared
        let screen = desktop
        let panel = TodoFloatingPanel(frame: start, screens: { [screen] })
        defer { panel.close() }
        panel.setCursor = { _ in }
        let host = try XCTUnwrap(panel.contentView)
        // Even a field extending under the inner grip must not receive the press.
        let field = NSTextField(frame: CGRect(x: 0, y: 145, width: 220, height: 30))
        field.stringValue = "Keep this draft"
        host.addSubview(field)
        let grip = panel.convertPoint(toScreen: CGPoint(x: 6, y: 160))
        try send(.leftMouseDown, at: grip, to: panel)
        XCTAssertEqual(panel.resize?.handle, .left)
        XCTAssertFalse(panel.canBecomeKey)
        try send(.leftMouseUp, at: grip, to: panel)
        XCTAssertFalse(panel.canBecomeKey)

        panel.routePointerDown(at: CGPoint(x: 100, y: 160))
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertTrue(panel.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor())
        let selection = NSRange(location: 5, length: 4)
        editor.selectedRange = selection
        let corner = CGPoint(x: start.maxX - 9, y: start.maxY - 9)
        let end = CGPoint(x: corner.x + 30, y: corner.y + 20)
        for (type, point) in [(NSEvent.EventType.leftMouseDown, corner), (.leftMouseDragged, end), (.leftMouseUp, end)] {
            try send(type, at: point, to: panel)
            XCTAssertTrue(panel.canBecomeKey)
            XCTAssertTrue(panel.firstResponder === editor)
            XCTAssertEqual(editor.selectedRange, selection)
        }
        XCTAssertEqual(panel.frame.width, start.width + 30)
        XCTAssertEqual(field.stringValue, "Keep this draft")
        panel.routePointerDown(at: CGPoint(x: 80, y: 80))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertNil(field.currentEditor())
    }

    func testGripEndsBeforeTheControlsAndIncludesExactEdges() {
        let size = CGSize(width: 310, height: 210)
        for (x, y, handle) in [(0, 0, Handle([.left, .bottom])), (310, 210, [.right, .top]),
                               (0, 210, [.left, .top]), (310, 0, [.right, .bottom]),
                               (11, 100, .left), (299, 100, .right), (100, 11, .bottom), (100, 199, .top)] {
            XCTAssertEqual(Handle.hit(CGPoint(x: x, y: y), in: size), handle)
        }
        // Close, title, History, input, task, scrollbar, bottom row, outside.
        for point in [(12, 198), (120, 198), (298, 198), (12, 151), (12, 70), (298, 90), (25, 12), (-1, 100)] {
            XCTAssertNil(Handle.hit(CGPoint(x: point.0, y: point.1), in: size))
        }
    }

    func testResizeUsesTheOriginalDisplayAndPersistsOnlyOnRelease() async throws {
        _ = NSApplication.shared
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer { defaults.removePersistentDomain(forName: id); try? FileManager.default.removeItem(at: directory) }
        let model = TodoHoverModel(store: PlannerStore(url: directory.appendingPathComponent("tasks.json")))
        let screen = desktop
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
            screens: { [screen.offsetBy(dx: 1400, dy: 0), screen] }, present: { _ in })
        model.begin()
        _ = try model.store.addTasks((1...40).map { "Test item \($0)" })
        model.draft = "Keep this draft"
        controller.detach(from: start, moving: false, leaveIsland: { model.end() })
        defer { controller.dock() }
        let panel = try XCTUnwrap(controller.panel)
        panel.setCursor = { _ in }
        XCTAssertEqual(panel.frame, start)
        try await Task.sleep(for: .milliseconds(90))
        func fields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        let input = try XCTUnwrap(fields(try XCTUnwrap(panel.contentView)).first { $0.placeholderString == "Add a task, press Enter" })
        XCTAssertTrue(panel.makeFirstResponder(input))
        let responder = try XCTUnwrap(panel.firstResponder)
        let before = defaults.string(forKey: TodoFloatingController.frameKey)
        let origin = CGPoint(x: start.maxX - 9, y: start.maxY - 9)
        let end = CGPoint(x: screen.maxX + 500, y: screen.maxY + 500)
        try send(.leftMouseDown, at: origin, to: panel)
        try send(.leftMouseDragged, at: end, to: panel)
        XCTAssertEqual(panel.frame.origin, start.origin)
        XCTAssertEqual(panel.frame.maxX, screen.maxX)
        XCTAssertEqual(panel.frame.maxY, screen.maxY)
        XCTAssertEqual(defaults.string(forKey: TodoFloatingController.frameKey), before)
        try send(.leftMouseUp, at: end, to: panel)
        let saved = try XCTUnwrap(defaults.string(forKey: TodoFloatingController.frameKey))
        XCTAssertEqual(NSRectFromString(saved), panel.frame)
        XCTAssertTrue(panel.firstResponder === responder)
        XCTAssertEqual(model.draft, "Keep this draft")
        XCTAssertFalse(panel.isVisible || panel.isKeyWindow)
        XCTAssertEqual(panel.contentView?.layer?.cornerRadius, IslandDropModeControl.detachedPanelCornerRadius)
        controller.dock()
        model.begin()
        controller.detach(from: start, moving: false, leaveIsland: { model.end() })
        XCTAssertEqual(controller.panel?.frame, NSRectFromString(saved))
    }
}
