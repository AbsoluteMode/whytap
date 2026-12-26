import XCTest
@testable import WhytapCaseKit

final class TaskHandoffStorageTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { directory.appendingPathComponent("planner-v1.json") }
    private let report: AppControlValue = .object([
        "result": .string("Готово\nСверены продажи."),
        "check": .array([.string("Сверить итоги"), .string("Открыть отчёт")]),
        "skip": .array([.string("Архив")]),
        "html": .string("<details open><summary>Sales</summary>42</details>")
    ])

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func send(_ operation: String, _ args: [String: AppControlValue] = [:]) throws -> [String: AppControlValue] {
        let request = try TodoRequest(operation, args)
        XCTAssertEqual(try TodoRequest(operation, request.arguments), request)
        let response = try PlannerTodoFile.applyOffline(request, at: file)
        return try XCTUnwrap(response.object)
    }

    func testTaskAndPersonalBoardLinksAreIndependentAndOnlyOneRevealsTheReport() throws {
        let batch = try send("todo_add", ["titles": .array([.string("Sales"), .string("Private")]),
                                          "project": .string("Confidential")])
        let rows = try XCTUnwrap(batch["tasks"]?.array)
        let id = try XCTUnwrap(rows.first?.object?["id"])
        let key = try XCTUnwrap(id.string.flatMap(UUID.init(uuidString:)))
        let other = try XCTUnwrap(rows.last?.object?["id"])
        let board = DashLink.board("sales", taskID: key)
        let task = DashLink.task(key)
        let update: [String: AppControlValue] = ["id": id, "dashID": .string("sales"), "handoff": report,
                                                "status": .string("Review")]
        _ = try send("todo_update", ["id": other, "handoff": .object(["result": .string("Unrelated")])])
        for _ in 1...2 {
            let saved = try send("todo_update", update)
            let row = try XCTUnwrap(saved["task"]?.object)
            XCTAssertEqual(row["handoffLink"], .string(task.string))
            XCTAssertEqual(row["dashLink"], .string(board.string))
            XCTAssertNil(row["handoff"])
        }
        let listed = try send("todo_list")
        XCTAssertTrue(try XCTUnwrap(listed["tasks"]?.array).allSatisfy { $0.object?["handoff"] == nil })
        _ = try send("todo_log", ["id": id, "text": .string("Private log")])
        _ = try send("todo_update", ["id": id, "completed": .bool(true), "project": .string("New")])
        let before = try Data(contentsOf: file)
        let targeted = try send("todo_list", ["dashLink": .string(task.string), "includeCompleted": .bool(false)])
        XCTAssertEqual(targeted, ["delivery": .string("file"), "tasks": .array([.object([
            "id": id, "title": .string("Sales"), "handoffLink": .string(task.string), "handoff": report
        ])])])
        let personal = try send("todo_list", ["dashLink": .string(board.string)])
        XCTAssertEqual(personal, ["delivery": .string("file"), "tasks": .array([.object([
            "id": id, "title": .string("Sales"), "dashLink": .string(board.string), "dashID": .string("sales")
        ])])])
        XCTAssertEqual(try Data(contentsOf: file), before)

        _ = try send("todo_update", ["id": id, "handoff": .object(["result": .string("Replaced")])])
        let replaced = try send("todo_list", ["dashLink": .string(task.string)])
        XCTAssertEqual(replaced["tasks"]?.array?.first?.object?["handoff"],
                       .object(["result": .string("Replaced"), "check": .array([]), "skip": .array([])]))
        _ = try send("todo_update", ["id": id, "dashID": .null])
        XCTAssertThrowsError(try send("todo_list", ["dashLink": .string(board.string)]))
        XCTAssertEqual(try send("todo_list", ["dashLink": .string(task.string)]), replaced)
        _ = try send("todo_update", ["id": id, "handoff": .null])
        XCTAssertThrowsError(try send("todo_list", ["dashLink": .string(task.string)]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Monitor").path))
    }

    func testInvalidReportsAndUnboundOrMismatchedLinksFailWithoutChangingTasks() throws {
        let batch = try send("todo_add", ["titles": .array([.string("Review")])])
        let id = try XCTUnwrap(batch["tasks"]?.array?.first?.object?["id"])
        let key = try XCTUnwrap(id.string.flatMap(UUID.init(uuidString:)))
        _ = try send("todo_update", ["id": id, "dashID": .string("first"), "handoff": report])
        let original = try Data(contentsOf: file)
        let invalid: [AppControlValue] = [
            .string("text"), .object([:]), .object(["result": .string(" \n ")]),
            .object(["result": .string("a"), "check": .array([.int(1)])]),
            .object(["result": .string("a"), "skip": .string("skip")]),
            .object(["result": .string("a"), "html": .bool(true)]),
            .object(["result": .string("a"), "unexpected": .string("bad")])
        ]
        for value in invalid {
            XCTAssertThrowsError(try send("todo_update", ["id": id, "title": .string("Changed"), "handoff": value])) {
                XCTAssertEqual(($0 as? PlannerTodoFile.Failure)?.code, "invalid_arguments")
            }
        }
        let malformed: [AppControlValue] = [.null, .bool(true), .string(""), .string("whytap://dash/task/abcdef12"),
                                            .string(DashLink.board("first", taskID: nil).string)]
        for value in malformed {
            XCTAssertThrowsError(try send("todo_list", ["dashLink": value])) {
                XCTAssertEqual(($0 as? PlannerTodoFile.Failure)?.code, "invalid_arguments")
            }
        }
        let unavailable: [DashLink] = [.task(UUID()), .board("second", taskID: key), .board("first", taskID: UUID())]
        for link in unavailable {
            XCTAssertThrowsError(try send("todo_list", ["dashLink": .string(link.string)])) {
                XCTAssertEqual(($0 as? PlannerTodoFile.Failure)?.code, "not_found")
            }
        }
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testMalformedSavedReportPreventsOfflineOverwrite() throws {
        let batch = try send("todo_add", ["titles": .array([.string("Review")])])
        let id = try XCTUnwrap(batch["tasks"]?.array?.first?.object?["id"])
        _ = try send("todo_update", ["id": id, "handoff": .object(["result": .string("unique report")])])
        let raw = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        let broken = Data(raw.replacingOccurrences(of: "unique report", with: "  ").utf8)
        try broken.write(to: file)
        XCTAssertFalse(PlannerTodoFile.isValidArchive(broken))
        XCTAssertThrowsError(try send("todo_update", ["id": id, "title": .string("Changed")]))
        XCTAssertEqual(try Data(contentsOf: file), broken)
    }
}
