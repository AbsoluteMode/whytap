import XCTest
@testable import Sidekey

/// No subprocess, account, real thread or timer. Each call passes through
/// exactly the same decision logic as a Send from a document.
final class CodexFeedbackTransportTests: XCTestCase {
    typealias Object = CodexFeedbackTransport.Object
    typealias Fault = CodexFeedbackTransport.Fault

    private final class Fake {
        let session: UUID
        init(session: UUID = UUID()) { self.session = session }
        let batch = UUID()
        var id: String { session.uuidString.lowercased() }
        var token: String { batch.uuidString.lowercased() }
        var text: String { "Review this quote.\nBatch \(token)" }
        var row: Object { ["id": id, "status": ["type": "notLoaded"]] }
        var submission: Object { ["id": "q-1", "clientUserMessageId": token, "threadId": id] }
        var user: Object { ["type": "userMessage", "clientId": token, "content": [["type": "text", "text": text]]] }
        var answer: Object { ["type": "agentMessage", "phase": "final_answer", "text": " Revised. "] }
        var turn: Object? = ["id": "previous", "status": "completed"]
        var calls = [String]()
        var progress = [FeedbackReceipt]()
        var override: ((String, Object) throws -> Object?)?
        var pause: ((Int) -> Void)?
        var ticks = 0

        func finish() {
            turn = ["id": "result", "status": "completed", "items": [user, answer]]
        }

        func send() -> FeedbackReceipt {
            CodexFeedbackTransport().submit(sessionID: session, batchID: batch, text: text,
                call: call, wait: { _ in
                    self.ticks += 1
                    if self.ticks > 40 { XCTFail("Unbounded poll"); self.finish() }
                    self.pause?(self.ticks)
                }, onProgress: { self.progress.append($0) })
        }

        func call(_ method: String, _ params: Object) throws -> Object {
            calls.append(method)
            if method == "thread/list" {
                XCTAssertEqual(params["archived"] as? Bool, false)
                XCTAssertEqual(params["includedThreadIds"] as? [String], [id])
            } else {
                XCTAssertEqual(params["threadId"] as? String, id)
            }
            if let result = try override?(method, params) { return result }
            switch method {
            case "thread/list": return ["data": [row]]
            case "thread/read": return ["thread": row]
            case "thread/turns/list": return ["data": turn.map { [$0] } ?? []]
            case "thread/queue/list": return ["data": [submission]]
            case "thread/queue/add":
                XCTAssertEqual(params["clientUserMessageId"] as? String, token)
                XCTAssertEqual(params["input"] as? [[String: String]], [["type": "text", "text": text]])
                return ["queuedSubmission": submission]
            case "thread/resume":
                XCTAssertEqual(Set(params.keys), ["threadId", "excludeTurns"])
                return ["thread": row]
            case "thread/queue/start":
                XCTAssertEqual(params["queuedSubmissionId"] as? String, "q-1")
                return [:]
            default: XCTFail("Unexpected method \(method)"); throw Fault.invalid
            }
        }
    }

    func testUnknownArchivedOrDifferentDestinationNeverReceivesInput() {
        for scenario in ["missing", "archived", "path", "mismatch", "unsupported"] {
            let f = Fake()
            f.override = { [unowned f] method, _ in
                if method == "thread/list" {
                    if scenario == "missing" { return ["data": []] }
                    if scenario == "unsupported" { throw Fault.rejected }
                }
                guard method == "thread/read" else { return nil }
                var row = f.row
                if scenario == "archived" { row["archived"] = true }
                if scenario == "path" { row["path"] = "/tmp/archived_sessions/fixture.jsonl" }
                if scenario == "mismatch" { row["id"] = "different"; row["sessionId"] = f.id }
                return ["thread": row]
            }
            XCTAssertEqual(f.send(), .unavailable, scenario)
            XCTAssertFalse(f.calls.contains("thread/queue/add"))
        }
    }

    func testBusyThreadOnlyQueuesOnce() {
        let f = Fake()
        f.turn = ["id": "busy", "status": "inProgress"]
        XCTAssertEqual(f.send(), .queued)
        XCTAssertEqual(f.calls, ["thread/list", "thread/read", "thread/turns/list", "thread/queue/add"])
        XCTAssertEqual(f.progress, [.queued])
    }

    func testDesktopReceivesMessageBeforeWake() {
        let f = Fake()
        f.pause = { [unowned f] tick in
            if tick == 1 { f.turn = ["id": "result", "status": "inProgress", "items": [f.user]] }
            if tick == 2 { f.finish() }
        }
        XCTAssertEqual(f.send(), .replied("Revised."))
        XCTAssertEqual(f.progress, [.queued, .accepted])
        XCTAssertFalse(f.calls.contains("thread/resume"))
    }

    func testDesktopTurnObservationIsBoundedAndStopsAtAnotherTurn() {
        for another in [false, true] {
            let f = Fake()
            f.pause = { [unowned f] tick in
                if tick == 1 { f.turn = ["id": "result", "status": "inProgress", "items": [f.user]] }
                if another && tick == 2 { f.turn = ["id": "other", "status": "inProgress"] }
            }
            XCTAssertEqual(f.send(), .accepted)
            XCTAssertLessThanOrEqual(f.ticks, another ? 2 : 32)
            XCTAssertFalse(f.calls.contains("thread/resume"))
        }
    }

    func testQueueClaimReorderingOrNewTurnPreventsASecondWriter() {
        for scenario in ["other", "taken", "busy", "racing"] {
            let f = Fake()
            f.override = { [unowned f] method, _ in
                if method == "thread/queue/list" {
                    if scenario == "taken" { return ["data": []] }
                    if scenario == "other" { return ["data": [["id": "older"], f.submission]] }
                }
                if scenario == "racing", method == "thread/read", f.ticks >= 5 {
                    f.turn = ["id": "concurrent", "status": "inProgress"]
                }
                return nil
            }
            f.pause = { [unowned f] _ in
                if scenario == "busy" { f.turn = ["id": "other", "status": "inProgress"] }
            }
            XCTAssertEqual(f.send(), .queued)
            XCTAssertFalse(f.calls.contains("thread/resume"), scenario)
            XCTAssertFalse(f.calls.contains("thread/queue/start"), scenario)
        }
    }

    func testOneAwakeClientPerThreadAndNoStartDuringItsTurn() {
        let first = Fake()
        let concurrent = Fake(session: first.session)
        first.pause = { [unowned first] tick in
            if tick == 1 { XCTAssertEqual(concurrent.send(), .queued) }
            if first.calls.contains("thread/resume") {
                if tick < 29 {
                    first.turn = ["id": "result", "status": "inProgress", "items": [first.user]]
                } else { first.finish() }
            }
        }
        XCTAssertEqual(first.send(), .replied("Revised."))
        XCTAssertEqual(first.progress, [.queued, .accepted])
        XCTAssertEqual(first.calls.filter { $0 == "thread/resume" }.count, 1)
        XCTAssertFalse(first.calls.contains("thread/queue/start"))
        XCTAssertFalse(concurrent.calls.contains("thread/resume"))
        XCTAssertEqual(concurrent.calls.filter { $0 == "thread/queue/add" }.count, 1)
    }

    func testIdleWakeOnlyStartsItsOwnPausedSubmission() {
        let f = Fake()
        f.turn = ["id": "previous", "status": "interrupted"]
        f.pause = { [unowned f] _ in if f.calls.contains("thread/queue/start") { f.finish() } }
        XCTAssertEqual(f.send(), .replied("Revised."))
        for method in ["thread/queue/add", "thread/resume", "thread/queue/start"] {
            XCTAssertEqual(f.calls.filter { $0 == method }.count, 1)
        }
    }

    func testNoRetryOnLostAcknowledgementOrAfterQueueAcceptance() {
        for method in ["thread/queue/add", "thread/queue/list", "thread/resume"] {
            let f = Fake()
            f.override = { name, _ in if name == method { throw Fault.disconnected }; return nil }
            XCTAssertEqual(f.send(), method == "thread/queue/add" ? .uncertain : .queued)
            XCTAssertEqual(f.calls.filter { $0 == "thread/queue/add" }.count, 1)
        }
        let rejected = Fake()
        rejected.override = { name, _ in if name == "thread/queue/add" { throw Fault.rejected }; return nil }
        XCTAssertEqual(rejected.send(), .unavailable)
    }

    func testOnlyMatchingFinalTextBecomesAReply() {
        let f = Fake()
        func link(_ items: [Object], status: String = "completed") -> FeedbackReceipt? {
            CodexFeedbackTransport.linked(["items": items, "status": status], batch: f.token, text: f.text)
        }
        var other = f.user
        other["clientId"] = "other"
        XCTAssertNil(link([other, f.answer]))
        XCTAssertEqual(link([f.user, other, f.answer]), .accepted)
        XCTAssertEqual(link([f.user, f.answer], status: "failed"), .accepted)
        for phase in ["commentary", "partial_answer", "unknown"] {
            var draft = f.answer
            draft["phase"] = phase
            XCTAssertEqual(link([f.user, draft]), .accepted)
        }
        var legacy = f.user
        legacy["clientId"] = NSNull()
        XCTAssertEqual(link([legacy, f.answer]), .replied("Revised."))
        legacy["content"] = [["type": "text", "text": "Quoted: \(f.text)"]]
        XCTAssertNil(link([legacy, f.answer]))
    }
}
