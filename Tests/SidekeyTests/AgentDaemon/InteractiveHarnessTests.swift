import XCTest
@testable import Sidekey

final class InteractiveHarnessTests: XCTestCase {
    final class Pipe: ClaudeStdinWriting {
        var processIdentifier: Int32? = 1
        let emit: (String) -> Void
        let exit: (Int32) -> Void
        var sent: [String] = []
        var onSend: ((String) -> Void)?
        var stopped: (() -> Void)?
        init(_ emit: @escaping (String) -> Void, _ exit: @escaping (Int32) -> Void) {
            self.emit = emit
            self.exit = exit
        }
        func writeLine(_ line: String) {
            sent.append(line)
            onSend?(line)
        }
        func closeStdin() { XCTFail("Closing stdin loses the conversation") }
        func terminate() {
            if processIdentifier != nil { processIdentifier = nil; stopped?() }
        }
        func reply(_ object: [String: Any]) {
            emit(String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self))
        }

        func server(_ line: String, disconnect: Bool = false) {
            let json = try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            guard let id = json["id"] as? Int else { return }
            let params = json["params"] as! [String: Any]
            switch json["method"] as? String {
            case "initialize": reply(["id": id, "result": [:]])
            case "thread/start", "thread/resume":
                XCTAssertEqual(params["sandbox"] as? String, "workspace-write")
                XCTAssertEqual(params["approvalsReviewer"] as? String, "auto_review")
                reply(["id": id, "result": ["thread": ["id": "T"], "approvalPolicy": "on-request",
                       "approvalsReviewer": "auto_review", "sandbox": ["type": "workspaceWrite"]] as [String: Any]])
            case "turn/start":
                if disconnect { exit(1); return }
                let turn = String(id)
                let tag = ["threadId": "T", "turnId": turn]
                reply(["id": id, "result": ["turn": ["id": turn]]])
                func post(_ method: String, _ extra: [String: Any]) {
                    var p: [String: Any] = tag
                    p.merge(extra) { _, rhs in rhs }
                    reply(["method": method, "params": p])
                }
                post("item/started", ["item": ["type": "agentMessage", "id": "B", "phase": "commentary"]])
                post("item/agentMessage/delta", ["itemId": "B", "delta": "hidden"])
                post("item/completed", ["item": ["type": "agentMessage", "id": "B", "phase": "commentary", "text": "hidden"]])
                post("item/started", ["item": ["type": "webSearch"]])
                post("item/started", ["item": ["type": "agentMessage", "id": "A"]])
                post("item/agentMessage/delta", ["itemId": "A", "turnId": "old", "delta": "wrong"])
                post("item/agentMessage/delta", ["itemId": "A", "delta": "hel"])
                post("item/completed", ["item": ["type": "agentMessage", "id": "A", "text": "hello"]])
                post("turn/completed", ["turn": ["id": turn, "status": "completed"]])
            default: XCTFail("unexpected RPC")
            }
        }
    }

    private let binary = URL(fileURLWithPath: "/nonexistent/fixture")
    private let settings = AgentRunOptions(workingDirectory: FileManager.default.temporaryDirectory, bypassMode: true)

    func testCodexTwoTurnsOneThreadAndNoReplayAfterDisconnect() async {
        var launches = 0
        var disconnect = false
        var pipe: Pipe!
        let base = CodexProvider(locate: { self.binary }, runStreaming: { _, _, _, _, _, exit in
            XCTFail("No replay via exec"); exit(1); return CodexProcessHandle.noop
        })
        let harness = InteractiveHarness(base) { _, args, _, env, line, exit in
            XCTAssertEqual(args.first, "app-server")
            XCTAssertNil(env["OPENAI_API_KEY"])
            launches += 1
            pipe = Pipe(line, exit)
            pipe.onSend = { [weak pipe] in pipe?.server($0, disconnect: disconnect) }
            return pipe
        }
        harness.prepare(settings, resume: nil)
        for _ in 0..<2 {
            let stream = harness.run(prompt: "test", resumeSessionID: harness.lastSessionID, options: settings)
            var events = [AgentSSEEvent]()
            for await event in stream { events.append(event) }
            XCTAssertFalse(events.contains(.answerPreview(text: "hidden")))
            XCTAssertTrue(events.contains(.answerPreview(text: "hel")))
            XCTAssertTrue(events.contains(.toolExecuting(tool: "Search", label: "Searching the web")))
            XCTAssertTrue(events.contains(.finalAnswer(text: "hello")))
            XCTAssertEqual(events.last, .done(sources: []))
            XCTAssertEqual(harness.lastSessionID, "T")
        }
        disconnect = true
        var failed = false
        for await event in harness.run(prompt: "write", resumeSessionID: "T", options: settings) {
            if case .error = event { failed = true }
        }
        XCTAssertTrue(failed)
        XCTAssertEqual(launches, 1)
        XCTAssertEqual(pipe.sent.count, 6)
    }

    func testReadOnlyResumeValidatesPolicyBeforeSendingInput() throws {
        for sandbox in ["readOnly", "workspaceWrite"] {
            var sent = [String]()
            let rpc = CodexConversation(options: AgentRunOptions(allowActions: false),
                                        directory: FileManager.default.temporaryDirectory, resume: "T") {
                sent.append($0)
            }
            rpc.initialize()
            rpc.start("private prompt")
            _ = rpc.receive(#"{"id":1,"result":{}}"#)
            XCTAssertTrue(sent.last?.contains("resume") == true)
            XCTAssertFalse(sent.joined().contains("private prompt"))
            let events = rpc.receive(#"{"id":2,"result":{"thread":{"id":"T"},"approvalPolicy":"never","sandbox":{"type":"\#(sandbox)"}}}"#)
            if sandbox == "workspaceWrite" {
                XCTAssertFalse(events.isEmpty)
                XCTAssertFalse(rpc.submitted)
                XCTAssertFalse(sent.joined().contains("private prompt"))
            } else {
                XCTAssertTrue(events.isEmpty)
                XCTAssertTrue(rpc.submitted)
                XCTAssertTrue(sent.last?.contains("private prompt") == true)
                XCTAssertTrue(rpc.receive(#"{"method":"item/fileChange/requestApproval","id":97,"params":{}}"#).isEmpty)
                XCTAssertTrue(sent.last?.contains("decline") == true)
                let errors = rpc.receive(#"{"id":3,"error":{"message":"Plan limit"}}"#)
                XCTAssertEqual(errors, [.error(code: "codex_error", message: "Plan limit", retryable: false)])
                XCTAssertTrue(rpc.submitted, "No automatic retry after dispatch")
            }
        }
    }

    func testClaudeMissingResultTextAndShutdown() async {
        let stopped = expectation(description: "closed synchronously")
        let harness = InteractiveHarness(ClaudeCodeProvider(locate: { self.binary })) { _, _, _, _, line, exit in
            let pipe = Pipe(line, exit)
            pipe.onSend = { _ in
                line(#"{"type":"stream_event","parent_tool_use_id":"task","event":{"delta":{"type":"text_delta","text":"hidden"}}}"#)
                line(#"{"type":"stream_event","event":{"delta":{"type":"text_delta","text":"answer"}}}"#)
                line(#"{"type":"result","session_id":"abc","result":""}"#)
            }
            pipe.stopped = { stopped.fulfill() }
            return pipe
        }
        var events = [AgentSSEEvent]()
        for await event in harness.run(prompt: "hello", resumeSessionID: nil, options: settings) {
            events.append(event)
        }
        XCTAssertTrue(events.contains(.finalAnswer(text: "answer")))
        harness.shutdownAndWait()
        await fulfillment(of: [stopped], timeout: 1)
    }

    func testClaudeReusesOnlyMatchingSessionAndPolicy() async {
        let base = ClaudeCodeProvider(locate: { self.binary })
        var launches = [[String]]()
        let harness = InteractiveHarness(base) { _, args, _, _, line, exit in
            launches.append(args)
            let pipe = Pipe(line, exit)
            pipe.onSend = { [weak pipe] _ in
                pipe?.emit(#"{"type":"stream_event","event":{"delta":{"type":"text_delta","text":"Hi"}}}"#)
                pipe?.emit(#"{"type":"result","session_id":"abc","result":"Hi there"}"#)
            }
            return pipe
        }
        var options = settings
        for index in 0...3 {
            if index == 2 { options.allowActions = false }
            var events = [AgentSSEEvent]()
            let id = index == 3 ? nil : harness.lastSessionID
            for await event in harness.run(prompt: "hello", resumeSessionID: id, options: options) { events.append(event) }
            XCTAssertTrue(events.contains(.answerPreview(text: "Hi")))
            XCTAssertTrue(events.contains(.finalAnswer(text: "Hi there")))
            XCTAssertEqual(harness.lastSessionID, "abc")
        }
        XCTAssertEqual(launches.count, 3)
        XCTAssertTrue(launches[1].contains("dontAsk"))
        XCTAssertTrue(launches[1].contains("--resume"))
        XCTAssertFalse(launches[2].contains("--resume"))
    }

    func testCancelAndExpiryTerminateOnlyTheirOwnChild() async {
        let sent = expectation(description: "sent")
        let stopped = expectation(description: "cancelled")
        let expired = expectation(description: "expired")
        var count = 0
        let harness = InteractiveHarness(ClaudeCodeProvider(locate: { self.binary }), idle: 0.05) { _, _, _, _, line, exit in
            count += 1
            let pipe = Pipe(line, exit)
            if count == 1 {
                pipe.onSend = { _ in sent.fulfill() }
                pipe.stopped = { stopped.fulfill() }
            } else {
                pipe.onSend = { _ in line(#"{"type":"result","session_id":"new","result":"ok"}"#) }
                pipe.stopped = { expired.fulfill() }
            }
            return pipe
        }
        let stream = harness.run(prompt: "stop", resumeSessionID: nil, options: settings)
        let task = Task { for await _ in stream {} }
        await fulfillment(of: [sent], timeout: 2)
        task.cancel()
        await fulfillment(of: [stopped], timeout: 2)
        for await _ in harness.run(prompt: "next", resumeSessionID: nil, options: settings) {}
        await fulfillment(of: [expired], timeout: 2)
        XCTAssertEqual(harness.lastSessionID, "new")
    }

    @MainActor
    func testPreviewDoesNotLeakJSONOrReplaceFinal() async {
        let store = AskResponseStore()
        let pair = AsyncStream<AgentSSEEvent>.makeStream()
        let task = Task { await store.consume(pair.stream) }
        pair.continuation.yield(.answerPreview(text: "early" + String(repeating: "\u{60}", count: 3) + "json\n{"))
        for _ in 0..<100 where store.streamingText.isEmpty { await Task.yield() }
        XCTAssertEqual(store.streamingText, "early")
        XCTAssertTrue(store.blocks.isEmpty)
        pair.continuation.yield(.finalAnswer(text: "answer"))
        pair.continuation.yield(.done(sources: []))
        pair.continuation.finish()
        await task.value
        XCTAssertEqual(store.streamingText, "answer")
    }
}

final class AgentShortcutsTests: XCTestCase {
    func testExplicitSaveReuseForgetAndLocalActions() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let skills = AgentShortcuts(defaults: defaults)
        func run(_ text: String, _ mode: HistoryQueryMode = .text) -> AgentShortcuts.Route {
            skills.route(text, selection: "fresh text", mode: mode)
        }
        XCTAssertEqual(run("160 умножить на 120."), .local("19200"))
        XCTAssertEqual(run("/calc 42/7"), .local("6"))
        XCTAssertEqual(AgentShortcuts.historyTitle("/save-skill brief secret"), "/save-skill")
        XCTAssertEqual(run("2026-10-12"), .harness("2026-10-12"))
        XCTAssertEqual(run("3 / 0"), .harness("3 / 0"))
        XCTAssertEqual(run("/words"), .local("2"))
        XCTAssertFalse(AgentShortcuts.needsSelection("/screen What is this?"))
        _ = run("/save-skill brief unsafe", .voice)
        _ = run("/save-skill brief Summarize")
        _ = run("/save-skill brief Replace")
        XCTAssertEqual(run("/skill brief today"), .harness("Summarize\ntoday"))
        _ = run("/forget-skill brief")
        XCTAssertEqual(run("/skill brief"), .local("Unknown skill. Type /skills to see saved names."))
    }
}
