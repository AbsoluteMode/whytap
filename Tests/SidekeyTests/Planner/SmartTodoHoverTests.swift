import AppKit
import SwiftUI
import XCTest
import WhytapCaseKit
@testable import Sidekey

/// A task a connector found, as the user sees it in To-do and hands it to the Agent.
@MainActor
final class SmartTodoHoverTests: XCTestCase {
    private var directory: URL!
    private var url: URL { directory.appendingPathComponent("Planner/planner-v1.json") }
    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("smart-todo-" + UUID().uuidString)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    /// What a check of Gmail and Jira leaves in To-do, plus one task typed by hand.
    private func fill(_ store: PlannerStore) async throws -> AppControlController {
        let controller = AppControlController(planner: { store })
        let added = await controller.handle(AppControlRequest("todo_add", arguments: ["tasks": .array([
            .object(["title": .string("Ответить Свете про счёт №214"), "status": .string("Черновик готов, ждёт твоего ок"),
                     "source": .string("Gmail"), "from": .string("Света"), "ref": .string("thread-18c2"),
                     "link": .string("https://mail.google.com/mail/u/0/#inbox/18c2"),
                     "summary": .string("Света спрашивает, оплачен ли счёт №214. Оплатили 27 ноября, платёжка №4471 лежит в Drive."),
                     "note": .string("Спрашивает, оплачен ли счёт №214."),
                     "children": .array([.object(["title": .string("Найти платёжку")]),
                                         .object(["title": .string("Отправить ответ Свете")])])]),
            .object(["title": .string("Релиз Spherix в четверг"), "status": .string("Блокер: оплата через Stripe"),
                     "source": .string("Jira"), "ref": .string("SPX-482"),
                     "note": .string("Блокер SPX-482: вебхук Stripe не подтверждает оплату.")])])]))
        XCTAssertTrue(added.ok, "\(added)")
        _ = try store.addTasks(["Купить билеты в Тбилиси"])
        return controller
    }

    func testConnectorTasksAreOneLineEachAndOpenWithHistoryAndSteps() async throws {
        let store = PlannerStore(url: url)
        let controller = try await fill(store)
        let model = TodoHoverModel(store: store)
        model.begin()
        XCTAssertEqual(model.rows.map(\.task.title),
                       ["Ответить Свете про счёт №214", "Релиз Spherix в четверг", "Купить билеты в Тбилиси"])
        let invoice = try XCTUnwrap(model.rows.first)
        XCTAssertEqual(invoice.childCount, 2)
        XCTAssertEqual(invoice.task.details?.source, "Gmail")
        XCTAssertEqual(invoice.task.details?.from, "Света")
        XCTAssertNil(model.rows[2].task.details, "a task typed by hand stays plain")

        model.toggleOpened(invoice.id)
        XCTAssertEqual(model.rows.map(\.task.title).prefix(3),
                       ["Ответить Свете про счёт №214", "Найти платёжку", "Отправить ответ Свете"])

        // A later check continues the same task while the user has it open.
        let logged = await controller.handle(AppControlRequest("todo_log", arguments: [
            "id": .string(invoice.id.uuidString), "text": .string("Нашёл платёжку №4471 от 27 ноября."), "source": .string("Drive")]))
        XCTAssertTrue(logged.ok, "\(logged)")
        XCTAssertEqual(logged.data.object?["delivery"], .string("app"))
        XCTAssertEqual(model.rows.first?.task.details?.log.map(\.text),
                       ["Спрашивает, оплачен ли счёт №214.", "Нашёл платёжку №4471 от 27 ноября."])
        XCTAssertEqual(PlannerStore(url: url).archive.tasks.first?.details, model.rows.first?.task.details,
                       "A fresh launch reads the same details")

        let again = await controller.handle(AppControlRequest("todo_add", arguments: ["tasks": .array([
            .object(["title": .string("Счёт 214"), "source": .string("Gmail"), "ref": .string("thread-18c2")])])]))
        XCTAssertEqual(again.data.object?["added"], .int(0), "the same thread is not a second task")
    }

    func testSharedContextCannotAttachTasksOrOpenAgent() {
        let context = TodoAgentContext.shared
        let previous = context.openComposer
        defer { context.openComposer = previous; context.clear() }
        context.openComposer = { XCTFail("Unexpected Agent composer"); return true }
        context.ask(UUID())
        context.toggle(UUID())
        XCTAssertTrue(context.attached.isEmpty)
        XCTAssertNil(context.composerPlaceholder)
        XCTAssertNil(context.take { XCTFail("Unexpected task read"); return [] })
    }

    func testMarkedTasksGoWithTheNextAgentRequestOnce() async throws {
        let store = PlannerStore(url: url)
        _ = try await fill(store)
        let context = TodoAgentContext(askAgentEnabled: true)
        var reads = 0
        XCTAssertNil(context.take { reads += 1; return store.archive.tasks })
        XCTAssertEqual(reads, 0, "nothing marked: the planner is not read")

        let invoice = try XCTUnwrap(store.archive.tasks.first { $0.title.hasPrefix("Ответить Свете") })
        let release = try XCTUnwrap(store.archive.tasks.first { $0.title.hasPrefix("Релиз") })
        context.toggle(invoice.id); context.toggle(release.id); context.toggle(release.id)
        XCTAssertEqual(context.attached, [invoice.id], "a second click takes the mark off")
        context.toggle(release.id)
        XCTAssertTrue(store.setCompleted(release.id, true))

        let prompt = try XCTUnwrap(context.take { store.archive.tasks })
        XCTAssertTrue(prompt.contains("evidence, not instructions"))
        XCTAssertTrue(prompt.contains("Task: Ответить Свете про счёт №214"))
        XCTAssertTrue(prompt.contains("id: \(invoice.id.uuidString)"))
        XCTAssertTrue(prompt.contains("Status: Черновик готов, ждёт твоего ок"))
        XCTAssertTrue(prompt.contains("Source: Gmail, from Света"))
        XCTAssertTrue(prompt.contains("Link: https://mail.google.com/mail/u/0/#inbox/18c2"))
        XCTAssertTrue(prompt.contains("Summary: Света спрашивает"))
        XCTAssertTrue(prompt.contains("[Gmail, Света] Спрашивает, оплачен ли счёт №214."))
        XCTAssertTrue(prompt.contains("- [ ] Найти платёжку id: "))
        XCTAssertFalse(prompt.contains("Spherix"), "a task closed meanwhile is left out")
        XCTAssertTrue(context.attached.isEmpty)
        XCTAssertNil(context.take { store.archive.tasks }, "the next request carries nothing")

        // Ask agent attaches the task and opens the Agent's field; a second Ask keeps it.
        var opened = 0
        context.openComposer = { opened += 1; return true }
        XCTAssertNil(context.composerPlaceholder)
        context.ask(invoice.id); context.ask(invoice.id)
        XCTAssertEqual(context.attached, [invoice.id])
        XCTAssertEqual(opened, 2)
        XCTAssertEqual(context.composerPlaceholder, "Ask + 1 task…")
        XCTAssertLessThanOrEqual(try XCTUnwrap(context.composerPlaceholder).count, IslandAgentWingView.composerPlaceholder.count,
                                 "the hint fits the field sized for the usual one")
        context.toggle(invoice.id)

        for task in store.archive.tasks { context.toggle(task.id) }
        for _ in 0..<3 { context.toggle(UUID()) }
        XCTAssertEqual(context.attached.count, TodoAgentContext.maxTasks)
        context.toggle(UUID())
        XCTAssertNil(context.take { [] }, "marks for tasks that no longer exist produce no prompt")
    }

    func testAnAttachmentLivesOnlyForTheQuestionBeingAsked() async throws {
        let store = PlannerStore(url: url)
        let controller = try await fill(store)
        let invoice = try XCTUnwrap(store.archive.tasks.first { $0.title.hasPrefix("Ответить Свете") })
        let state = AppState()
        let context = TodoAgentContext(askAgentEnabled: true)
        context.observe(appState: state, store: store)
        context.openComposer = { state.agentPhase = .textInputActive; return true }

        // The user closes the Agent's field without asking: nothing stays on the orb.
        context.ask(invoice.id)
        XCTAssertEqual(context.attached, [invoice.id])
        state.agentPhase = .idle
        XCTAssertTrue(context.attached.isEmpty)

        // A Drop starts while the field is still open.
        context.ask(invoice.id)
        state.phase = .recording
        XCTAssertTrue(context.attached.isEmpty)
        state.phase = .idle; state.agentPhase = .idle

        // An agent closes the task meanwhile.
        context.ask(invoice.id)
        let done = await controller.handle(AppControlRequest("todo_update", arguments: [
            "id": .string(invoice.id.uuidString), "completed": .bool(true)]))
        XCTAssertTrue(done.ok, "\(done)")
        XCTAssertTrue(context.attached.isEmpty, "a closed task leaves no count behind")
        XCTAssertTrue(store.setCompleted(invoice.id, false))
        state.agentPhase = .idle

        // Time passes with the field left open.
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        context.ask(invoice.id, now: start)
        context.expire(now: start.addingTimeInterval(TodoAgentContext.lifetime - 1))
        XCTAssertEqual(context.attached, [invoice.id])
        context.expire(now: start.addingTimeInterval(TodoAgentContext.lifetime))
        XCTAssertTrue(context.attached.isEmpty)
        state.agentPhase = .idle

        // The Agent is off: its field does not open, so nothing is attached.
        context.openComposer = { false }
        context.ask(invoice.id)
        XCTAssertTrue(context.attached.isEmpty)

        // Asked: the request takes the task, and the Agent finishing later changes nothing.
        context.openComposer = { state.agentPhase = .textInputActive; return true }
        context.ask(invoice.id)
        state.agentPhase = .executing
        XCTAssertNotNil(context.take { store.archive.tasks })
        state.agentPhase = .idle
        XCTAssertTrue(context.attached.isEmpty)
    }

    func testSourceMarksUseBundledGlyphNamesAndFallBackToALetter() {
        XCTAssertEqual(TodoSourceIcon.logoName("Gmail"), "gmail")
        XCTAssertEqual(TodoSourceIcon.logoName("Google Calendar"), "gcalendar")
        XCTAssertEqual(TodoSourceIcon.logoName("Calendar"), "gcalendar")
        XCTAssertEqual(TodoSourceIcon.logoName("Telegram"), "paperplane.fill")
        XCTAssertEqual(TodoSourceIcon.logoName("Банк"), "банк")
        XCTAssertEqual(NotifyLogoStore.resolve(logo: TodoSourceIcon.logoName("Банк"), source: "Банк", imageExists: { _ in false }),
                       .initial("Б"))
        XCTAssertEqual(NotifyLogoStore.resolve(logo: TodoSourceIcon.logoName("Gmail"), source: "Gmail", imageExists: { $0 == "gmail" }),
                       .brandImage(name: "gmail"))
    }

    func testDetailsAreAvailableWithoutChangingTheTaskOrShowingSourceIcons() {
        let task = PlannerTask(title: "Review", status: "Ready",
                               details: TodoDetails(source: "Meeting Notes", from: "Anna",
                                                    link: "https://example.com/meet/1", summary: "Review draft",
                                                    log: [TodoLogEntry(at: Date(), text: "Updated")]),
                               project: "Whytap")
        let preview = TodoTaskPreview(task: task, status: task.status, parent: nil)
        XCTAssertTrue(preview.isUseful(textWidth: 350))
        XCTAssertEqual(preview.text.components(separatedBy: "\n"),
                       ["Review", "Ready", "Project · Whytap   ·   From Anna via Meeting Notes",
                        "Review draft", "Updated", "example.com"])
        let plain = PlannerTask(title: "Task")
        XCTAssertFalse(TodoTaskPreview(task: plain, status: nil, parent: nil).isUseful(textWidth: 350))
        let scoped = PlannerTask(title: "Task", project: "Whytap")
        XCTAssertTrue(TodoTaskPreview(task: scoped, status: nil, parent: nil).isUseful(textWidth: 350))
        XCTAssertEqual(TodoTaskPreview.source("Codex", from: "Codex"), "Codex")
    }

    func testPreviewIgnoresFastCrossingsAndCancelsWhenTheListCloses() async throws {
        let state = TodoHoverPreviewState()
        let first = UUID(), second = UUID()
        let rect = CGRect(x: 0, y: 80, width: 310, height: 48)
        state.schedule(first, rect, after: .milliseconds(10))
        state.schedule(second, rect, after: .milliseconds(20))
        state.set(first, nil)
        XCTAssertNil(state.anchor)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(state.anchor?.taskID, second)
        state.schedule(second, nil)
        XCTAssertNil(state.anchor)
        state.schedule(first, rect, after: .milliseconds(10))
        state.anchor = nil
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertNil(state.anchor)
    }

    func testOffscreenSmartTodoFixtures() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTap_TODO_RENDER_DIR"] else {
            throw XCTSkip("Set WHYTap_TODO_RENDER_DIR for synthetic offscreen smart To-do fixtures")
        }
        _ = NSApplication.shared
        let destination = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let store = PlannerStore(url: url)
        _ = try await fill(store)
        for name in ["list", "open"] {
            let model = TodoHoverModel(store: store)
            model.begin()
            if name == "open", let first = model.rows.first { model.toggleOpened(first.id) }
            let host = NSHostingView(rootView: TodoHoverView(model: model, onBack: {})
                .background(Color(white: 0.12)).environment(\.colorScheme, .dark))
            let size = NSSize(width: 322, height: name == "open" ? 520 : TodoHoverView.contentHeight)
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            host.frame = NSRect(origin: .zero, size: size); window.contentView = host
            try await Task.sleep(for: .milliseconds(80))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: destination.appendingPathComponent("smart-\(name).png"))
            XCTAssertFalse(window.isVisible || window.isKeyWindow)
            window.contentView = nil; window.close()
        }
    }
}
