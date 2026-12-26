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

    func testHTMLOnlyKeepsTheNonemptyResultRequiredByEarlierArchiveReaders() throws {
        struct PreviousFile: Decodable {
            let result: String
            let html: String
        }
        let file = TodoHandoff(html: "<p>Meeting</p>")
        let bytes = try JSONEncoder().encode(file)
        let old = try JSONDecoder().decode(PreviousFile.self, from: bytes)
        XCTAssertFalse(old.result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertEqual(old.html, file.html)
        XCTAssertEqual(try JSONDecoder().decode(TodoHandoff.self, from: bytes), file)
        let explicit = TodoHandoff(result: old.result, html: old.html)
        XCTAssertEqual(try JSONDecoder().decode(TodoHandoff.self, from: JSONEncoder().encode(explicit)), explicit)
    }

    func testHTMLOnlyArchiveSurvivesAnUnrelatedEditAndKeepsItsTaskLink() throws {
        let key = UUID()
        let link = DashLink.task(key).string
        let html = "<label><input type=checkbox>Verify the export</label>"
        let row: [String: Any] = ["id": key.uuidString, "title": "Review", "completed": false,
                                  "createdAt": 100, "handoff": ["html": html]]
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "tasks": [row], "events": []])
        XCTAssertTrue(PlannerTodoFile.isValidArchive(data))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file)
        let update = try send("todo_update", ["id": .string(key.uuidString), "completed": .bool(true)])
        XCTAssertEqual(update["task"]?.object?["handoffLink"], .string(link))
        let read = try send("todo_list", ["dashLink": .string(link)])
        let content = try XCTUnwrap(read["tasks"]?.array?.first?.object?["handoff"])
        XCTAssertEqual(try TodoHandoff(argument: content), TodoHandoff(html: html))
        XCTAssertNil(content.object?["author"])
        XCTAssertEqual(content.object?["result"], .string(""))
        XCTAssertTrue(PlannerTodoFile.isValidArchive(try Data(contentsOf: file)))
    }

    func testInvalidFeedbackAddressesFailOnInputAndInStorage() throws {
        let sessionID = UUID().uuidString
        let provider = AppControlValue.string("codex")
        let invalid: [AppControlValue] = [
            .null, .string("claude"), .array([]), .object([:]),
            .object(["provider": provider]), .object(["sessionID": .string(sessionID)]),
            .object(["provider": .string("other"), "sessionID": .string(sessionID)]),
            .object(["provider": provider, "sessionID": .bool(true)]),
            .object(["provider": provider, "sessionID": .string(String(sessionID.prefix(8)))]),
            .object(["provider": provider, "sessionID": .string("whytap://dash/task/" + sessionID)]),
            .object(["provider": provider, "sessionID": .string(sessionID + "\n")]),
            .object(["provider": provider, "sessionID": .string(sessionID), "command": .string("ignored")]),
            .object(["provider": provider, "sessionID": .string(sessionID), "url": .string("https://example.invalid")])
        ]
        let batch = try send("todo_add", ["titles": .array([.string("Review")])])
        let id = try XCTUnwrap(batch["tasks"]?.array?.first?.object?["id"])
        _ = try send("todo_update", ["id": id, "handoff": report])
        let original = try Data(contentsOf: file)
        for address in invalid {
            let content = AppControlValue.object(["result": .string("Changed"), "author": address])
            XCTAssertThrowsError(try send("todo_update", ["id": id, "handoff": content])) { error in
                XCTAssertEqual((error as? PlannerTodoFile.Failure)?.code, "invalid_arguments")
            }
            let encoded = try JSONEncoder().encode(content)
            XCTAssertThrowsError(try JSONDecoder().decode(TodoHandoff.self, from: encoded))
        }
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testInvalidReportsAndUnboundOrMismatchedLinksFailWithoutChangingTasks() throws {
        let batch = try send("todo_add", ["titles": .array([.string("Review")])])
        let id = try XCTUnwrap(batch["tasks"]?.array?.first?.object?["id"])
        let key = try XCTUnwrap(id.string.flatMap(UUID.init(uuidString:)))
        _ = try send("todo_update", ["id": id, "dashID": .string("first"), "handoff": report])
        let original = try Data(contentsOf: file)
        let invalid: [AppControlValue] = [
            .string("text"), .object([:]), .object(["result": .string(" \n ")]),
            .object(["html": .string(" \n ")]), .object(["check": .array([.string("Only")])]),
            .object(["result": .null, "html": .string("<p>Export</p>")]),
            .object(["result": .bool(false), "html": .string("<p>Export</p>")]),
            .object(["result": .string("a"), "html": .string("")]),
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
