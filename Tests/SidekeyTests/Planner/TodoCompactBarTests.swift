import AppKit
import XCTest
import WhytapCaseKit
@testable import Sidekey

@MainActor
final class TodoCompactBarTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var defaults: UserDefaults { UserDefaults(suiteName: folder.lastPathComponent)! }
    private var url: URL { folder.appendingPathComponent("planner.json") }
    private let frame = CGRect(x: -21800, y: -21400, width: 351, height: 320)

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: folder.lastPathComponent)
        try? FileManager.default.removeItem(at: folder)
    }

    private func render(_ window: NSWindow, _ name: String) async throws {
        try await Task.sleep(for: .milliseconds(90))
        let view = try XCTUnwrap(window.contentView?.superview)
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.isKeyWindow || window.isVisible)
        XCTAssertEqual(window.frame.size, view.bounds.size)
        guard let directory = ProcessInfo.processInfo.environment["WHYTap_TODO_RENDER_DIR"] else { return }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        // An offscreen glass host has no desktop behind it.
        let canvas = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: bitmap.pixelsWide,
            pixelsHigh: bitmap.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        canvas.size = view.bounds.size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: canvas))
        NSColor(white: 0.13, alpha: 1).setFill()
        view.bounds.fill()
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        image.draw(in: view.bounds)
        let png = try XCTUnwrap(canvas.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("compact-\(name).png"))
    }

    private func setup(_ statuses: [String?]) throws -> (TodoHoverModel, TodoFloatingController, TodoFloatingPanel) {
        _ = NSApplication.shared
        let store = PlannerStore(url: url, observesExternalChanges: true)
        let model = TodoHoverModel(store: store)
        model.begin()
        try store.editTasks { nodes in
            let titles = ["Edit feedback", "LLM settings", "Panel width", "Tasks projects", "OpenAI balance", "Response time"]
            _ = try TodoTree.add(statuses.enumerated().map { index, status in
                TodoItem(title: index < titles.count ? titles[index] : "Other \(index)", status: status)
            }, under: nil, to: &nodes, now: Date())
        }
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
            screens: { [CGRect(x: -22000, y: -22000, width: 1400, height: 1000)] }, present: { _ in })
        controller.detach(from: frame, moving: false, leaveIsland: { model.end() })
        return (model, controller, try XCTUnwrap(controller.panel))
    }

    func testStatusUsesOnlyExplicitLeadingLabels() async {
        for label in ["НУЖЕН ВЫБОР · task", "Нужно решение: подтвердить", "Нужно действие пользователя", "needs_you"] {
            XCTAssertEqual(TodoCompactStatus.classify(label), .action)
        }
        for label in ["На приёмке", "  НА   ПРИЕМКЕ  — проверить", "Готова к приёмке", "ready_to_check"] {
            XCTAssertEqual(TodoCompactStatus.classify(label), .review)
        }
        for label in ["В работе · проверить", "На доработке", "В разработке", "in progress", "working"] {
            XCTAssertEqual(TodoCompactStatus.classify(label), .work)
        }
        for label in [nil, "", "Ждёт установки", "Код проверен", "Не в работе", "На приёмке будет завтра", "waiting"] {
            XCTAssertNil(TodoCompactStatus.classify(label))
        }
    }

    func testEachSegmentOpensTheWholeListWithStableGroupsAndRestoresFrame() async throws {
        let (model, controller, panel) = try setup(["В работе", "Нужно решение", "На приёмке", "На приёмке",
                                                    "В работе", "В разработке", nil, "Ждёт установки"])
        defer { controller.dock() }
        model.draft = "Unsaved"
        try await render(panel, "expanded")
        let start = panel.frame
        let stored = model.store.archive
        let original = model.tasks
        let stamp = try Data(contentsOf: url)
        for group in [TodoCompactStatus.review, .work, .action, nil] {
            controller.collapse()
            try await render(panel, "symbols")
            let bar = try XCTUnwrap(panel.contentView as? TodoCompactBar)
            let buttons = bar.subviews.compactMap { $0 as? TodoCompactButton }
            XCTAssertEqual(buttons.count, 4)
            XCTAssertEqual(bar.snapshot.counts, [.action: 1, .review: 2, .work: 3])
            XCTAssertEqual(panel.frame.size, CGSize(width: 173, height: 34))
            XCTAssertEqual(panel.frame.minX, start.minX)
            XCTAssertEqual(panel.frame.maxY, start.maxY)
            XCTAssertFalse(panel.styleMask.contains(.resizable))
            XCTAssertEqual(defaults.string(forKey: TodoFloatingController.frameKey), NSStringFromRect(start))
            let button = try XCTUnwrap(buttons.first { $0.group == group })
            XCTAssertTrue(bar.hitTest(CGPoint(x: button.frame.midX, y: 17)) === button)
            XCTAssertTrue(panel.makeFirstResponder(button))
            if group == .review {
                let hover = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero,
                    modifierFlags: [], timestamp: 1, windowNumber: panel.windowNumber, context: nil,
                    eventNumber: 1, trackingNumber: 1, userData: nil))
                button.mouseEntered(with: hover)
                try await render(panel, "hover")
                button.highlight(true)
                try await render(panel, "pressed")
                button.highlight(false)
                button.mouseExited(with: hover)
                try await render(panel, "focused")
                let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 1, windowNumber: panel.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
                button.keyDown(with: key)
            } else {
                button.performClick(nil)
            }
            try await render(panel, "first-\(group.map { String(describing: $0) } ?? "all")")
            let expected = group.map { g in
                original.filter { TodoCompactStatus.classify($0.status) == g } +
                    original.filter { TodoCompactStatus.classify($0.status) != g }
            } ?? original
            XCTAssertEqual(model.tasks, expected)
            XCTAssertEqual(model.store.archive, stored)
            XCTAssertEqual(panel.frame, start)
            XCTAssertTrue(panel.styleMask.contains(.resizable))
            XCTAssertEqual(model.draft, "Unsaved")
            XCTAssertEqual(try Data(contentsOf: url), stamp)
        }
    }

    func testBrokerWritesAndExternalRefreshUpdateOnlyActiveRoots() async throws {
        let (model, controller, panel) = try setup(["В работе", "Ждёт установки"])
        defer { controller.dock() }
        let first = try XCTUnwrap(model.tasks.first?.id)
        let child = try XCTUnwrap(model.store.addTasks(["Child"], under: first).first?.id)
        try model.store.editTasks { try TodoTree.update(child, status: .set("На приёмке"), in: &$0, now: Date()) }
        model.toggleOpened(first)
        try await render(panel, "tree")
        controller.collapse()
        let bar = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        XCTAssertEqual(bar.snapshot.counts, [.work: 1])
        let broker = AppControlController(planner: { model.store })
        let reply = await broker.handle(AppControlRequest("todo_update", arguments: [
            "id": .string(first.uuidString), "status": .string("На приёмке · проверить изменения")]))
        XCTAssertTrue(reply.ok)
        try await render(panel, "changed")
        XCTAssertEqual(bar.snapshot.counts, [.review: 1])
        XCTAssertTrue(bar.changes.contains(.review))
        XCTAssertEqual(panel.frame.size, CGSize(width: 77, height: 34))
        let other = PlannerStore(url: url)
        XCTAssertTrue(other.setCompleted(first, true, now: Date()))
        for _ in 0..<40 where !bar.snapshot.counts.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        try await render(panel, "unknown")
        XCTAssertTrue(bar.snapshot.counts.isEmpty)
        XCTAssertTrue(bar.changes.contains(nil))
        XCTAssertEqual(bar.subviews.count, 1)
        let arrow = try XCTUnwrap(bar.subviews.first as? TodoCompactButton)
        XCTAssertNil(arrow.group)
        arrow.performClick(nil)
        try await render(panel, "after-update")
        XCTAssertEqual(model.tasks.map(\.status), ["Ждёт установки"])
        XCTAssertLessThan(panel.frame.height, frame.height)
        XCTAssertEqual(panel.frame.maxY, frame.maxY)
        let last = try XCTUnwrap(model.tasks.first?.id)
        XCTAssertTrue(model.store.setCompleted(last, true, now: Date()))
        controller.collapse()
        try await render(panel, "empty")
        XCTAssertTrue(try XCTUnwrap(panel.contentView as? TodoCompactBar).snapshot.entries.isEmpty)
        XCTAssertTrue(controller.reveal())
        XCTAssertFalse(panel.contentView is TodoCompactBar)
    }
}

extension TodoCompactBarTests {
    func testCollapseActionAndCompactCloseKeepTheEditorAndOriginalGeometry() async throws {
        let (model, controller, panel) = try setup(["В работе", "На приёмке"])
        defer { controller.dock() }
        let task = try XCTUnwrap(model.tasks.first)
        model.beginEditing(.title(task.id))
        model.editor?.text = "Retain this edit"
        try await render(panel, "editing")
        let point = CGPoint(x: panel.frame.width - 28, y: panel.frame.height - 62)
        let host = try XCTUnwrap(panel.contentView)
        let target = try XCTUnwrap(host.superview?.hitTest(point) as? TodoCompactButton)
        XCTAssertEqual(target.command, .collapse)
        target.performClick(nil)
        try await render(panel, "editing-compact")
        XCTAssertTrue(panel.contentView is TodoCompactBar)
        let saved = try XCTUnwrap(defaults.string(forKey: TodoFloatingController.frameKey))
        controller.dock()
        XCTAssertEqual(model.editor?.text, "Retain this edit")
        XCTAssertEqual(defaults.string(forKey: TodoFloatingController.frameKey), saved)
        XCTAssertEqual(NSRectFromString(saved), frame)
    }
}
