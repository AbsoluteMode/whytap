import Foundation
import XCTest
import WhytapCaseKit
@testable import Sidekey

@MainActor
final class PlannerLegacyFieldsTests: XCTestCase {
    private typealias Fields = [String: AppControlValue]
    private let id = UUID()
    private let retiredKeys: Set<String> = [
        "dashID", "dashLink", "handoff", "handoffLink", "feedback", "feedbackInbox", "feedbackReply"
    ]

    /// The stored shape from build 2086, independent of any retired Swift types.
    private func legacyFields(_ version: String) -> Fields {
        let author = AppControlValue.object([
            "provider": .string("inbox"), "sessionID": .string(UUID().uuidString), "name": .string("Private inbox")
        ])
        let comment = AppControlValue.object([
            "id": .string(UUID().uuidString), "quote": .string("Private quote"), "text": .string("Private comment")
        ])
        return [
            "dashID": .string("private-board-" + version),
            "handoff": .object([
                "html": .string("<p>Private file \(version)</p>"), "author": author,
                "result": .string("Interactive file"), "generatedResult": .bool(true),
                "check": .array([]), "skip": .array([])
            ]),
            "feedback": .array([.object([
                "id": .string(UUID().uuidString), "revision": .string(version), "author": author,
                "comments": .array([comment]), "state": .string("replied"),
                "reply": .string("Private answer"), "date": .double(801_000_000.25)
            ])])
        ]
    }

    private func writeArchive(_ legacy: Fields, to file: URL) throws {
        var row = legacy
        row["id"] = .string(id.uuidString)
        row["title"] = .string("Review")
        row["createdAt"] = .int(800_000_000)
        row["completed"] = .bool(false)
        let archive = AppControlValue.object(["version": .int(1), "tasks": .array([.object(row)]), "events": .array([])])
        try JSONEncoder().encode(archive).write(to: file, options: .atomic)
    }

    /// Check the persisted JSON directly. A decoder that forgets a field on
    /// both read and write would still pass a comparison of two PlannerTasks.
    private func savedRow(_ file: URL, retaining legacy: Fields) throws -> Fields {
        let data = try Data(contentsOf: file)
        XCTAssertTrue(PlannerTodoFile.isValidArchive(data))
        XCTAssertEqual(try PlannerStore.decodeArchive(data).tasks.first?.id, id)
        let archive = try JSONDecoder().decode(AppControlValue.self, from: data)
        let task = try XCTUnwrap(archive.object?["tasks"]?.array?.first?.object)
        XCTAssertEqual(task.filter { retiredKeys.contains($0.key) }, legacy)
        return task
    }

    private func assertPublicTask(in response: AppControlValue) throws {
        let data = try XCTUnwrap(response.object)
        let row = try XCTUnwrap((data["task"] ?? data["tasks"]?.array?.first)?.object)
        XCTAssertEqual(row["id"], .string(id.uuidString))
        let json = String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
        for key in retiredKeys { XCTAssertFalse(json.contains("\"\(key)\"")) }
        XCTAssertFalse(json.localizedCaseInsensitiveContains("private"))
    }

    private func temporaryFile() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root.appendingPathComponent("planner-v1.json")
    }

    func testLegacyContentStaysOnDiskAcrossTreeAndOfflineEditsButNeverAppearsInResponses() throws {
        let file = try temporaryFile()
        let legacy = legacyFields("v1")
        try writeArchive(legacy, to: file)
        let store = PlannerStore(url: file)
        XCTAssertTrue(store.canWrite)
        var nodes = store.archive.tasks.map(\.node)
        let list = try TodoRequest("todo_list", [:])
        let read = try list.apply(to: &nodes, now: Date())("app")
        try assertPublicTask(in: read)

        let edit = try TodoRequest("todo_update", ["id": .string(id.uuidString), "status": .string("Checked")])
        let reply = try store.editTasks { tasks in try edit.apply(to: &tasks, now: Date()) }
        try assertPublicTask(in: reply("app"))
        XCTAssertEqual(try savedRow(file, retaining: legacy)["status"], .string("Checked"))

        let offline = try TodoRequest("todo_update", ["id": .string(id.uuidString), "completed": .bool(true)])
        let updated = try PlannerTodoFile.applyOffline(offline, at: file)
        try assertPublicTask(in: updated)
        let history = try PlannerTodoFile.listOffline(at: file, includeCompleted: true)
        try assertPublicTask(in: history)
        XCTAssertEqual(try savedRow(file, retaining: legacy)["completed"], .bool(true))
    }

    func testStaleTaskEditorPreservesNewerLegacyContentAndDoesNotRestoreRemovedContent() throws {
        let file = try temporaryFile()
        try writeArchive(legacyFields("v1"), to: file)
        let store = PlannerStore(url: file)
        var editor = try XCTUnwrap(store.archive.tasks.first)

        let newer = legacyFields("v2")
        try writeArchive(newer, to: file)
        editor.title = "Renamed"
        XCTAssertTrue(store.saveTask(editor))
        XCTAssertEqual(try savedRow(file, retaining: newer)["title"], .string("Renamed"))

        try writeArchive([:], to: file)
        editor.title = "Final"
        XCTAssertTrue(store.saveTask(editor))
        XCTAssertEqual(try savedRow(file, retaining: [:])["title"], .string("Final"))
    }

    func testRetiredArgumentsAreRejectedAndAbsentFromMCPSchemas() throws {
        let task = AppControlValue.string(id.uuidString)
        let token = AppControlValue.string(UUID().uuidString)
        let updates: [Fields] = [
            ["id": task, "dashID": .string("weekly")], ["id": task, "dashID": .null],
            ["id": task, "handoff": .object(["html": .string("<p>Report</p>")])],
            ["id": task, "handoff": .null, "status": .string("Keep")],
            ["id": task, "feedbackReply": .object(["batchID": token, "text": .string("Done")])]
        ]
        let reads: [Fields] = [
            ["dashLink": .string("whytap://dash/task/" + id.uuidString)],
            ["dashLink": .string("whytap://dash/board/weekly?task=" + id.uuidString)],
            ["feedbackInbox": .object(["id": task, "inboxID": token])],
            ["feedbackInbox": .null], ["dashLink": .null]
        ]
        for (operation, requests) in [("todo_update", updates), ("todo_list", reads)] {
            for arguments in requests {
                XCTAssertThrowsError(try TodoRequest(operation, arguments)) {
                    XCTAssertEqual(($0 as? PlannerTodoFile.Failure)?.code, "invalid_arguments")
                }
            }
            let tool = try XCTUnwrap(AppControlMCPServer.tools.first {
                $0.object?["name"] == .string("whytap_" + operation)
            })
            let fields = try XCTUnwrap(tool.object?["inputSchema"]?.object?["properties"]?.object)
            XCTAssertTrue(retiredKeys.isDisjoint(with: fields.keys))
        }
    }
}
