import AppKit
import SwiftUI
import WhytapCaseKit
import XCTest
@testable import Sidekey

@MainActor
final class TodoFilterTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var url: URL { directory.appendingPathComponent("planner.json") }
    private var defaults: UserDefaults { UserDefaults(suiteName: directory.lastPathComponent)! }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: directory.lastPathComponent)
        try? FileManager.default.removeItem(at: directory)
    }

    private func sample() throws -> TodoHoverModel {
        _ = NSApplication.shared
        let store = PlannerStore(url: url)
        let model = TodoHoverModel(store: store)
        model.begin()
        try store.editTasks { nodes in
            _ = try TodoTree.add([
                TodoItem(title: "Edit", status: "На приёмке · проверить строки",
                         children: [TodoItem(title: "Wrap", status: "В работе")]),
                TodoItem(title: "Search", status: "В работе"),
                TodoItem(title: "Agent", status: "Нужно решение"),
                TodoItem(title: "Drop", status: "Ждёт установки")
            ], under: nil, to: &nodes, now: Date(), project: "Whytap")
            _ = try TodoTree.add([TodoItem(title: "Ship", status: "ready_to_check")], under: nil,
                                 to: &nodes, now: Date(), project: "Design")
            _ = try TodoTree.add([TodoItem(title: "Inbox")], under: nil, to: &nodes, now: Date())
        }
        return model
    }

    private func select(_ title: String, on model: TodoHoverModel) throws {
        let menu = TodoFilterButton.menu(for: model)
        let item = try XCTUnwrap(menu.item(withTitle: title))
        XCTAssertTrue(item.isEnabled)
        menu.performActionForItem(at: menu.index(of: item))
    }

    func testSearchFollowsProjectAndStatusButLeavesHistoryAndCountersAlone() throws {
        let model = try sample()
        let inbox = try XCTUnwrap(model.tasks.first { $0.title == "Inbox" })
        model.toggle(inbox.id)
        model.end()
        model.begin()
        let bytes = try Data(contentsOf: url)
        model.draft = "  sH  "
        XCTAssertEqual(model.tasks.map(\.title), ["Ship"])
        model.showingHistory = true
        XCTAssertEqual(model.tasks.map(\.title), ["Inbox"])
        model.showingHistory = false
        XCTAssertEqual(model.tasks.map(\.title), ["Ship"])

        try select("Whytap", on: model)
        XCTAssertTrue(model.tasks.isEmpty)
        model.draft = "wrAP"
        XCTAssertEqual(model.tasks.map(\.title), ["Edit", "Wrap"])
        try select("In progress", on: model)
        XCTAssertTrue(model.tasks.isEmpty, "A child cannot bypass its parent’s status")
        XCTAssertEqual(model.compactSnapshot.counts, [.review: 1, .action: 1, .work: 1])
        try select("Ready for review", on: model)
        XCTAssertEqual(model.rows.map(\.depth), [0, 1])
        model.draft = "   "
        XCTAssertEqual(model.tasks.map(\.title), ["Edit"])
        XCTAssertFalse(model.submit())
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testSearchRevealsNestedStepsWithoutOpeningOrReorderingTheirBranches() throws {
        let model = try sample()
        let roots = model.tasks
        let edit = try XCTUnwrap(roots.first)
        let step = try XCTUnwrap(model.store.addTasks(["Сверить график", "Другая ветка"], under: edit.id).first)
        _ = try model.store.addTasks(["Карточка встречи"], under: step.id)
        _ = try model.store.addTasks(["План встречи"], under: roots[1].id)
        model.toggleOpened(edit.id)
        let original = model.rows
        model.draft = "  ВСТРЕЧИ "
        XCTAssertEqual(model.tasks.map(\.title), ["Edit", "Сверить график", "Карточка встречи", "Search", "План встречи"])
        XCTAssertEqual(model.rows.map(\.depth), [0, 1, 2, 0, 1])
        XCTAssertEqual(model.opened, edit.id)
        model.draft = ""
        XCTAssertEqual(model.rows, original)
    }

    func testReturnAddsEvenWithAnExactMatchAndKeepsTheProject() throws {
        let model = try sample()
        try select("Whytap", on: model)
        let before = model.tasks
        model.draft = "  Edit  "
        let existing = try XCTUnwrap(model.tasks.first)
        XCTAssertEqual(model.tasks.count, 1)
        XCTAssertTrue(model.submit())
        let created = try XCTUnwrap(model.tasks.last)
        XCTAssertNotEqual(existing.id, created.id)
        XCTAssertEqual(created.title, existing.title)
        XCTAssertEqual(created.project, "Whytap")
        XCTAssertEqual(model.lastAddedID, created.id)
        XCTAssertEqual(model.tasks.count, before.count + 1)
        XCTAssertTrue(model.draft.isEmpty)
        XCTAssertFalse(model.submit())
    }

    func testClickingACounterShowsItsTasksAndRetainsAnUnmatchedDraft() throws {
        let model = try sample()
        model.draft = "Write a report"
        XCTAssertTrue(model.tasks.isEmpty)
        model.prioritize(.review)
        XCTAssertEqual(model.tasks.prefix(2).map(\.title), ["Edit", "Ship"])
        XCTAssertEqual(model.draft, "Write a report")
        model.draft = "agent"
        XCTAssertEqual(model.tasks.map(\.title), ["Agent"])
        model.prioritize(.action)
        XCTAssertTrue(model.submit())
        XCTAssertEqual(model.tasks.last?.title, "agent")
    }

    func testNativeMenuCombinesSelectionsAndResetsWithoutWrites() throws {
        let model = try sample()
        let bytes = try Data(contentsOf: url)
        let initial = model.tasks
        let original = TodoFilterButton.menu(for: model)
        XCTAssertFalse(model.filtersActive)
        XCTAssertEqual(original.items.filter { $0.state == .on }.map(\.title), ["All projects", "All statuses"])
        XCTAssertEqual(original.item(withTitle: "Reset filters")?.isEnabled, false)
        XCTAssertFalse(original.items.contains { $0.title == "All tasks" })
        try select("Ready for review", on: model)
        XCTAssertTrue(model.filtersActive)
        XCTAssertEqual(model.tasks.map(\.title), ["Edit", "Ship"])
        try select("Whytap", on: model)
        XCTAssertEqual(model.tasks.map(\.title), ["Edit"])
        XCTAssertEqual(model.filterDescription, "Whytap · Ready for review")
        XCTAssertEqual(TodoFilterButton.menu(for: model).items.filter { $0.state == .on }.map(\.title),
                       ["Whytap", "Ready for review"])
        let edit = try XCTUnwrap(model.rows.first)
        XCTAssertEqual(edit.childCount, 1)
        model.toggleOpened(edit.id)
        XCTAssertEqual(model.tasks.map(\.title), ["Edit", "Wrap"])
        try select("In progress", on: model)
        XCTAssertEqual(model.tasks.map(\.title), ["Search"])
        try select("Needs your action", on: model)
        XCTAssertEqual(model.tasks.map(\.title), ["Agent"])
        try select("Design", on: model)
        XCTAssertTrue(model.tasks.isEmpty)
        try select("All statuses", on: model)
        XCTAssertEqual(model.tasks.map(\.title), ["Ship"])
        try select("No project", on: model)
        XCTAssertEqual(model.tasks.map(\.title), ["Inbox"])
        model.draft = "Existing draft"
        try select("Reset filters", on: model)
        XCTAssertTrue(model.tasks.isEmpty)
        XCTAssertFalse(model.filtersActive)
        XCTAssertEqual(model.draft, "Existing draft")
        model.draft = ""
        XCTAssertEqual(model.tasks, initial)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testHistoryKeepsProjectAndIgnoresActiveStatusAndStaleMenuCannotMove() throws {
        let model = try sample()
        let edit = try XCTUnwrap(model.tasks.first?.id)
        model.toggle(edit)
        let oldMenu = TodoFilterButton.menu(for: model)
        let bytes = try Data(contentsOf: url)
        model.showProjects(.move(edit))
        oldMenu.performActionForItem(at: oldMenu.indexOfItem(withTitle: "Design"))
        XCTAssertEqual(model.picker, .move(edit))
        model.showProjects(nil)
        try select("Whytap", on: model)
        try select("In progress", on: model)
        model.showingHistory = true
        XCTAssertEqual(Set(model.tasks.map(\.title)), ["Edit", "Wrap"])
        XCTAssertNil(TodoFilterButton.menu(for: model).item(withTitle: "In progress"))
        try select("Design", on: model)
        XCTAssertTrue(model.tasks.isEmpty)
        try select("Whytap", on: model)
        model.showingHistory = false
        XCTAssertEqual(model.tasks.map(\.title), ["Search"])
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        try select("New project…", on: model)
        XCTAssertEqual(model.picker, .filter)
        model.projectDraft = "Testing"
        model.createProject()
        XCTAssertEqual(model.filter, .named("Testing"))
        model.draft = "Check scope"
        XCTAssertTrue(model.submit())
        XCTAssertEqual(model.store.archive.tasks.last?.project, "Testing")
    }

    func testEachCompactButtonOverridesStatusOnlyAndChevronRestoresFilter() async throws {
        let model = try sample()
        let bytes = try Data(contentsOf: url)
        try select("Whytap", on: model)
        let project = model.tasks
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
            screens: { [CGRect(x: -22000, y: -22000, width: 1400, height: 1000)] }, present: { _ in })
        controller.detach(from: CGRect(x: -21800, y: -21400, width: 310, height: 290),
                          moving: false, leaveIsland: { model.end() })
        defer { controller.dock() }
        let panel = try XCTUnwrap(controller.panel)
        for group: TodoCompactStatus? in [.review, .work, .action, nil] {
            let other: TodoCompactStatus = group == .review ? .work : .review
            try select(other.title, on: model)
            XCTAssertEqual(model.tasks.count, 1)
            controller.collapse()
            let bar = try XCTUnwrap(panel.contentView as? TodoCompactBar)
            XCTAssertEqual(bar.snapshot.counts, [.action: 1, .review: 1, .work: 1])
            let button = try XCTUnwrap(bar.subviews.compactMap { $0 as? TodoCompactButton }.first { $0.group == group })
            XCTAssertTrue(panel.makeFirstResponder(button))
            let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 1, windowNumber: panel.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            button.keyDown(with: key)
            XCTAssertEqual(model.filter, .named("Whytap"))
            XCTAssertEqual(model.preferredGroup, group)
            XCTAssertEqual(model.statusFilter, group == nil ? other : nil)
            XCTAssertEqual(TodoCompactStatus.classify(model.tasks.first?.status), group ?? other)
            XCTAssertEqual(model.tasks.count, group == nil ? 1 : project.count)
            XCTAssertFalse(panel.isVisible)
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testHeaderClickPresentsMenuAndKeepsTheListInBothHosts() async throws {
        let model = try sample()
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
            screens: { [CGRect(x: -22000, y: -22000, width: 1400, height: 1000)] }, present: { _ in })
        let frame = CGRect(x: -21800, y: -21400, width: 310, height: 290)
        defer { controller.dock() }
        func anchor(in view: NSView) -> TodoFilterAnchor? {
            if let anchor = view as? TodoFilterAnchor { return anchor }
            for child in view.subviews { if let found = anchor(in: child) { return found } }
            return nil
        }
        for detached in [false, true] {
            if detached {
                controller.detach(from: frame, moving: false, leaveIsland: { model.end() })
            }
            let host = NSHostingView(rootView: TodoHoverView(model: model, controller: detached ? nil : controller,
                                                             floating: detached ? controller : nil, onBack: {}))
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else { return XCTFail("No isolated window") }
            try await Task.sleep(for: .milliseconds(90))
            host.layoutSubtreeIfNeeded()
            let trigger = try XCTUnwrap(anchor(in: host))
            let rect = trigger.convert(trigger.bounds, to: nil)
            XCTAssertGreaterThanOrEqual(rect.width, 24)
            var seen: NSMenu?
            trigger.showMenu = { menu, _, _ in seen = menu }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: rect.midX, y: rect.midY),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(80))
            let menu = try XCTUnwrap(seen)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: detached ? "Ready for review" : "Whytap"))
            XCTAssertNil(model.picker)
            XCTAssertEqual(model.filter, .named("Whytap"))
            XCTAssertEqual(model.rows.count, detached ? 1 : 4)
        }
    }
}
