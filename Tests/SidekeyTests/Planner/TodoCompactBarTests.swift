import AppKit
import SwiftUI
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
        XCTAssertFalse(window.isKeyWindow || (window.isVisible && window.alphaValue != 0))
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

    private func mouse(_ panel: TodoFloatingPanel, _ type: NSEvent.EventType, _ at: CGPoint) throws {
        panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1)))
    }

    func testCompactDragFromEverySegmentPreservesChangesAndSizeUntilClick() async throws {
        let (model, controller, panel) = try setup(["В работе", "На приёмке", "Нужны вы", "В работе"])
        defer { controller.dock() }
        model.draft = "Unsaved"
        try await render(panel, "before-drag")
        let start = panel.frame
        controller.collapse()
        let bar = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        let id = try XCTUnwrap(model.tasks.first?.id)
        try model.store.editTasks { try TodoTree.update(id, status: .set("В работе · updated"), in: &$0, now: Date()) }
        try await render(panel, "before-drag-updated")
        XCTAssertEqual(bar.changes, [.work])
        let data = try Data(contentsOf: url)
        // Icons, numbers, gaps, both separators, the chevron and the top edge.
        let points = [3, 13, 24, 35, 48, 62, 82, 96, 111, 130, 144, 158, 170].map {
            CGPoint(x: $0, y: 17)
        } + [CGPoint(x: 120, y: 31)]
        for point in points {
            let frame = panel.frame
            try mouse(panel, .leftMouseDown, point)
            try mouse(panel, .leftMouseDragged, CGPoint(x: point.x + 3, y: point.y))
            XCTAssertEqual(panel.frame, frame)
            try mouse(panel, .leftMouseDragged, CGPoint(x: point.x + 5, y: point.y - 4))
            try mouse(panel, .leftMouseUp, point)
            XCTAssertTrue(panel.contentView === bar)
            XCTAssertEqual(panel.frame, frame.offsetBy(dx: 5, dy: -4))
            XCTAssertEqual(bar.changes, [.work])
            XCTAssertFalse(panel.isKeyWindow)
        }
        let moved = start.offsetBy(dx: 5 * CGFloat(points.count), dy: -4 * CGFloat(points.count))
        let point = CGPoint(x: 83, y: 17)
        try mouse(panel, .leftMouseDown, point)
        try mouse(panel, .leftMouseUp, CGPoint(x: 84, y: 17))
        try await render(panel, "after-drag")
        XCTAssertEqual(model.preferredGroup, .review)
        XCTAssertEqual(panel.frame, moved)
        XCTAssertEqual(model.draft, "Unsaved")
        XCTAssertEqual(try Data(contentsOf: url), data)
        controller.collapse()
        let next = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        XCTAssertTrue(next.changes.isEmpty)
        let arrow = CGPoint(x: 157, y: 17)
        try mouse(panel, .leftMouseDown, arrow)
        try mouse(panel, .leftMouseDragged, CGPoint(x: 5000, y: -5000))
        try mouse(panel, .leftMouseUp, arrow)
        let desktop = CGRect(x: -22000, y: -22000, width: 1400, height: 1000)
        XCTAssertTrue(desktop.contains(panel.frame))
        XCTAssertTrue(panel.contentView === next)
        try mouse(panel, .leftMouseDown, arrow)
        try mouse(panel, .leftMouseUp, arrow)
        XCTAssertNil(model.preferredGroup)
        XCTAssertEqual(panel.frame.size, start.size)
        XCTAssertEqual(panel.frame.maxX, desktop.maxX)
        XCTAssertEqual(panel.frame.minY, desktop.minY)
    }

    func testRebuildDuringPressCannotOpenAnotherGroup() async throws {
        let (model, controller, panel) = try setup(["В работе", "На приёмке"])
        defer { controller.dock() }
        try await render(panel, "before-change")
        controller.collapse()
        let bar = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        let point = CGPoint(x: 23, y: 17)
        try mouse(panel, .leftMouseDown, point)
        let id = try XCTUnwrap(model.tasks.first?.id)
        try model.store.editTasks { try TodoTree.update(id, status: .set("Нужны вы"), in: &$0, now: Date()) }
        try await render(panel, "during-change")
        try mouse(panel, .leftMouseUp, point)
        XCTAssertTrue(panel.contentView === bar)
        XCTAssertEqual(bar.changes, [.action])
    }

    func testReducedMotionAndDisabledPointerFeedback() async throws {
        let rect = CGRect(x: 0, y: 0, width: 48, height: 34)
        let button = TodoCompactButton(group: .work, label: "3", frame: rect, reduceMotion: { true }) {}
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
            timestamp: 1, windowNumber: 0, context: nil, eventNumber: 1, trackingNumber: 1, userData: nil))
        button.mouseEntered(with: event)
        XCTAssertEqual(button.emphasis, 1)
        XCTAssertNil(button.liquidAge)
        button.isEnabled = false
        button.mouseEntered(with: event)
        XCTAssertEqual(button.emphasis, 0)
        XCTAssertEqual(button.frame, rect)
    }

    func testLiquidOnlyMarksNewGroupAndExpiresAcrossRefreshes() async throws {
        let (model, controller, panel) = try setup(["В работе", "На приёмке", "Нужны вы", "В работе"])
        defer { controller.dock() }
        controller.collapse()
        let bar = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        let frame = panel.frame
        let id = try XCTUnwrap(model.tasks.first?.id)
        func active() -> [TodoCompactButton] {
            bar.subviews.compactMap { $0 as? TodoCompactButton }.filter { $0.liquidAge != nil }
        }
        XCTAssertTrue(active().isEmpty)
        try model.store.editTasks { try TodoTree.update(id, status: .set("Working · note"), in: &$0, now: Date()) }
        try await render(panel, "same-status")
        XCTAssertTrue(active().isEmpty)
        try model.store.editTasks { try TodoTree.update(id, status: .set("На приёмке"), in: &$0, now: Date()) }
        try await Task.sleep(for: .milliseconds(740))
        try await render(panel, "review-liquid")
        XCTAssertEqual(active().map(\.group), [.review])
        let age = try XCTUnwrap(active().first?.liquidAge)
        try model.store.editTasks { try TodoTree.update(id, status: .set("На приёмке · note"), in: &$0, now: Date()) }
        try await render(panel, "review-detail")
        XCTAssertGreaterThan(try XCTUnwrap(active().first?.liquidAge), age)
        XCTAssertEqual(panel.frame, frame)
        XCTAssertFalse(panel.isKeyWindow)
        try await Task.sleep(for: .milliseconds(2450))
        try await render(panel, "review-faded")
        XCTAssertTrue(active().isEmpty)
        XCTAssertTrue(bar.changes.contains(.review))
        XCTAssertEqual(panel.frame, frame)
    }

    func testRapidMovesTransferLiquidAndPreserveKeyboardFocus() throws {
        let (_, controller, panel) = try setup(["В работе", "На приёмке", "Нужны вы", "В работе"])
        defer { controller.dock() }
        controller.collapse()
        let bar = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        let frame = bar.frame
        let first = try XCTUnwrap(bar.snapshot.entries.first { $0.value.group == .work }?.key)
        XCTAssertTrue(panel.makeFirstResponder(bar.subviews.first))
        let focus = try XCTUnwrap((panel.firstResponder as? TodoCompactButton)?.group)
        for target in [TodoCompactStatus.review, .action, .work, .action, .review] {
            var next = bar.snapshot
            let old = try XCTUnwrap(next.entries[first]?.group)
            next.counts[old, default: 0] -= 1
            next.counts[target, default: 0] += 1
            next.entries[first] = .init(title: "Item", status: target.title, group: target)
            bar.update(next)
            let buttons = bar.subviews.compactMap { $0 as? TodoCompactButton }
            XCTAssertEqual(buttons.filter { $0.liquidAge != nil }.map(\.group), [target])
            XCTAssertEqual((panel.firstResponder as? TodoCompactButton)?.group, focus)
            XCTAssertFalse(panel.isKeyWindow)
            XCTAssertEqual(bar.frame, frame)
        }
        // Completing the transitioned task must also clear the fill when
        // another task keeps the destination counter on screen.
        var completed = bar.snapshot
        completed.entries[first] = nil
        completed.counts[.review, default: 0] -= 1
        bar.update(completed)
        let remaining = bar.subviews.compactMap { $0 as? TodoCompactButton }
        XCTAssertTrue(remaining.contains { $0.group == .review })
        XCTAssertTrue(remaining.allSatisfy { $0.liquidAge == nil })
        XCTAssertEqual((panel.firstResponder as? TodoCompactButton)?.group, focus)
    }

    func testReduceMotionFadesAStationaryLevel() throws {
        let frame = CGRect(x: 0, y: 0, width: 48, height: 34)
        func pixels(_ reduced: Bool, age: TimeInterval?) throws -> Data {
            let button = TodoCompactButton(group: .review, label: "2", frame: frame, reduceMotion: { reduced }) {}
            button.liquidAge = age
            let bitmap = try XCTUnwrap(button.bitmapImageRepForCachingDisplay(in: frame))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
            NSColor.black.setFill()
            frame.fill()
            button.draw(frame)
            return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        }
        let full = try pixels(true, age: 0.32)
        XCTAssertNotEqual(full, try pixels(true, age: nil))
        XCTAssertEqual(full, try pixels(true, age: 0.40))
        XCTAssertNotEqual(full, try pixels(true, age: 1.80))
        XCTAssertNotEqual(try pixels(false, age: 0.32), try pixels(false, age: 0.90))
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
        XCTAssertNotNil((bar.subviews.first as? TodoCompactButton)?.liquidAge)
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
        XCTAssertNil(arrow.liquidAge)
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
        let host = NSHostingView(rootView: TodoHoverView(model: model, floating: controller, onBack: controller.dock)
            .background(Color(white: 0.13)).environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: panel.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else { return XCTFail("No isolated window") }
        try await render(window, "header")
        func send(_ type: NSEvent.EventType, x: CGFloat) throws {
            let point = CGPoint(x: x, y: window.frame.height - 25)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        // The narrow gap between Close and Collapse does neither.
        try send(.leftMouseDown, x: 38)
        try send(.leftMouseUp, x: 38)
        try await render(panel, "header-gap")
        XCTAssertTrue(controller.panel === panel)
        XCTAssertFalse(panel.contentView is TodoCompactBar)
        try send(.leftMouseDown, x: 42)
        try await render(window, "minus-press")
        try send(.leftMouseUp, x: 42)
        try await render(panel, "editing-compact")
        XCTAssertTrue(panel.contentView is TodoCompactBar)
        let saved = try XCTUnwrap(defaults.string(forKey: TodoFloatingController.frameKey))
        try send(.leftMouseDown, x: 34)
        try send(.leftMouseUp, x: 34)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertNil(controller.panel)
        XCTAssertEqual(model.editor?.text, "Retain this edit")
        XCTAssertEqual(defaults.string(forKey: TodoFloatingController.frameKey), saved)
        XCTAssertEqual(NSRectFromString(saved), frame)
    }
}

extension TodoCompactBarTests {
    private func settleUpdates() async {
        await withCheckedContinuation { resume in DispatchQueue.main.async { resume.resume() } }
    }

    func testNoticesKeepBothRapidBrokerChangesAndShowLatestCounts() async throws {
        let (model, controller, panel) = try setup(["В работе", "В работе"])
        defer { controller.dock() }
        let tasks = model.tasks
        let broker = AppControlController(planner: { model.store })
        controller.collapse()
        let bar = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        XCTAssertNil(bar.notices.current)
        for (i, status) in ["На приёмке", "Нужен ответ"].enumerated() {
            let reply = await broker.handle(AppControlRequest("todo_update", arguments: [
                "id": .string(tasks[i].id.uuidString), "status": .string(status)]))
            XCTAssertTrue(reply.ok)
        }
        await settleUpdates()
        XCTAssertEqual(bar.snapshot.counts, [.action: 1, .review: 1])
        XCTAssertEqual(bar.notices.current, TodoCompactNotice(taskID: tasks[0].id,
            title: tasks[0].title, from: "В работе", to: "На приёмке"))
        XCTAssertTrue(model.store.setCompleted(tasks[0].id, true))
        await settleUpdates()
        XCTAssertEqual(bar.notices.current, TodoCompactNotice(taskID: tasks[1].id,
            title: tasks[1].title, from: "В работе", to: "Нужен ответ"))
        XCTAssertEqual(bar.snapshot.counts, [.action: 1])
        XCTAssertTrue(model.store.deleteTask(tasks[1].id))
        await settleUpdates()
        XCTAssertNil(bar.notices.current)
        XCTAssertTrue(bar.snapshot.counts.isEmpty)
    }

    func testSuccessiveSavesToSameTaskKeepIntermediateTransitionAndCancelOnExpand() async throws {
        let (model, controller, panel) = try setup(["В работе"])
        defer { controller.dock() }
        let id = try XCTUnwrap(model.tasks.first?.id)
        controller.collapse()
        let first = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        for status in ["На приёмке", "Нужно решение"] {
            try model.store.editTasks { try TodoTree.update(id, status: .set(status), in: &$0, now: Date()) }
        }
        await settleUpdates()
        XCTAssertEqual(first.notices.current?.to, "На приёмке")
        XCTAssertEqual(first.snapshot.counts, [.action: 1])
        controller.expand(first: .action)
        XCTAssertNil(first.notices.current)
        try model.store.editTasks { try TodoTree.update(id, status: .set("Working"), in: &$0, now: Date()) }
        controller.collapse()
        let second = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        await settleUpdates()
        XCTAssertEqual(second.snapshot.counts, [.work: 1])
        XCTAssertTrue(second.changes.isEmpty)
        XCTAssertNil(second.notices.current)
        try model.store.editTasks { try TodoTree.update(id, status: .set("Нужны вы"), in: &$0, now: Date()) }
        controller.expand(first: nil)
        controller.collapse()
        let third = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        await settleUpdates()
        XCTAssertNil(second.notices.current)
        XCTAssertNil(third.notices.current)
        XCTAssertEqual(third.snapshot.counts, [.action: 1])
        try model.store.editTasks { try TodoTree.update(id, status: .set("В работе"), in: &$0, now: Date()) }
        await settleUpdates()
        XCTAssertNotNil(third.notices.current)
        controller.dock()
        XCTAssertNil(third.notices.current)
    }

    func testNoticeSkipsTitlesInstructionsSubtasksAndNewOrReopenedRows() async throws {
        let (model, controller, panel) = try setup(["В работе", "Ждёт установки"])
        defer { controller.dock() }
        let work = try XCTUnwrap(model.tasks.first { $0.status == "В работе" }?.id)
        let other = try XCTUnwrap(model.tasks.first { $0.id != work }?.id)
        let child = try XCTUnwrap(model.store.addTasks(["Child"], under: work).first?.id)
        model.toggleOpened(work)
        controller.collapse()
        let bar = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        try model.store.editTasks { nodes in
            try TodoTree.update(work, title: "Revised", status: .set("Working · clarify"), in: &nodes, now: Date())
            try TodoTree.update(other, status: .set("ЖДЕТ установки · 23"), in: &nodes, now: Date())
            try TodoTree.update(child, status: .set("На приёмке"), in: &nodes, now: Date())
            _ = try TodoTree.add([TodoItem(title: "Added", status: "На приёмке")], under: nil, to: &nodes, now: Date())
        }
        await settleUpdates()
        XCTAssertNil(bar.notices.current)
        XCTAssertEqual(bar.snapshot.counts, [.review: 1, .work: 1])
        XCTAssertTrue(model.store.setCompleted(other, true))
        XCTAssertTrue(model.store.setCompleted(other, false))
        await settleUpdates()
        XCTAssertNil(bar.notices.current)
        try model.store.editTasks { try TodoTree.update(work, status: .set("Ждёт установки"), in: &$0, now: Date()) }
        await settleUpdates()
        XCTAssertEqual(bar.notices.current?.title, "Revised")
        XCTAssertEqual(bar.notices.current?.to, "Ждёт установки")
        XCTAssertEqual(bar.snapshot.counts, [.review: 1])
    }

    func testNoticeExpiresInSequenceWithoutMutatingCounts() async throws {
        let (model, controller, _) = try setup(["В работе", "Нужны вы"])
        defer { controller.dock() }
        let tasks = model.tasks
        let snapshot = TodoCompactSnapshot(rows: model.rows)
        let notices = TodoCompactNotices(duration: .milliseconds(50))
        var seen: [UUID?] = []
        let finished = expectation(description: "Both notices expired")
        let observation = notices.$current.dropFirst().sink { notice in
            seen.append(notice?.taskID)
            if notice == nil { finished.fulfill() }
        }
        defer { observation.cancel() }
        for task in tasks {
            notices.receive([.init(taskID: task.id, title: task.title, from: nil, to: try XCTUnwrap(task.status))], visible: snapshot)
        }
        await fulfillment(of: [finished], timeout: 1)
        XCTAssertEqual(seen, [tasks[0].id, tasks[1].id, nil])
        XCTAssertNil(notices.current)
        XCTAssertEqual(snapshot.counts, [.action: 1, .work: 1])
    }
}

extension TodoCompactBarTests {
    func testNoticeKeepsBarInPlaceAndOpensItsGroupWithoutChangingStoredOrder() async throws {
        let (model, controller, panel) = try setup(["В работе", "На приёмке", "Нужны вы", "В работе"])
        defer { controller.dock() }
        let id = try XCTUnwrap(model.tasks.last { $0.status == "В работе" }?.id)
        controller.collapse()
        let bar = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        let initial = panel.frame
        XCTAssertNil(panel.noticePanel)
        panel.sharingType = .none
        try model.store.editTasks {
            try TodoTree.update(id, title: "Подсветка Edit", status: .set("На приёмке · проверка"), in: &$0, now: Date())
        }
        await settleUpdates()
        let storedOrder = model.store.archive.tasks.map(\.id)
        let card = try XCTUnwrap(panel.noticePanel)
        let button = try XCTUnwrap(card.contentView as? TodoCompactNoticeButton)
        XCTAssertEqual(button.accessibilityLabel(), "Подсветка Edit. В работе → На приёмке")
        XCTAssertFalse(card.isVisible || card.canBecomeKey || card.canBecomeMain)
        XCTAssertEqual(card.sharingType, .none)
        panel.sharingType = .readOnly
        XCTAssertEqual(card.sharingType, .readOnly)
        XCTAssertEqual(card.frame.midX, panel.frame.midX, accuracy: 0.5)
        XCTAssertEqual(card.frame.maxY, panel.frame.minY - 9)
        XCTAssertEqual(card.frame.size, CGSize(width: 266, height: 60))
        XCTAssertEqual(panel.frame, initial)
        XCTAssertEqual(bar.snapshot.counts, [.work: 1, .action: 1, .review: 2])
        for item in bar.subviews {
            XCTAssertTrue(bar.hitTest(CGPoint(x: item.frame.midX, y: 17)) === item)
        }
        let hover = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero,
            modifierFlags: [], timestamp: 1, windowNumber: card.windowNumber, context: nil,
            eventNumber: 1, trackingNumber: 1, userData: nil))
        button.mouseEntered(with: hover)
        try await render(card, "notice-hover")
        button.highlight(true)
        try await render(card, "notice-pressed")
        button.highlight(false)
        button.mouseExited(with: hover)
        button.performClick(nil)
        XCTAssertNil(panel.noticePanel)
        XCTAssertNil(bar.notices.current)
        XCTAssertEqual(model.tasks.prefix(2).map { TodoCompactStatus.classify($0.status) }, [.review, .review])
        XCTAssertEqual(model.store.archive.tasks.map(\.id), storedOrder)
    }

    func testNoticeFitsBothEdgesAndKeepsLongTitleAccessible() async throws {
        let (model, controller, panel) = try setup(["В работе"])
        defer { controller.dock() }
        controller.collapse()
        let id = try XCTUnwrap(model.tasks.first?.id)
        let title = String(repeating: "Длинное название ", count: 8) + "Edit"
        try model.store.editTasks {
            try TodoTree.update(id, title: title, status: .set("needs_you"), in: &$0, now: Date())
        }
        await settleUpdates()
        let card = try XCTUnwrap(panel.noticePanel)
        let button = try XCTUnwrap(card.contentView as? TodoCompactNoticeButton)
        XCTAssertEqual(button.accessibilityLabel(), "\(title). В работе → Needs your action")
        XCTAssertEqual(card.frame.height, 77)
        let screen = CGRect(x: -22000, y: -22000, width: 1400, height: 1000)
        for x in [screen.minX, screen.maxX - panel.frame.width] {
            for y in [screen.minY, screen.maxY - panel.frame.height] {
                let widget = CGRect(origin: CGPoint(x: x, y: y), size: panel.frame.size)
                card.position(around: widget, screen: screen)
                XCTAssertTrue(screen.contains(card.frame))
                XCTAssertFalse(widget.intersects(card.frame))
                XCTAssertEqual(y == screen.minY ? card.frame.minY - widget.maxY : widget.minY - card.frame.maxY, 9)
            }
        }
        controller.dock()
        XCTAssertNil(panel.noticePanel)
    }

    func testAttachedNoticeLeavesCountersAndOtherWindowsAlone() async throws {
        let (model, controller, panel) = try setup(["В работе", "На приёмке"])
        defer { controller.dock() }
        controller.collapse()
        let id = try XCTUnwrap(model.tasks.first?.id)
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(panel) else { return XCTFail("No isolated window") }
        let bar = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        try model.store.editTasks {
            try TodoTree.update(id, status: .set("Нужны вы"), in: &$0, now: Date())
        }
        await settleUpdates()
        let card = try XCTUnwrap(panel.noticePanel)
        XCTAssertTrue(card.parent === panel)
        XCTAssertTrue(card.isVisible)
        XCTAssertFalse(panel.isKeyWindow || card.isKeyWindow)
        XCTAssertEqual(card.frame.maxY, panel.frame.minY - 9)
        let button = try XCTUnwrap(bar.subviews.first as? TodoCompactButton)
        button.performClick(nil)
        XCTAssertNil(panel.noticePanel)
        XCTAssertNil(card.parent)
        XCTAssertFalse(card.isVisible)
    }

    func testNativeNoticeSamples() async throws {
        guard let directory = ProcessInfo.processInfo.environment["WHYTap_TODO_RENDER_DIR"] else { return }
        let (model, controller, panel) = try setup(["В работе", "В работе", "В работе", "На приёмке", "На приёмке", "Нужны вы"])
        defer { controller.dock() }
        let id = try XCTUnwrap(model.tasks.first { $0.status == "В работе" }?.id)
        let canvas = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1884, pixelsHigh: 328,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        canvas.size = CGSize(width: 942, height: 164)
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: canvas))
        let examples = [("Подсветка Edit", "На приёмке"), ("Выбор модели для Translate", "Нужны вы"),
                        ("Перенос длинного текста и подсветка последней строки во время диктовки", "В работе")]
        for (index, sample) in examples.enumerated() {
            controller.collapse()
            try model.store.editTasks {
                try TodoTree.update(id, title: sample.0, status: .set(sample.1), in: &$0, now: Date())
            }
            await settleUpdates()
            let card = try XCTUnwrap(panel.noticePanel)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            let area = CGRect(x: CGFloat(index * 314), y: 0, width: 314, height: 164)
            NSGradient(starting: NSColor(srgbRed: 0.27, green: 0.36, blue: 0.46, alpha: 1),
                       ending: NSColor(srgbRed: 0.19, green: 0.25, blue: 0.34, alpha: 1))?.draw(in: area, angle: 65)
            for window in [panel as NSWindow, card] {
                XCTAssertFalse(window.isKeyWindow || window.isVisible)
                let view = try XCTUnwrap(window.contentView)
                view.layoutSubtreeIfNeeded()
                XCTAssertEqual(view.bounds.size, window.frame.size)
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let image = NSImage(size: view.bounds.size)
                image.addRepresentation(bitmap)
                image.draw(in: window.frame.offsetBy(dx: area.midX - panel.frame.midX,
                                                     dy: area.maxY - 21 - panel.frame.maxY))
            }
            controller.expand(first: nil)
        }
        let png = try XCTUnwrap(canvas.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("notifications-native.png"))
    }
}
