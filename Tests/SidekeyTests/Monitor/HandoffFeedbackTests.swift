import Foundation
import WhytapCaseKit
import XCTest
@testable import Sidekey

@MainActor
final class HandoffFeedbackTests: XCTestCase {
    private actor Transport {
        private var receipts: [FeedbackReceipt]
        private(set) var calls: [(author: HandoffAuthor, id: UUID, message: String)] = []

        init(_ receipts: [FeedbackReceipt]) { self.receipts = receipts }

        func submit(_ author: HandoffAuthor, _ id: UUID, _ message: String) -> FeedbackReceipt {
            calls.append((author, id, message))
            guard !receipts.isEmpty else {
                XCTFail("Unexpected delivery")
                return .unavailable
            }
            return receipts.removeFirst()
        }
    }

    private func archive(author: HandoffAuthor?) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("planner.json")
        let snapshot = TodoHandoff(html: "<p>Header</p><p>Footer</p>", author: author)
        let planner = PlannerStore(url: file)
        XCTAssertTrue(planner.saveTask(PlannerTask(title: "Review export", handoff: snapshot)))
        return file
    }

    private func open(_ file: URL, transport: Transport? = nil) throws -> HandoffFeedback {
        let store = PlannerStore(url: file)
        let task = try XCTUnwrap(store.archive.tasks.first)
        let report = try XCTUnwrap(task.handoff)
        return HandoffFeedback(taskID: task.id, snapshot: report, planner: store, notify: {}) { author, id, text, _ in
            guard let transport else {
                XCTFail("A local operation tried to contact a session")
                return .unavailable
            }
            return await transport.submit(author, id, text)
        }
    }

    private func replace(_ file: URL, id: UUID, with report: TodoHandoff) throws {
        // Another writer updates the archive without refreshing the open review.
        let writer = PlannerStore(url: file)
        try writer.editTasks { nodes in
            try TodoTree.update(id, handoff: .set(report), in: &nodes, now: Date())
        }
    }

    private func assertPrivate(_ secrets: [String], file: URL, task: UUID) throws {
        for link in [nil, DashLink.task(task)] {
            let output = try PlannerTodoFile.applyOffline(.list(includeCompleted: true, dashLink: link), at: file)
            let row = try XCTUnwrap(output.object?["tasks"]?.array?.first?.object)
            XCTAssertEqual(row["id"], .string(task.uuidString))
            XCTAssertNil(row["feedback"])
            let serialized = String(decoding: try JSONEncoder().encode(output), as: UTF8.self)
            for value in secrets { XCTAssertFalse(serialized.localizedCaseInsensitiveContains(value)) }
        }
    }

    func testTwoQuotesPersistAndSendOnceAcrossReviewers() async throws {
        let author = HandoffAuthor(provider: .codex, sessionID: UUID())
        let file = try archive(author: author)
        let transport = Transport([.replied("  Updated both.\n")])
        let first = try open(file, transport: transport)
        XCTAssertTrue(first.add("  Align title  ", quote: " Header "))
        let partial = try XCTUnwrap(first.draft)
        let second = try open(file, transport: transport)
        XCTAssertEqual(second.draft, partial)
        XCTAssertTrue(second.add("Keep the date\non one line", quote: "Footer"))
        let draft = try XCTUnwrap(second.draft)
        XCTAssertEqual(draft.id, partial.id)
        XCTAssertEqual(draft.comments.map(\.text), ["Align title", "Keep the date\non one line"])
        XCTAssertEqual(draft.comments.compactMap(\.quote), ["Header", "Footer"])
        try assertPrivate(["Align title", "Keep the date", draft.id.uuidString], file: file, task: second.taskID)

        XCTAssertNil(first.send(partial), "A changed draft must be reviewed again")
        let send = try XCTUnwrap(second.send(draft))
        XCTAssertTrue(second.pending)
        XCTAssertEqual(try open(file).batches.first?.state, .sending)
        XCTAssertNil(second.send(draft))
        XCTAssertNil(first.send(draft))
        await send.value

        let calls = await transport.calls
        XCTAssertEqual(calls.count, 1)
        let sent = try XCTUnwrap(calls.first)
        XCTAssertEqual(sent.author, author)
        XCTAssertEqual(sent.id, draft.id)
        XCTAssertTrue(sent.message.contains(DashLink.task(second.taskID).string))
        XCTAssertTrue(sent.message.contains(draft.revision))
        let encoded = try XCTUnwrap(sent.message.split(separator: "\n").first { $0.hasPrefix("[") })
        XCTAssertEqual(try JSONDecoder().decode([HandoffBatch.Comment].self, from: Data(encoded.utf8)), draft.comments)
        let reopened = try open(file)
        XCTAssertNil(reopened.draft)
        XCTAssertFalse(reopened.isActive(draft.id))
        XCTAssertEqual(reopened.batches.map(\.state), [.replied])
        XCTAssertEqual(reopened.batches.first?.reply, "Updated both.")
        XCTAssertNil(reopened.send(draft))
    }

    func testNewContentOrChangedDestinationBlocksStaleSendUnderThePlannerLock() throws {
        let author = HandoffAuthor(provider: .codex, sessionID: UUID())
        let original = "<p>Header</p><p>Footer</p>"
        let updates = [
            TodoHandoff(html: "<p>New layout</p>", author: author),
            TodoHandoff(html: original, author: HandoffAuthor(provider: .codex, sessionID: UUID())),
            TodoHandoff(html: original, author: HandoffAuthor(provider: .claude, sessionID: author.sessionID)),
            TodoHandoff(html: original)
        ]
        for current in updates {
            let file = try archive(author: author)
            let review = try open(file)
            XCTAssertTrue(review.add("Keep this", quote: "Footer"))
            let draft = try XCTUnwrap(review.draft)
            try replace(file, id: review.taskID, with: current)
            XCTAssertNil(review.send(draft))
            XCTAssertNotNil(review.error)
            XCTAssertFalse(review.isActive(draft.id))
            let fresh = try open(file)
            XCTAssertEqual(fresh.snapshot, current)
            XCTAssertNil(fresh.draft)
            XCTAssertNil(fresh.send(draft))
            XCTAssertEqual(fresh.batches, [draft])
        }
    }

    func testClosingReplacedDocumentRetainsUnsubmittedTextOnlyOnThePreviousVersion() throws {
        let file = try archive(author: HandoffAuthor(provider: .codex, sessionID: UUID()))
        let review = try open(file)
        let current = TodoHandoff(html: "<p>New</p>", author: HandoffAuthor(provider: .inbox, sessionID: UUID()))
        try replace(file, id: review.taskID, with: current)
        XCTAssertTrue(review.add("Unfinished", quote: "Footer", retainingVersion: true))
        let reopened = try open(file)
        XCTAssertNil(reopened.draft)
        let old = try XCTUnwrap(reopened.batches.first)
        XCTAssertEqual(old.revision, review.revision)
        XCTAssertEqual(old.comments.first?.text, "Unfinished")
        XCTAssertNil(reopened.send(old))
        XCTAssertTrue(reopened.planner.removeHandoff(for: review.taskID, replacing: current))
        XCTAssertFalse(review.add("Removed", quote: nil, retainingVersion: true))
        XCTAssertNil(review.planner.archive.tasks.first?.feedback)
    }

    func testLateReceiptKeepsTheEarlierReplyAndTheNewRevisionIntact() async throws {
        let file = try archive(author: HandoffAuthor(provider: .claude, sessionID: UUID()))
        let review = try open(file, transport: Transport([.accepted]))
        XCTAssertTrue(review.add("Edit the footer", quote: "Footer"))
        let draft = try XCTUnwrap(review.draft)
        let send = try XCTUnwrap(review.send(draft))

        // Stay on the main actor until the second writer's reply is durable.
        // Only then can the delivery task record its acknowledgement.
        let reply = TodoRequest.reply(id: review.taskID, batchID: draft.id, text: "Done in the next version")
        _ = try PlannerTodoFile.applyOffline(reply, at: file)
        let revised = TodoHandoff(html: "<p>Revised footer</p>", author: review.snapshot.author)
        try replace(file, id: review.taskID, with: revised)
        let next = try open(file)
        XCTAssertTrue(next.add("Next edit", quote: nil))
        let current = try XCTUnwrap(next.draft)
        await send.value

        let restored = try open(file)
        XCTAssertEqual(restored.snapshot, revised)
        XCTAssertEqual(restored.draft, current)
        let old = try XCTUnwrap(restored.batches.first { $0.id == draft.id })
        XCTAssertEqual(old.state, .replied)
        XCTAssertEqual(old.reply, "Done in the next version")
        XCTAssertEqual(old.revision, draft.revision)
        XCTAssertNotEqual(old.revision, restored.revision)
    }

    func testUnavailableCanRetryButUncertainWaitsForTheOriginalReply() async throws {
        let file = try archive(author: HandoffAuthor(provider: .codex, sessionID: UUID()))
        let transport = Transport([.unavailable, .uncertain])
        let review = try open(file, transport: transport)
        XCTAssertTrue(review.add("Check spacing", quote: nil))
        let draft = try XCTUnwrap(review.draft)
        let attempt = try XCTUnwrap(review.send(draft))
        await attempt.value
        let reopened = try open(file, transport: transport)
        let failed = try XCTUnwrap(reopened.batches.first)
        XCTAssertEqual(failed.state, .unavailable)
        let retry = try XCTUnwrap(reopened.send(failed))
        XCTAssertNil(reopened.send(failed))
        await retry.value
        let waiting = try open(file, transport: transport)
        let uncertain = try XCTUnwrap(waiting.batches.first)
        XCTAssertEqual(uncertain.state, .uncertain)
        XCTAssertNil(waiting.send(uncertain))
        XCTAssertNil(reopened.send(failed))
        let calls = await transport.calls
        XCTAssertEqual(calls.map { $0.id }, [draft.id, draft.id])
        _ = try PlannerTodoFile.applyOffline(.reply(id: review.taskID, batchID: draft.id, text: "Checked"), at: file)
        waiting.planner.refreshFromDisk()
        XCTAssertEqual(waiting.batches.map(\.state), [.replied])
        XCTAssertEqual(waiting.batches.first?.reply, "Checked")
    }

    func testUnauthoredReviewStaysLocalAndApprovingOnlyAppliesToOneVersion() throws {
        let file = try archive(author: nil)
        let review = try open(file)
        XCTAssertTrue(review.add("Local note", quote: "Header"))
        let draft = try XCTUnwrap(review.draft)
        XCTAssertNil(review.send(draft))
        review.toggleApproval()
        let restored = try open(file)
        XCTAssertTrue(restored.approved)
        XCTAssertEqual(restored.draft, draft)
        let task = try XCTUnwrap(restored.planner.archive.tasks.first)
        XCTAssertFalse(task.completed)
        XCTAssertNil(task.completedAt)
        try assertPrivate(["Local note", draft.id.uuidString], file: file, task: task.id)
        try replace(file, id: task.id, with: TodoHandoff(result: "Replacement"))
        let next = try open(file)
        XCTAssertFalse(next.approved)
        XCTAssertNil(next.draft)
        XCTAssertEqual(next.batches.first?.state, .draft)
    }

    func testPrivateInboxExposesOnlySentCommentsAndRoutesOneReply() async throws {
        let author = HandoffAuthor(provider: .inbox, sessionID: UUID(), name: "Editor")
        let file = try archive(author: author)
        let review = try open(file)
        let request = TodoRequest.inbox(id: review.taskID, inboxID: author.sessionID)
        func read() throws -> [AppControlValue] {
            let response = try PlannerTodoFile.applyOffline(request, at: file)
            return try XCTUnwrap(response.object?["feedback"]?.array)
        }
        XCTAssertTrue(review.add("First batch", quote: "Header"))
        let draft = try XCTUnwrap(review.draft)
        XCTAssertEqual(try read(), [])
        let send = try XCTUnwrap(review.send(draft))
        await send.value
        XCTAssertNil(review.send(draft))
        XCTAssertTrue(review.add("Not yet shared", quote: "Footer"))
        let queued = try read()
        XCTAssertEqual(queued.count, 1)
        let row = try XCTUnwrap(queued.first?.object)
        XCTAssertEqual(row["batchID"], .string(draft.id.uuidString))
        XCTAssertEqual(row["state"], .string("queued"))
        XCTAssertEqual(row["comments"], .array([.object(["quote": .string("Header"), "text": .string("First batch")])]))
        XCTAssertThrowsError(try PlannerTodoFile.applyOffline(.inbox(id: review.taskID, inboxID: UUID()), at: file))
        _ = try PlannerTodoFile.applyOffline(.reply(id: review.taskID, batchID: draft.id, text: "Inbox answer"), at: file)
        let updated = try read()
        XCTAssertEqual(updated.first?.object?["state"], .string("replied"))
        XCTAssertEqual(updated.first?.object?["reply"], .string("Inbox answer"))
        let restored = try open(file)
        XCTAssertEqual(restored.draft?.comments.map(\.text), ["Not yet shared"])
        try assertPrivate([author.sessionID.uuidString, draft.id.uuidString, "First batch", "Not yet shared", "Inbox answer"],
                          file: file, task: review.taskID)
    }
}
