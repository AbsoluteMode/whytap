import AppKit
import SwiftUI
import XCTest
import WhytapCaseKit
@testable import Sidekey

@MainActor
final class TodoProjectTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var url: URL { folder.appendingPathComponent("planner.json") }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func create(_ name: String, on model: TodoHoverModel) {
        model.showProjects(.filter)
        model.projectDraft = name
        model.createProject()
    }

    func testProjectsScopeLegacyTasksHistoryAndTheLiveEditorAcrossHosts() throws {
        let store = PlannerStore(url: url)
        let legacy = PlannerTask(title: "Earlier", completed: true)
        var archive = PlannerStore.Archive()
        archive.tasks = [legacy, PlannerTask(title: "Another")]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(archive)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("project"))
        try data.write(to: url)
        let model = TodoHoverModel(store: store)
        model.begin()
        XCTAssertEqual(model.filter, .all)
        XCTAssertEqual(model.tasks.map(\.title), ["Another"])
        let old = try XCTUnwrap(model.tasks.first?.id)
        model.draft = "Pending draft"
        create("  Alpha ", on: model)
        XCTAssertEqual(model.draft, "Pending draft")
        XCTAssertTrue(model.tasks.isEmpty)
        XCTAssertTrue(model.submit())
        let parent = try XCTUnwrap(model.tasks.first?.id)
        model.beginEditing(.subtask(parent: parent))
        model.editor?.text = "Step"
        XCTAssertTrue(model.commitEditor())
        XCTAssertEqual(model.tasks.compactMap(\.project), ["Alpha", "Alpha"])
        create("Beta", on: model)
        XCTAssertEqual(store.projects, ["Alpha", "Beta"])
        XCTAssertTrue(model.tasks.isEmpty)
        model.chooseProject(.unassigned)
        XCTAssertEqual(model.tasks.map(\.id), [old])
        model.showProjects(.move(old))
        model.chooseProject(.named("Beta"))
        XCTAssertTrue(model.tasks.isEmpty)
        model.chooseProject(.named("Alpha"))
        model.toggle(parent)
        model.showingHistory = true
        XCTAssertEqual(Set(model.tasks.map(\.title)), ["Pending draft", "Step"])
        model.showProjects(.move(parent))
        model.chooseProject(.named("Beta"))
        XCTAssertTrue(model.tasks.isEmpty)
        model.chooseProject(.named("Beta"))
        XCTAssertEqual(model.tasks.count, 2)
        model.detach()
        model.returnToIsland()
        model.begin()
        XCTAssertEqual(model.filter, .named("Beta"))
        XCTAssertTrue(model.showingHistory)
        let restored = TodoHoverModel(store: PlannerStore(url: url))
        restored.begin()
        XCTAssertEqual(restored.store.projects, ["Alpha", "Beta"])
        restored.chooseProject(.named("Beta"))
        restored.showingHistory = true
        restored.toggle(parent)
        XCTAssertTrue(restored.tasks.isEmpty)
        restored.showingHistory = false
        XCTAssertEqual(Set(restored.tasks.map(\.id)), [old, parent])
        restored.chooseProject(.unassigned)
        restored.showingHistory = true
        XCTAssertEqual(restored.tasks, [legacy])
    }

    func testAgentUpdatesLivePanelAndStaleStorePreservesNewProject() async throws {
        let store = PlannerStore(url: url)
        let model = TodoHoverModel(store: store)
        model.begin()
        create("Whytap", on: model)
        let controller = AppControlController(planner: { store })
        let add = await controller.handle(AppControlRequest("todo_add", arguments: [
            "titles": .array([.string("Test export")]), "project": .string("whytap")]))
        XCTAssertTrue(add.ok)
        XCTAssertEqual(model.tasks.map(\.title), ["Test export"])
        let id = try XCTUnwrap(model.tasks.first?.id)
        _ = try PlannerTodoFile.applyOffline(TodoRequest("todo_add", [
            "project": .string("Design"), "titles": .array([.string("Test export")])]), at: url)
        let update = await controller.handle(AppControlRequest("todo_update", arguments: [
            "id": .string(id.uuidString), "status": .string("Testing"), "project": .string("design")]))
        XCTAssertTrue(update.ok)
        XCTAssertTrue(model.tasks.isEmpty)
        let listing = await controller.handle(AppControlRequest("todo_list"))
        XCTAssertEqual(listing.data.object?["projects"], .array([.string("Whytap"), .string("Design")]))
        model.chooseProject(.named("Design"))
        XCTAssertEqual(model.tasks.count, 2)
        XCTAssertEqual(model.tasks.first { $0.id == id }?.status, "Testing")
        XCTAssertEqual(PlannerStore(url: url).archive, store.archive)
    }

    func testRejectedProjectKeepsDraftAndOldArchive() throws {
        var fail = false
        let store = PlannerStore(url: url, write: { data, url in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url)
        })
        let model = TodoHoverModel(store: store)
        model.begin()
        create("Work", on: model)
        create("work", on: model)
        XCTAssertEqual(store.projects, ["Work"])
        create("   ", on: model)
        XCTAssertNotNil(model.validationMessage)
        fail = true
        create("Other", on: model)
        XCTAssertEqual(model.projectDraft, "Other")
        XCTAssertEqual(model.picker, .filter)
        XCTAssertEqual(model.filter, .named("Work"))
        XCTAssertEqual(PlannerStore(url: url).projects, ["Work"])
    }
}
