import AppKit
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

    func testModelCombinesAndResetsFiltersWithoutWrites() throws {
        let model = try sample()
        let bytes = try Data(contentsOf: url)
        let initial = model.tasks
        XCTAssertFalse(model.filtersActive)
        XCTAssertEqual(model.filter, .all)
        XCTAssertNil(model.statusFilter)
        model.draft = "Existing draft"
        model.applyFilters(project: model.filter, status: .review)
        XCTAssertTrue(model.filtersActive)
        XCTAssertEqual(model.tasks.map(\.title), ["Edit", "Ship"])
        model.applyFilters(project: .named("Whytap"), status: model.statusFilter)
        XCTAssertEqual(model.tasks.map(\.title), ["Edit"])
        XCTAssertEqual(model.filterDescription, "Whytap · Ready for review")
        XCTAssertEqual(model.filter, .named("Whytap"))
        XCTAssertEqual(model.statusFilter, .review)
        let edit = try XCTUnwrap(model.rows.first)
        XCTAssertEqual(edit.childCount, 1)
        model.toggleOpened(edit.id)
        XCTAssertEqual(model.tasks.map(\.title), ["Edit", "Wrap"])
        XCTAssertEqual(model.listRows.map(\.id), [edit.id])
        model.applyFilters(project: model.filter, status: .work)
        XCTAssertEqual(model.tasks.map(\.title), ["Search"])
        model.applyFilters(project: model.filter, status: .action)
        XCTAssertEqual(model.tasks.map(\.title), ["Agent"])
        model.applyFilters(project: .named("Design"), status: model.statusFilter)
        XCTAssertTrue(model.tasks.isEmpty)
        model.applyFilters(project: model.filter, status: nil)
        XCTAssertEqual(model.tasks.map(\.title), ["Ship"])
        model.applyFilters(project: .unassigned, status: model.statusFilter)
        XCTAssertEqual(model.tasks.map(\.title), ["Inbox"])
        model.applyFilters(project: .all, status: nil)
        XCTAssertEqual(model.tasks, initial)
        XCTAssertFalse(model.filtersActive)
        XCTAssertEqual(model.draft, "Existing draft")
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testHistoryIgnoresStatusAndFilterChangesCannotMoveTasks() throws {
        let model = try sample()
        let edit = try XCTUnwrap(model.tasks.first?.id)
        model.toggle(edit)
        let bytes = try Data(contentsOf: url)
        model.showProjects(.move(edit))
        model.applyFilters(project: .named("Design"), status: nil)
        XCTAssertEqual(model.filter, .all)
        XCTAssertEqual(model.picker, .move(edit))
        model.showProjects(nil)
        model.applyFilters(project: .named("Whytap"), status: model.statusFilter)
        model.applyFilters(project: model.filter, status: .work)
        model.showingHistory = true
        XCTAssertEqual(Set(model.tasks.map(\.title)), ["Edit", "Wrap"])
        XCTAssertEqual(model.listRows.map(\.id), [edit])
        XCTAssertEqual(model.statusFilter, .work)
        XCTAssertEqual(model.filterDescription, "Whytap")
        model.applyFilters(project: .named("Design"), status: model.statusFilter)
        XCTAssertTrue(model.tasks.isEmpty)
        model.applyFilters(project: .named("Whytap"), status: model.statusFilter)
        model.showingHistory = false
        XCTAssertEqual(model.tasks.map(\.title), ["Search"])
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        model.showProjects(.filter)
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
        model.applyFilters(project: .named("Whytap"), status: model.statusFilter)
        let project = model.tasks
        let controller = TodoFloatingController(model: model, defaults: defaults, screenshotProtected: { false },
            screens: { [CGRect(x: -22000, y: -22000, width: 1400, height: 1000)] }, present: { _ in })
        controller.detach(from: CGRect(x: -21800, y: -21400, width: 310, height: 290),
                          moving: false, leaveIsland: { model.end() })
        defer { controller.dock() }
        let panel = try XCTUnwrap(controller.panel)
        for group: TodoCompactStatus? in [.review, .work, .action, nil] {
            let other: TodoCompactStatus = group == .review ? .work : .review
            model.applyFilters(project: model.filter, status: other)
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

    func testRenamingVisibleRootKeepsHiddenStepsAndProjectStatusOnDisk() throws {
        let model = try sample()
        let root = try XCTUnwrap(model.listRows.first?.task)
        let before = PlannerStore(url: url).archive.tasks
        let step = try XCTUnwrap(before.first { $0.parentID == root.id })
        XCTAssertFalse(model.listRows.contains { $0.id == step.id })
        model.beginEditing(.title(root.id))
        model.editor?.text = "Revise the draft"
        XCTAssertTrue(model.commitEditor())
        XCTAssertNil(model.opened)
        let after = PlannerStore(url: url).archive.tasks
        XCTAssertEqual(after.map(\.id), before.map(\.id))
        XCTAssertEqual(after.filter { $0.id != root.id }, before.filter { $0.id != root.id })
        let renamed = try XCTUnwrap(after.first { $0.id == root.id })
        XCTAssertEqual(renamed.title, "Revise the draft")
        XCTAssertEqual(renamed.project, root.project)
        XCTAssertEqual(renamed.status, root.status)
        XCTAssertFalse(renamed.completed)
    }
}
