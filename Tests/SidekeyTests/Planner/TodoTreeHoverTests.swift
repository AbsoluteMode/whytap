import AppKit
import SwiftUI
import XCTest
import WhytapCaseKit
@testable import Sidekey

/// The To-do tree as the user and an agent use it together while Whytap runs.
@MainActor
final class TodoTreeHoverTests: XCTestCase {
    private var directory: URL!
    private var url: URL { directory.appendingPathComponent("Planner/planner-v1.json") }
    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("todo-tree-hover-" + UUID().uuidString)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    private func meeting(_ controller: AppControlController) async throws -> [String: AppControlValue] {
        let response = await controller.handle(AppControlRequest("todo_add", arguments: ["tasks": .array([
            .object(["title": .string("Исследовать клин"), "children": .array([
                .object(["title": .string("Запустить проверку на последних 30 картах"),
                         "status": .string("готово, результаты отправил Свете в тг"),
                         "children": .array([.object(["title": .string("Согласовать план со Светой"),
                                                      "status": .string("жду фидбека Светы")])])])])])])]))
        XCTAssertTrue(response.ok, "\(response)")
        return try XCTUnwrap(response.data.object)
    }

    func testAgentTreeIsOneLineUntilOpenedThenShowsItsSubtasks() async throws {
        let store = PlannerStore(url: url)
        let controller = AppControlController(planner: { store })
        let added = try await meeting(controller)
        XCTAssertEqual(added["delivery"], .string("app"))
        XCTAssertEqual(added["added"], .int(3))

        let model = TodoHoverModel(store: store)
        model.begin()
        XCTAssertEqual(model.rows.map(\.task.title), ["Исследовать клин"], "the list shows top-level tasks only")
        XCTAssertEqual(model.rows.map(\.childCount), [1])

        model.toggleOpened(model.rows[0].id)
        XCTAssertEqual(model.rows.map(\.task.title),
                       ["Исследовать клин", "Запустить проверку на последних 30 картах", "Согласовать план со Светой"])
        XCTAssertEqual(model.rows.map(\.depth), [0, 1, 2])
        XCTAssertEqual(model.rows.map(\.childCount), [1, 1, 0])
        XCTAssertEqual(model.rows[2].task.status, "жду фидбека Светы")
        model.toggleOpened(model.rows[1].id)
        XCTAssertEqual(model.rows.count, 3, "a subtask is not opened on its own")

        model.toggleOpened(model.rows[0].id)
        XCTAssertEqual(model.rows.map(\.task.title), ["Исследовать клин"])
        model.toggleOpened(model.rows[0].id)
        XCTAssertEqual(model.rows.count, 3)
        model.end(); model.begin()
        XCTAssertEqual(model.rows.count, 1, "every opening starts with one line per task")
        model.toggleOpened(model.rows[0].id)
        XCTAssertEqual(PlannerStore(url: url).archive.tasks.map(\.node), store.archive.tasks.map(\.node),
                       "A fresh launch reads the same tree")
    }

    func testClosingFolderClosesSubtasksAndOneClickUndoesIt() async throws {
        let store = PlannerStore(url: url)
        _ = try await meeting(AppControlController(planner: { store }))
        let model = TodoHoverModel(store: store)
        model.begin()
        let root = model.rows[0].id
        model.toggleOpened(root)
        model.toggle(root, now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertTrue(store.archive.tasks.allSatisfy(\.completed))
        XCTAssertEqual(model.rows.count, 3, "Struck through until the panel closes")
        model.toggle(root)
        XCTAssertTrue(store.archive.tasks.allSatisfy { !$0.completed })
        model.toggle(root)
        model.end(); model.begin()
        XCTAssertTrue(model.rows.isEmpty, "All subtasks leave with their parent")
        model.showingHistory = true
        XCTAssertEqual(model.rows.count, 3)
        XCTAssertEqual(model.rows.first { $0.task.title == "Согласовать план со Светой" }?.parentTitle,
                       "Запустить проверку на последних 30 картах")
    }

    func testInlineSubtaskStatusAndRenameWithValidation() throws {
        let store = PlannerStore(url: url)
        let model = TodoHoverModel(store: store)
        model.begin()
        model.draft = "Исследовать клин"; XCTAssertTrue(model.submit())
        let root = try XCTUnwrap(model.rows.first?.id)

        model.beginEditing(.subtask(parent: root))
        model.editor?.text = "Запустить проверку"
        XCTAssertTrue(model.commitEditor())
        XCTAssertNil(model.editor)
        let child = try XCTUnwrap(model.rows.last)
        XCTAssertEqual(child.depth, 1)
        XCTAssertEqual(model.lastAddedID, child.id)

        model.beginEditing(.status(child.id))
        model.editor?.text = String(repeating: "s", count: 301)
        XCTAssertFalse(model.commitEditor())
        XCTAssertNotNil(model.validationMessage, "The rejected status stays editable with an explanation")
        model.editor?.text = "готово, результаты отправил Свете в тг"
        XCTAssertTrue(model.commitEditor())
        XCTAssertEqual(store.archive.tasks.last?.status, "готово, результаты отправил Свете в тг")

        model.beginEditing(.status(child.id))
        XCTAssertEqual(model.editor?.text, "готово, результаты отправил Свете в тг")
        model.editor?.text = "На приёмке · Проверь график"
        XCTAssertTrue(model.commitEditor())
        model.beginEditing(.status(child.id))
        XCTAssertEqual(model.editor?.text, "Ready for review · Проверь график")
        XCTAssertTrue(model.commitEditor())
        XCTAssertEqual(store.archive.tasks.last?.status, "На приёмке · Проверь график")
        model.beginEditing(.status(child.id))
        model.editor?.text = "  "
        XCTAssertTrue(model.commitEditor())
        XCTAssertNil(store.archive.tasks.last?.status, "An empty status clears it")

        model.beginEditing(.title(root))
        model.editor?.text = "  "
        XCTAssertFalse(model.commitEditor())
        model.editor?.text = "Исследовать клин v2"
        XCTAssertTrue(model.commitEditor())
        XCTAssertEqual(model.rows.first?.task.title, "Исследовать клин v2")

        model.beginEditing(.subtask(parent: root))
        model.editor?.text = ""
        XCTAssertTrue(model.commitEditor(), "Return in an empty subtask field just closes it")
        XCTAssertEqual(store.archive.tasks.count, 2)
    }

    /// The hover "+" and the context menu share one rule; the deepest level
    /// and closed tasks never open a subtask field.
    func testEditingInstructionKeepsOriginalLabelAtTheStatusLimit() throws {
        let store = PlannerStore(url: url)
        let original = "В работе · " + String(repeating: "я", count: 289)
        let task = PlannerTask(title: "Long instruction", status: original)
        XCTAssertEqual(original.count, 300)
        XCTAssertTrue(store.saveTask(task))
        let model = TodoHoverModel(store: store)
        model.begin()
        model.beginEditing(.status(task.id))
        let draft = try XCTUnwrap(model.editor?.text)
        XCTAssertTrue(draft.hasPrefix("In progress · "))
        model.editor?.text = String(draft.dropLast()) + "!"
        XCTAssertTrue(model.commitEditor())
        XCTAssertEqual(store.archive.tasks.first?.status, String(original.dropLast()) + "!")
        model.beginEditing(.status(task.id))
        model.editor?.text = "Ready for review"
        XCTAssertTrue(model.commitEditor())
        XCTAssertEqual(store.archive.tasks.first?.status, "Ready for review")
    }

    func testSubtaskEligibilityAtDepthAndForClosedTasks() throws {
        let store = PlannerStore(url: url)
        var parent: UUID?
        for level in 1...TodoTree.maxDepth {
            parent = try store.addTasks(["Level \(level)"], under: parent).first?.id
        }
        let model = TodoHoverModel(store: store)
        model.begin()
        model.toggleOpened(try XCTUnwrap(model.rows.first?.id))
        XCTAssertEqual(model.rows.map(\.depth), [0, 1, 2, 3, 4])
        XCTAssertEqual(model.rows.map { TodoHoverModel.subtaskEligibility(for: $0) },
                       [.allowed, .allowed, .allowed, .allowed, .tooDeep])
        model.beginEditing(.subtask(parent: try XCTUnwrap(model.rows.last?.id)))
        XCTAssertNil(model.editor, "The deepest level cannot open a subtask field")

        let leaf = try XCTUnwrap(model.rows.first?.id)
        model.toggle(leaf)
        XCTAssertEqual(TodoHoverModel.subtaskEligibility(for: try XCTUnwrap(model.rows.first)), .completed)
        model.beginEditing(.subtask(parent: leaf))
        XCTAssertNil(model.editor)
        XCTAssertEqual(TodoHoverModel.actionSlotWidth, 18, "The slot is reserved whether or not the button shows")
    }

    func testAgentUpdateWhileUserWatchesAndFieldErrors() async throws {
        let store = PlannerStore(url: url)
        let controller = AppControlController(planner: { store })
        _ = try await meeting(controller)
        let leaf = try XCTUnwrap(store.archive.tasks.first { $0.title == "Согласовать план со Светой" })
        let prefix = String(leaf.id.uuidString.prefix(8))
        let updated = await controller.handle(AppControlRequest("todo_update", arguments: [
            "id": .string(prefix), "status": .string("Света ответила, план ок"), "completed": .bool(true)]))
        XCTAssertTrue(updated.ok, "\(updated)")
        XCTAssertEqual(updated.data.object?["delivery"], .string("app"))
        XCTAssertEqual(store.archive.tasks.first { $0.id == leaf.id }?.status, "Света ответила, план ок")
        XCTAssertEqual(store.archive.tasks.first { $0.id == leaf.id }?.completed, true)

        let moved = await controller.handle(AppControlRequest("todo_update", arguments: ["id": .string(prefix), "parentID": .null]))
        XCTAssertTrue(moved.ok)
        XCTAssertNil(store.archive.tasks.first { $0.id == leaf.id }?.parentID)

        let root = try XCTUnwrap(store.archive.tasks.first { $0.parentID == nil && $0.title == "Исследовать клин" })
        let child = try XCTUnwrap(store.archive.tasks.first { $0.parentID == root.id })
        for (arguments, code): ([String: AppControlValue], String) in [
            (["id": .string(root.id.uuidString), "parentID": .string(child.id.uuidString)], "invalid_parent"),
            (["id": .string(root.id.uuidString)], "invalid_arguments"),
            (["id": .string("zzzzzzzz"), "title": .string("x")], "not_found"),
            (["id": .string(root.id.uuidString), "completed": .string("yes")], "invalid_arguments")
        ] {
            let response = await controller.handle(AppControlRequest("todo_update", arguments: arguments))
            XCTAssertEqual(response.data.object?["code"], .string(code), "\(arguments)")
        }
        let listed = await controller.handle(AppControlRequest("todo_list"))
        XCTAssertEqual(listed.data.object?["tasks"]?.array?.compactMap { $0.object?["depth"] }, [.int(0), .int(1)])
    }

    func testAppRefusesBrokenTreeFileAndOlderShapeStillLoads() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let a = UUID().uuidString, b = UUID().uuidString
        let cycle = #"{"version":1,"events":[],"tasks":[{"id":"\#(a)","title":"A","completed":false,"createdAt":1,"parentID":"\#(b)"},{"id":"\#(b)","title":"B","completed":false,"createdAt":2,"parentID":"\#(a)"}]}"#
        try Data(cycle.utf8).write(to: url)
        let store = PlannerStore(url: url)
        XCTAssertFalse(store.canWrite)
        XCTAssertThrowsError(try store.editTasks { _ in })
        XCTAssertEqual(try Data(contentsOf: url), Data(cycle.utf8))

        let flat = #"{"version":1,"events":[],"tasks":[{"id":"\#(a)","title":"A","completed":false,"createdAt":1}]}"#
        try Data(flat.utf8).write(to: url)
        store.reload()
        XCTAssertTrue(store.canWrite)
        XCTAssertNil(store.archive.tasks.first?.parentID)
        XCTAssertTrue(store.saveTask(try XCTUnwrap(store.archive.tasks.first)))
        let saved = try XCTUnwrap(String(data: Data(contentsOf: url), encoding: .utf8))
        XCTAssertFalse(saved.contains("parentID") || saved.contains("\"status\""), "Flat tasks keep the old file shape")
    }

    func testOffscreenTreeFixtures() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTap_TODO_RENDER_DIR"] else {
            throw XCTSkip("Set WHYTap_TODO_RENDER_DIR for synthetic offscreen To-do tree fixtures")
        }
        _ = NSApplication.shared
        let destination = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let store = PlannerStore(url: url)
        _ = try await meeting(AppControlController(planner: { store }))
        _ = try store.addTasks(["Купить кофе", "Ответить на письмо"])
        for width: CGFloat in [310, 360] {
            for name in ["tree", "editing", "collapsed"] {
                let model = TodoHoverModel(store: store)
                model.begin()
                if name != "collapsed", let root = model.rows.first { model.toggleOpened(root.id) }
                if name == "editing", let child = model.rows.first(where: { $0.depth == 1 }) {
                    model.beginEditing(.status(child.id)); model.editor?.text = "готово, результаты отправил Свете в тг"
                }
                let host = NSHostingView(rootView: TodoHoverView(model: model, onBack: {})
                    .background(Color(white: 0.12)).environment(\.colorScheme, .dark))
                let size = NSSize(width: width, height: TodoHoverView.contentHeight)
                let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                                      styleMask: .borderless, backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: .darkAqua)
                host.frame = NSRect(origin: .zero, size: size); window.contentView = host
                try await Task.sleep(for: .milliseconds(60))
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: destination.appendingPathComponent("tree-\(name)-\(Int(width)).png"))
                XCTAssertFalse(window.isVisible || window.isKeyWindow)
                window.contentView = nil; window.close()
            }
        }
    }
}

/// Hovering a row whose text is cut off shows its full text left of the drawer.
@MainActor
final class TodoHoverPreviewTests: XCTestCase {
    func testRecognizedLabelsKeepInstructionsForDisclosure() {
        let done = TodoCompactStatus.rowText("готово, результаты отправил")
        XCTAssertEqual(done.label, "Done")
        XCTAssertEqual(done.instruction, "результаты отправил")
        let row = TodoCompactStatus.rowText("На приёмке · Проверь: первая и вторая строки.")
        XCTAssertEqual(row.label, "Ready for review")
        XCTAssertEqual(row.instruction, "Проверь: первая и вторая строки.")
        XCTAssertEqual(TodoCompactStatus.rowText("В   работе — замена").instruction, "замена")
        XCTAssertEqual(TodoCompactStatus.rowText("Ready for review: Check the wrap").instruction, "Check the wrap")
        for text in ["Ready for review", "Следующий шаг: проверить", "Ожидаем версию 3.2", "In progress"] {
            XCTAssertEqual(TodoCompactStatus.rowText(text).label, text)
            XCTAssertNil(TodoCompactStatus.rowText(text).instruction)
        }
    }

    func testEnglishTaskLabelsKeepFreeTextAndStoredValues() {
        for (raw, expected) in [
            ("В работе", "In progress"), ("На приёмке", "Ready for review"),
            ("Нужны вы", "Needs your action"), ("Нужен ответ", "Reply needed"),
            ("Нужен выбор", "Decision needed"), ("На доработке", "Changes in progress"),
            ("Принято", "Accepted"), ("Отложено", "Deferred"), ("Ждёт установки", "Awaiting installation"),
            ("ready_to_check", "Ready for review"), ("needs_you", "Needs your action")
        ] {
            let text = raw + " · Проверь: раз, два."
            let task = PlannerTask(title: "Запись", status: text)
            let preview = TodoTaskPreview(task: task, status: text, parent: "Голос")
            XCTAssertEqual(preview.displayStatus, expected + " · Проверь: раз, два.")
            XCTAssertEqual(TodoCompactStatus.displayLabel(text), expected)
            XCTAssertEqual(TodoCompactStatus.rowText(raw).label, expected)
            XCTAssertEqual(TodoCompactStatus.classify(expected), TodoCompactStatus.classify(raw))
            XCTAssertEqual(task.status, text)
        }
        XCTAssertEqual(TodoCompactStatus.displayText("  НА  ПРИЕМКЕ — Сверь UI"), "Ready for review — Сверь UI")
        for value in ["Текст без статуса", "В работе клиента: пример", "Исправить: на приёмке", "v2.2 · delayed"] {
            XCTAssertEqual(TodoCompactStatus.displayText(value), value)
        }
    }

    func testOnlyCutOffTitlesOrStatusesGetAPreview() {
        let width: CGFloat = 200
        XCTAssertFalse(TodoHoverPreviewPolicy.needsPreview(title: "Купить кофе", status: nil, textWidth: width))
        let title = "Карточки: проверка первоисточников"
        XCTAssertFalse(TodoHoverPreviewPolicy.needsPreview(title: title, status: nil, textWidth: width))
        XCTAssertTrue(TodoHoverPreviewPolicy.needsPreview(title: title, status: "готово", textWidth: width),
                      "A status takes the second line")
        XCTAssertTrue(TodoHoverPreviewPolicy.needsPreview(title: "Edit", status: "В работе · проверить", textWidth: width),
                      "A short instruction still needs a preview when the list shows its label only")
        XCTAssertTrue(TodoHoverPreviewPolicy.needsPreview(
            title: "ВкусВилл: схема персонализации ленты под 5 отделов (тег отдела на карточке, своя лента в аккаунте)",
            status: nil, textWidth: width))
        XCTAssertTrue(TodoHoverPreviewPolicy.needsPreview(
            title: "Пороги", status: String(repeating: "получить решение Светы по графику ", count: 4), textWidth: width))
        XCTAssertTrue(TodoHoverPreviewPolicy.needsPreview(title: "x", status: nil, textWidth: 0), "Unmeasured rows err toward showing")
    }

    func testAnchorBelongsToTheHoveredRowAndClosingClearsIt() throws {
        let state = TodoHoverPreviewState.shared
        let a = UUID(), b = UUID()
        state.set(a, CGRect(x: 0, y: 40, width: 280, height: 32))
        state.set(b, nil)
        XCTAssertEqual(state.anchor?.taskID, a, "Leaving another row keeps this preview")
        state.set(a, nil)
        XCTAssertNil(state.anchor)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("todo-preview-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = TodoHoverModel(store: PlannerStore(url: directory.appendingPathComponent("planner.json")))
        model.begin()
        state.set(a, .zero)
        model.end()
        XCTAssertNil(state.anchor)
    }

    func testOffscreenPreviewBubble() async throws {
        let output = ProcessInfo.processInfo.environment["WHYTap_TODO_RENDER_DIR"]
        _ = NSApplication.shared
        let task = PlannerTask(title: "ВкусВилл: схема персонализации ленты под 5 отделов (тег отдела на карточке, своя лента в аккаунте)",
                               status: "жду фидбека Светы по схеме, потом созвон с аналитиками в четверг")
        let light = try await renderPreview(task, backdrop: .white, scheme: .light)
        let dark = try await renderPreview(task, backdrop: .black, scheme: .dark)

        func surfaceBrightness(_ bitmap: NSBitmapImageRep) throws -> CGFloat {
            // Sample in the padding, away from text and the rounded border.
            let y = 14 * bitmap.pixelsWide / 300
            let color = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: y)?.usingColorSpace(.sRGB))
            return max(color.redComponent, color.greenComponent, color.blueComponent)
        }
        let lightSurface = try surfaceBrightness(light)
        let darkSurface = try surfaceBrightness(dark)
        XCTAssertLessThan(lightSurface, 0.25, "The white-window backdrop must not wash out the preview")
        XCTAssertEqual(lightSurface, darkSurface, accuracy: 0.02, "The preview surface must mask the window behind it")

        if let output {
            for (name, bitmap) in [("preview-bubble-light", light), ("preview-bubble-dark", dark)] {
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
            }
        }
    }

    private func renderPreview(_ task: PlannerTask, backdrop: Color, scheme: ColorScheme) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: TodoHoverPreviewBubble(task: task, parentTitle: "Созвон со Светой 3 ноября", subtasks: 2)
            .padding(10).background(backdrop).environment(\.colorScheme, scheme))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        try await Task.sleep(for: .milliseconds(60))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        XCTAssertFalse(window.isVisible || window.isKeyWindow)
        return bitmap
    }
}
