import XCTest
@testable import WhytapCaseKit

final class HandoffReplyTests: XCTestCase {
    private struct ClosedApp: CaseBrokerCalling {
        func send(_ request: CaseBrokerRequest) throws -> CaseBrokerResponse {
            throw CaseBrokerClientError.unavailable
        }
    }

    private let task = UUID()
    private let text = "Private answer\nВторая строка"
    private let report = TodoHandoff(html: "<p>Ready</p>")

    private func batch(_ state: HandoffBatch.State) -> HandoffBatch {
        HandoffBatch(revision: "v1", author: HandoffAuthor(provider: .claude, sessionID: UUID()),
                     comments: [.init(quote: "Private quote", text: "Private question")], state: state)
    }

    func testInboxRequiresBothFullUUIDsAndRejectsEveryOtherField() throws {
        let key = UUID()
        let request = TodoRequest.inbox(id: task, inboxID: key)
        XCTAssertFalse(request.mutates)
        XCTAssertEqual(request.operation, "todo_list")
        XCTAssertEqual(try TodoRequest(request.operation, request.arguments), request)
        let id = AppControlValue.string(task.uuidString)
        let inbox = AppControlValue.string(key.uuidString)
        let address = AppControlValue.object(["id": id, "inboxID": inbox])
        let invalid: [[String: AppControlValue]] = [
            ["feedbackInbox": .null], ["feedbackInbox": .object(["id": id])],
            ["feedbackInbox": .object(["inboxID": inbox])],
            ["feedbackInbox": .object(["id": .string(String(task.uuidString.prefix(8))), "inboxID": inbox])],
            ["feedbackInbox": .object(["id": id, "inboxID": .string(String(key.uuidString.prefix(8)))])],
            ["feedbackInbox": .object(["id": id, "inboxID": inbox, "test": .null])],
            ["feedbackInbox": address, "includeCompleted": .bool(false)],
            ["feedbackInbox": address, "dashLink": .string(DashLink.task(task).string)]
        ]
        for args in invalid { XCTAssertThrowsError(try TodoRequest("todo_list", args)) }
        let tool = try XCTUnwrap(AppControlMCPServer.tools.compactMap(\.object).first {
            $0["name"] == .string("whytap_todo_list")
        })
        let schema = tool["inputSchema"]?.object?["properties"]?.object?["feedbackInbox"]?.object
        XCTAssertEqual(schema?["required"], .array([.string("id"), .string("inboxID")]))
    }

    func testInboxSelectsOnlyPreviouslySentBatchesForThisTaskAndRecipient() throws {
        let owner = HandoffAuthor(provider: .inbox, sessionID: UUID(), name: "QA")
        let next = HandoffAuthor(provider: .inbox, sessionID: UUID(), name: "QA")
        let sameID = HandoffAuthor(provider: .codex, sessionID: owner.sessionID)
        let sent = HandoffBatch(revision: "v1", author: owner,
                                comments: [.init(quote: "Quote", text: "Check"), .init(text: "Also")], state: .queued)
        func hidden(_ author: HandoffAuthor?, _ state: HandoffBatch.State) -> HandoffBatch {
            HandoffBatch(revision: "Hidden", author: author, comments: [.init(text: "Private")], state: state)
        }
        let excluded: [HandoffBatch.State] = [.draft, .approved, .accepted, .sending, .uncertain, .unavailable]
        let batches = excluded.map { hidden(owner, $0) } + [hidden(next, .queued), hidden(sameID, .queued), hidden(nil, .queued)]
        let file = TodoHandoff(result: "Private file", author: owner)
        var nodes = [TodoNode(id: task, title: "Review", completed: true, handoff: file, feedback: batches),
                     TodoNode(title: "Other task", handoff: file, feedback: [hidden(owner, .queued)])]
        let request = TodoRequest.inbox(id: task, inboxID: owner.sessionID)
        func read() throws -> AppControlValue { try request.apply(to: &nodes, now: Date())("app") }
        XCTAssertEqual(try read(), .object(["delivery": .string("app"), "feedback": .array([])]))
        nodes[0].feedback?.append(sent)
        nodes[0].handoff = TodoHandoff(result: "Replacement", author: next)
        var visible: [String: AppControlValue] = [
            "batchID": .string(sent.id.uuidString), "revision": .string("v1"), "state": .string("queued"),
            "comments": .array([.object(["text": .string("Check"), "quote": .string("Quote")]),
                                .object(["text": .string("Also")])])
        ]
        XCTAssertEqual(try read(), .object(["delivery": .string("app"), "feedback": .array([.object(visible)])]))
        _ = try TodoRequest.reply(id: task, batchID: sent.id, text: text).apply(to: &nodes, now: Date())("app")
        visible["state"] = .string("replied")
        visible["reply"] = .string(text)
        XCTAssertEqual(try read(), .object(["delivery": .string("app"), "feedback": .array([.object(visible)])]))
        let missing = TodoRequest.inbox(id: UUID(), inboxID: owner.sessionID)
        let incorrect = TodoRequest.inbox(id: task, inboxID: UUID())
        var failure: PlannerTodoFile.Failure?
        XCTAssertThrowsError(try missing.apply(to: &nodes, now: Date())("app")) { failure = $0 as? PlannerTodoFile.Failure }
        XCTAssertEqual(failure?.code, "not_found")
        XCTAssertThrowsError(try incorrect.apply(to: &nodes, now: Date())("app")) {
            XCTAssertEqual($0 as? PlannerTodoFile.Failure, failure)
        }
        nodes[0].handoff = nil
        XCTAssertThrowsError(try read()) { XCTAssertEqual($0 as? PlannerTodoFile.Failure, failure) }
    }

    func testInboxCLIReadsTheKeyOnlyFromStdinAndTaskLinksNeverExposeIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("planner-v1.json")
        let added = try PlannerTodoFile.addOffline(["Review"], to: file)
        let id = try XCTUnwrap(added.object?["tasks"]?.array?.first?.object?["id"]?.string)
        let uuid = try XCTUnwrap(UUID(uuidString: id))
        let owner = HandoffAuthor(provider: .inbox, sessionID: UUID(), name: "Editor")
        let report = TodoHandoff(html: "<p>Review</p>", author: owner)
        let update = try TodoRequest("todo_update", ["id": .string(id), "handoff": report.value])
        _ = try PlannerTodoFile.applyOffline(update, at: file)
        let saved = try Data(contentsOf: file)
        let command = TodoCommand(client: ClosedApp(), fileURL: file)
        let input = #"{"inboxID":"\#(owner.sessionID.uuidString)"}"#
        func run(_ args: [String], stdin: String = "", exit: Int32 = 0) throws -> AppControlValue {
            var line: String? = stdin
            var output = ""
            let status = command.run(args: args, readLine: {
                defer { line = nil }
                return line
            }, write: { output = $0 })
            XCTAssertEqual(status, exit)
            XCTAssertFalse(output.localizedCaseInsensitiveContains(owner.sessionID.uuidString))
            return try JSONDecoder().decode(AppControlResponse.self, from: Data(output.utf8)).data
        }
        let args = ["feedback", id, "--json"]
        XCTAssertEqual(command.run(args: args + [input], readLine: { nil }, write: { _ in }), 2)
        XCTAssertEqual(try run(args + ["-"], stdin: input), .object(["delivery": .string("file"), "feedback": .array([])]))
        let extra = #"{"inboxID":"\#(owner.sessionID.uuidString)","id":"\#(id)"}"#
        _ = try run(args + ["-"], stdin: extra, exit: 2)
        _ = try run(["list"])
        let linked = try run(["list", "--dash-link", DashLink.task(uuid).string])
        let content = try XCTUnwrap(linked.object?["tasks"]?.array?.first?.object?["handoff"]?.object)
        XCTAssertNil(content["author"])
        XCTAssertEqual(content["html"], .string("<p>Review</p>"))
        XCTAssertEqual(try Data(contentsOf: file), saved)
    }

    func testReplyRequiresFullIDsAndExclusiveFields() throws {
        let id = task.uuidString.lowercased()
        let key = UUID().uuidString.lowercased()
        let fields: [String: AppControlValue] = ["batchID": .string(key), "text": .string(text)]
        let reply = AppControlValue.object(fields)
        let request = try TodoRequest("todo_update", ["id": .string(id), "feedbackReply": reply])
        XCTAssertEqual(request.operation, "todo_update")
        XCTAssertTrue(request.mutates)
        XCTAssertEqual(try TodoRequest(request.operation, request.arguments), request)
        XCTAssertThrowsError(try TodoRequest("todo_update", ["id": .string(String(id.prefix(8))), "feedbackReply": reply]))
        XCTAssertThrowsError(try TodoRequest("todo_update", ["id": .string(id), "feedbackReply": reply, "handoff": .null]))
        XCTAssertThrowsError(try TodoRequest("todo_update", ["id": .string(id), "feedback": .array([])]))
        XCTAssertThrowsError(try TodoRequest("todo_add", ["tasks": .array([
            .object(["title": .string("Extra"), "feedback": .array([])])])]))
        let invalid: [AppControlValue] = [
            .null, .object([:]), .object(["batchID": .string(key)]),
            .object(["batchID": .string(String(key.prefix(8))), "text": .string(text)]),
            .object(["batchID": .string(key + "\n"), "text": .string(text)]),
            .object(["batchID": .string(key), "text": .string(" \n\t")]),
            .object(["batchID": .string(key), "text": .bool(false)]),
            .object(["batchID": .string(key), "text": .string(text), "state": .string("accepted")])
        ]
        for value in invalid {
            XCTAssertThrowsError(try TodoRequest("todo_update", ["id": .string(id), "feedbackReply": value]))
        }
    }

    func testOnlyTheAddressedTaskAndSentBatchCanReceiveOneReply() throws {
        let other = batch(.accepted)
        var nodes = [TodoNode(id: task, title: "Review", handoff: report, feedback: [other]),
                     TodoNode(title: "Review", handoff: report, feedback: [batch(.accepted)])]
        let allowed: [HandoffBatch.State] = [.sending, .queued, .accepted, .uncertain]
        for state in allowed + [.draft, .unavailable, .approved] {
            let target = batch(state)
            nodes[0].feedback = [other, target]
            let before = nodes
            let request = TodoRequest.reply(id: task, batchID: target.id, text: text)
            let wrongTask = TodoRequest.reply(id: nodes[1].id, batchID: target.id, text: text)
            XCTAssertThrowsError(try wrongTask.apply(to: &nodes, now: Date())("app"))
            nodes[0].handoff = nil
            XCTAssertThrowsError(try request.apply(to: &nodes, now: Date())("app"))
            nodes[0].handoff = report
            XCTAssertEqual(nodes, before)
            guard allowed.contains(state) else {
                XCTAssertThrowsError(try request.apply(to: &nodes, now: Date())("app"))
                XCTAssertEqual(nodes, before)
                continue
            }
            var expected = before
            expected[0].feedback?[1].state = .replied
            expected[0].feedback?[1].reply = text
            let answer = try request.apply(to: &nodes, now: Date())("app")
            XCTAssertEqual(nodes, expected)
            XCTAssertEqual(try request.apply(to: &nodes, now: Date())("app"), answer)
            let conflict = TodoRequest.reply(id: task, batchID: target.id, text: "A replacement")
            XCTAssertThrowsError(try conflict.apply(to: &nodes, now: Date())("app")) { error in
                XCTAssertEqual((error as? PlannerTodoFile.Failure)?.code, "already_replied")
            }
            XCTAssertEqual(nodes, expected)
        }
    }

    func testOfflineCLIAndMCPKeepFeedbackPrivateAcrossReplacementAndClearItOnDetach() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("planner-v1.json")
        let owner = HandoffAuthor(provider: .inbox, sessionID: UUID(), name: "Editor")
        let first = HandoffBatch(revision: "v1", author: owner, comments: [.init(text: "Private question")], state: .queued)
        let second = batch(.accepted), draft = batch(.draft)
        let items = [first, second, draft]
        let row: [String: Any] = [
            "id": task.uuidString, "title": "Review", "completed": false, "createdAt": 100,
            "dashID": "weekly", "handoff": ["html": "<p>v1</p>"],
            "feedback": try JSONSerialization.jsonObject(with: JSONEncoder().encode(items))
        ]
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "tasks": [row], "events": []])
        XCTAssertTrue(PlannerTodoFile.isValidArchive(data))
        try data.write(to: file)
        func stored() throws -> [HandoffBatch]? {
            let rows = try XCTUnwrap(PlannerTodoFile.readRaw(file)["tasks"] as? [[String: Any]])
            return try XCTUnwrap(PlannerTodoFile.nodes(rows).first).feedback
        }
        func checkPrivate(_ output: String) {
            for secret in ["Private question", "Private quote", "Private answer", "feedback", "batchID", owner.sessionID.uuidString]
                + items.map({ $0.id.uuidString }) {
                XCTAssertFalse(output.localizedCaseInsensitiveContains(secret))
            }
        }
        func send(_ request: TodoRequest) throws {
            let result = try PlannerTodoFile.applyOffline(request, at: file)
            checkPrivate(String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
        }

        let command = TodoCommand(client: ClosedApp(), fileURL: file)
        let args = ["reply", task.uuidString, first.id.uuidString, "--text", text]
        XCTAssertEqual(command.run(args: args, write: checkPrivate), 0)
        let saved = try Data(contentsOf: file)
        XCTAssertEqual(command.run(args: args, write: checkPrivate), 0)
        XCTAssertEqual(try Data(contentsOf: file), saved)

        let tool = try XCTUnwrap(AppControlMCPServer.tools.compactMap(\.object).first {
            $0["name"] == .string("whytap_todo_update")
        })
        let schema = tool["inputSchema"]?.object?["properties"]?.object?["feedbackReply"]?.object
        XCTAssertEqual(schema?["required"], .array([.string("batchID"), .string("text")]))
        let server = AppControlMCPServer(todo: command.respond, call: { _ in
            XCTFail("Unexpected app launch")
            return .success(.null)
        })
        func mcp(_ request: TodoRequest) throws -> [String: AppControlValue] {
            let message: AppControlValue = .object([
                "jsonrpc": .string("2.0"), "id": .int(1), "method": .string("tools/call"),
                "params": .object(["name": .string("whytap_" + request.operation), "arguments": .object(request.arguments)])
            ])
            let line = String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
            let response = try XCTUnwrap(server.handle(line: line))
            if request.mutates { checkPrivate(response) }
            XCTAssertFalse(response.localizedCaseInsensitiveContains(owner.sessionID.uuidString))
            let result = try JSONDecoder().decode(AppControlValue.self, from: Data(response.utf8)).object?["result"]?.object
            XCTAssertEqual(result?["isError"], .bool(false))
            return try XCTUnwrap(result?["structuredContent"]?.object?["data"]?.object)
        }
        let request = TodoRequest.reply(id: task, batchID: second.id, text: text)
        _ = try mcp(request)
        let inbox = try mcp(.inbox(id: task, inboxID: owner.sessionID))["feedback"]?.array
        XCTAssertEqual(inbox?.count, 1)
        XCTAssertEqual(inbox?.first?.object?["batchID"], .string(first.id.uuidString))
        XCTAssertEqual(inbox?.first?.object?["reply"], .string(text))
        var expected = items
        for index in 0...1 {
            expected[index].state = .replied
            expected[index].reply = text
        }
        XCTAssertEqual(try stored(), expected)
        try send(.list(includeCompleted: false))
        try send(.list(includeCompleted: true, dashLink: .task(task)))
        try send(.list(includeCompleted: false, dashLink: .board("weekly", taskID: task)))
        try send(.log(id: task.uuidString, text: "Updated", source: nil, from: nil))
        try send(TodoRequest("todo_update", ["id": .string(task.uuidString), "completed": .bool(true),
                                            "handoff": .object(["html": .string("<p>v2</p>")])]))
        try send(.list(includeCompleted: true))
        XCTAssertEqual(try stored(), expected)
        try send(TodoRequest("todo_update", ["id": .string(task.uuidString), "handoff": .null]))
        XCTAssertNil(try stored())
        XCTAssertThrowsError(try send(request))
    }
}
