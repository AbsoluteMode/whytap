import AppKit
import SwiftUI
import WhytapCaseKit
import XCTest
@testable import Sidekey

@MainActor
final class TaskStatusNotificationTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var defaults: UserDefaults { UserDefaults(suiteName: folder.lastPathComponent)! }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: folder.lastPathComponent)
        try? FileManager.default.removeItem(at: folder)
    }

    private func setup(_ source: TaskStatusNotifications) throws -> (TodoHoverModel, TodoFloatingController, UUID) {
        _ = NSApplication.shared
        let store = PlannerStore(url: folder.appendingPathComponent("planner.json"))
        let model = TodoHoverModel(store: store)
        model.begin()
        try store.editTasks {
            _ = try TodoTree.add([TodoItem(title: "Подсветка Edit", status: "В работе · внутренние инструкции"),
                                  TodoItem(title: "Перевод", status: "В работе")], under: nil, to: &$0, now: Date())
        }
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { true },
            taskNotifications: source, screens: { [CGRect(x: -22000, y: -22000, width: 1400, height: 1000)] },
            present: { _ in })
        controller.detach(from: CGRect(x: -21800, y: -21400, width: 350, height: 320),
                          moving: false, leaveIsland: { model.end() })
        return (model, controller, try XCTUnwrap(model.tasks.first { $0.title == "Подсветка Edit" }?.id))
    }

    private func change(_ model: TodoHoverModel, _ id: UUID, _ label: String) throws {
        try model.store.editTasks { try TodoTree.update(id, status: .set(label), in: &$0, now: Date()) }
    }

    private func settle(_ hub: LocalNotificationHub, count: Int) async throws {
        await withCheckedContinuation { resume in DispatchQueue.main.async { resume.resume() } }
        for _ in 0..<100 where hub.history.count < count { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(hub.history.count, count)
    }

    func testLegacyTaskHistoryShowsEnglishLabelsWithoutChangingMessages() {
        let text = "В работе → На приёмке"
        func event(_ source: String) -> LocalNotificationEvent {
            LocalNotificationEvent(id: "fixture", source: source, sourceName: "Tasks",
                title: "Запись", body: text, link: nil, timestamp: Date())
        }
        let task = event(TaskStatusNotifications.sourceID)
        XCTAssertEqual(TaskStatusNotifications.historyBody(task), "In progress → Ready for review")
        XCTAssertEqual(task.body, text)
        XCTAssertEqual(TaskStatusNotifications.historyBody(event("other")), text)
    }

    func testOneHistoryEntryAndOneSoundPerChangeWithoutASecondBanner() async throws {
        let sounds = NotificationSoundSettings(defaults: defaults)
        var arrivals: [NotificationSound] = []
        let hub = LocalNotificationHub(directory: folder) { arrivals.append(sounds.sound(for: $0.source)) }
        let source = TaskStatusNotifications(defaults: defaults, hub: hub)
        let (model, controller, id) = try setup(source)
        defer { controller.dock(); hub.setSuspended(true) }
        let panel = try XCTUnwrap(controller.panel)
        let other = LocalNotificationEvent(id: "one", source: "other", sourceName: "Other",
            title: "Test", body: "", link: nil, timestamp: Date(), customDuration: 30)
        await hub.receive(other)
        let deadline = hub.deadline
        controller.collapse()
        let bar = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        XCTAssertTrue(source.enabled)
        XCTAssertEqual(hub.current, other)
        XCTAssertFalse(hub.showingTask)
        try change(model, id, "На приёмке · проверить левую границу")
        try await settle(hub, count: 2)
        XCTAssertTrue(panel.childWindows?.isEmpty ?? true)
        XCTAssertEqual(hub.current, other)
        XCTAssertFalse(hub.showingTask)
        XCTAssertEqual(bar.snapshot.counts, [.work: 1, .review: 1])
        let first = try XCTUnwrap(hub.history.first)
        XCTAssertEqual(first.title, "Подсветка Edit")
        XCTAssertEqual(first.body, "In progress → Ready for review")
        XCTAssertEqual(first.source, TaskStatusNotifications.sourceID)
        XCTAssertEqual(first.sourceName, "Tasks")
        XCTAssertEqual(arrivals, [.none, .none])
        sounds.setSound(.glass, for: TaskStatusNotifications.sourceID)
        try change(model, id, "ready_to_check · другие инструкции")
        try change(model, id, "Нужны вы")
        try change(model, id, "Нужны вы")
        try await settle(hub, count: 3)
        XCTAssertEqual(bar.snapshot.counts, [.work: 1, .action: 1])
        XCTAssertEqual(hub.current, other)
        XCTAssertEqual(hub.deadline, deadline)
        XCTAssertEqual(hub.history.map(\.body), ["Ready for review → Needs your action", "In progress → Ready for review", ""])
        XCTAssertEqual(Set(hub.history.map(\.id)).count, 3)
        XCTAssertEqual(NotifyHistoryGroup.grouped(hub.history).map(\.name), ["Tasks", "Other"])
        let duplicate = await hub.receive(first)
        XCTAssertFalse(duplicate)
        XCTAssertEqual(arrivals, [.none, .none, .glass])
        hub.dismiss()
        let live = try XCTUnwrap(hub.current)
        XCTAssertTrue(hub.showingTask)
        XCTAssertEqual(live.id, first.id)
        XCTAssertEqual(live.title, "Ready for review")
        XCTAssertEqual(live.body, "Подсветка Edit")
        XCTAssertEqual(live.resolvedDuration, 3)
        XCTAssertTrue(panel.childWindows?.isEmpty ?? true)
        hub.dismiss()
        XCTAssertEqual(hub.current?.title, "Needs your action")
        XCTAssertEqual(hub.current?.id, hub.history.first?.id)
        XCTAssertTrue(hub.showingTask)
        let restored = LocalNotificationHub(directory: folder)
        await restored.load()
        XCTAssertNil(restored.current)
        XCTAssertEqual(restored.history.map(\.id), hub.history.map(\.id))
        await hub.clear(source: "other")
        XCTAssertEqual(hub.current?.title, "Needs your action")
        await hub.clear(source: TaskStatusNotifications.sourceID)
        XCTAssertNil(hub.deadline)
        XCTAssertFalse(hub.showingTask)
        XCTAssertNil(hub.current)
        XCTAssertTrue(hub.history.isEmpty)
        XCTAssertEqual(bar.snapshot.counts, [.work: 1, .action: 1])
    }

    func testOffCancelsPendingCardsAndLeavesCountersLiveWithoutReplayingOnEnable() async throws {
        var arrivals = 0
        let hub = LocalNotificationHub(directory: folder) { _ in arrivals += 1 }
        let source = TaskStatusNotifications(defaults: defaults, hub: hub)
        let (model, controller, id) = try setup(source)
        defer { controller.dock() }
        let panel = try XCTUnwrap(controller.panel)
        try change(model, id, "На приёмке")
        controller.collapse()
        let bar = try XCTUnwrap(panel.contentView as? TodoCompactBar)
        try await settle(hub, count: 0)
        XCTAssertNil(hub.current)
        try change(model, id, "Нужны вы")
        try change(model, id, "В работе")
        try await settle(hub, count: 2)
        XCTAssertTrue(hub.showingTask)
        source.enabled = false
        XCTAssertNil(hub.current)
        XCTAssertFalse(TaskStatusNotifications(defaults: defaults, hub: hub).enabled)
        try change(model, id, "На приёмке")
        try await settle(hub, count: 2)
        XCTAssertEqual(bar.snapshot.counts, [.work: 1, .review: 1])
        XCTAssertNil(hub.current)
        try change(model, id, "Нужны вы")
        source.enabled = true
        try await settle(hub, count: 2)
        XCTAssertEqual(bar.snapshot.counts, [.work: 1, .action: 1])
        XCTAssertNil(hub.current)
        try change(model, id, "В работе")
        try await settle(hub, count: 3)
        XCTAssertEqual(Set(hub.history.map(\.id)).count, 3)
        XCTAssertEqual(arrivals, 3)
        XCTAssertTrue(hub.showingTask)
        controller.expand(first: nil)
        try change(model, id, "На приёмке")
        controller.dock()
        try change(model, id, "Нужны вы")
        try await settle(hub, count: 3)
        XCTAssertEqual(arrivals, 3)
        XCTAssertNil(hub.current)
    }

    func testClearingBeforeTheArchiveWriteDoesNotRestoreTheEventOrDismissTwice() async throws {
        let hub = LocalNotificationHub(directory: folder) { _ in XCTFail("Cleared event played a sound") }
        let source = TaskStatusNotifications(defaults: defaults, hub: hub)
        let (model, controller, id) = try setup(source)
        defer { controller.dock() }
        let event = TodoCompactNotice(taskID: id, title: "Test", from: "Working", to: "Ready for review")
        source.record([event], visible: .init(rows: model.rows)) { _ in XCTFail("No click") }
        await hub.clear()
        source.enabled = false
        await hub.load()
        XCTAssertTrue(hub.history.isEmpty)
        XCTAssertNil(hub.current)
        XCTAssertFalse(hub.showingTask)
    }

    func testTasksSoundAndSwitchRestoreIndependentlyOfMeetingNotes() async throws {
        let hub = LocalNotificationHub(directory: folder)
        let source = TaskStatusNotifications(defaults: defaults, hub: hub)
        let meetings = MeetingReadyNotifications(defaults: defaults, hub: hub)
        let sounds = NotificationSoundSettings(defaults: defaults)
        source.enabled = false
        sounds.setSound(.pop, for: TaskStatusNotifications.sourceID)
        let saved = try ConfigBackupRegistry.capture(defaults)
        XCTAssertEqual(saved[TaskStatusNotifications.enabledKey], .bool(false))
        source.enabled = true
        sounds.setSound(.none, for: TaskStatusNotifications.sourceID)
        try ConfigBackupRegistry.apply(saved, sections: [.other], to: defaults)
        source.reloadFromDefaults()
        sounds.reloadFromDefaults()
        XCTAssertFalse(source.enabled)
        XCTAssertTrue(meetings.enabled)
        XCTAssertEqual(sounds.sound(for: TaskStatusNotifications.sourceID), .pop)
        XCTAssertEqual(sounds.sound(for: MeetingReadyNotifications.sourceID), .none)
    }

    func testTaskSourcesAndHistoryOffscreen() async throws {
        guard let output = ProcessInfo.processInfo.environment["EXODIA_NOTIFY_RENDER_DIR"] else { return }
        let hub = LocalNotificationHub(directory: folder)
        let source = TaskStatusNotifications(defaults: defaults, hub: hub)
        let (model, controller, id) = try setup(source)
        defer { controller.dock() }
        controller.collapse()
        try change(model, id, "На приёмке")
        try await settle(hub, count: 1)
        let supervisor = NotifyScriptSupervisor(directory: folder, hub: hub)
        let meetings = MeetingReadyNotifications(defaults: defaults, hub: hub)
        for showSources in [true, false] {
            let panel = NotifyHoverPanel(hub: hub, supervisor: supervisor, meetingNotifications: meetings,
                taskNotifications: source, showsSources: showSources, onBack: {})
            let view = NSHostingView(rootView: panel.background(Color(white: 0.13)).environment(\.colorScheme, .dark))
            view.frame = CGRect(x: 0, y: 0, width: 310, height: 305)
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = view
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(80))
            view.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            let name = showSources ? "notify-tasks-sources.png" : "notify-tasks-history.png"
            try image.write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
            XCTAssertFalse(window.isVisible || window.isKeyWindow)
        }
    }
}
