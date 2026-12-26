import XCTest
import WhytapCaseKit
@testable import Sidekey

@MainActor
final class TaskHandoffAppControlTests: XCTestCase {
    func testReportPersistsAcrossAgentEditsHistoryAndStaleEditorWhileBoardRemainsSeparate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("planner.json")
        let store = PlannerStore(url: file)
        let controller = AppControlController(planner: { store })
        var original = PlannerTask(title: "Review", dashID: "personal")
        let id = AppControlValue.string(original.id.uuidString)
        XCTAssertTrue(store.saveTask(original))
        let report: AppControlValue = .object(["result": .string("First"), "check": .array([.string("Totals")])])
        let response = await controller.handle(AppControlRequest("todo_update", arguments: ["id": id, "handoff": report]))
        let row = try XCTUnwrap(response.data.object?["task"]?.object)
        XCTAssertNil(row["handoff"])
        let link = try XCTUnwrap(row["handoffLink"])
        XCTAssertEqual(link, .string(DashLink.task(original.id).string))
        let first = try XCTUnwrap(store.archive.tasks.first?.handoff)
        XCTAssertEqual(first, TodoHandoff(result: "First", check: ["Totals"]))
        let offline = try TodoRequest("todo_update", [
            "id": id, "handoff": .object(["result": .string("New"), "html": .string("<b>Report</b>")])
        ])
        _ = try PlannerTodoFile.applyOffline(offline, at: file)
        XCTAssertFalse(store.removeHandoff(for: original.id, replacing: first))
        original.title = "New title"
        XCTAssertTrue(store.saveTask(original))
        XCTAssertTrue(store.setDash("second", for: original.id, replacing: "personal"))
        XCTAssertTrue(store.setCompleted(original.id, true))
        let reopened = PlannerStore(url: file)
        let latest = try XCTUnwrap(reopened.archive.tasks.first)
        XCTAssertEqual(latest.handoff, TodoHandoff(result: "New", html: "<b>Report</b>"))
        XCTAssertTrue(latest.completed)
        XCTAssertEqual(latest.dashID, "second")
        let read = AppControlRequest("todo_list", arguments: ["dashLink": link])
        let targeted = await controller.handle(read)
        let result = try XCTUnwrap(targeted.data.object?["tasks"]?.array?.first?.object)
        XCTAssertEqual(result["title"], .string("New title"))
        XCTAssertEqual(result["handoff"]?.object?["html"], .string("<b>Report</b>"))
        XCTAssertNil(result["dashID"])
        XCTAssertTrue(reopened.removeHandoff(for: original.id, replacing: try XCTUnwrap(latest.handoff)))
        XCTAssertTrue(store.saveTask(latest))
        XCTAssertNil(PlannerStore(url: file).archive.tasks.first?.handoff)
        XCTAssertEqual(store.archive.tasks.first?.dashID, "second")
        let missing = await controller.handle(read)
        XCTAssertFalse(missing.ok)
        XCTAssertEqual(missing.data.object?["code"], .string("not_found"))
    }
}
