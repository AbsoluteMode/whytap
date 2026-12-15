import XCTest
@testable import Sidekey

/// A whole turn that stops for the user, on both harnesses, with the CLI
/// replaced by its recorded protocol lines.
// WHY: .project-docs/decisions/2026-12-13-agent-accept.md
final class AgentAskingTurnTests: XCTestCase {
    private final class Server: ClaudeStdinWriting, @unchecked Sendable {
        private let lock = NSLock()
        private var sent: [[String: Any]] = []
        var emit: (String) -> Void = { _ in }
        var react: ([String: Any], Server) -> Void = { _, _ in }
        private(set) var terminated = false
        func writeLine(_ line: String) {
            let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
            lock.lock(); sent.append(object); lock.unlock()
            DispatchQueue.global().async { self.react(object, self) }
        }
        var lines: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return sent }
        func closeStdin() {}
        func terminate() { terminated = true }
        var processIdentifier: Int32? { nil }
    }

    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("asking-tests")

    // MARK: Codex

    private func codex(_ server: Server, args: @escaping ([String]) -> Void = { _ in }, hard: TimeInterval = 120) -> CodexProvider {
        CodexProvider(locate: { URL(fileURLWithPath: "/fake/codex") },
                      runStreaming: { _, _, _, _, _, _ in XCTFail("exec cannot ask"); return CodexProcessHandle.noop },
                      runInteractive: { _, list, _, onLine, _ in args(list); server.emit = onLine; return server },
                      configuredServers: { ["telegram", "bad name"] },
                      idleSoftTimeout: hard / 2, idleHardTimeout: hard)
    }

    /// Handshake, then `turn` once the turn started.
    private func script(_ turn: @escaping (Server) -> Void, answered: @escaping ([String: Any], Server) -> Void) -> Server {
        let server = Server()
        server.react = { message, server in
            switch (message["method"] as? String, message["id"]) {
            case ("initialize", _): server.emit(#"{"id":0,"result":{}}"#)
            case ("thread/start", _), ("thread/resume", _): server.emit(#"{"id":1,"result":{"thread":{"id":"t-9"}}}"#)
            case ("turn/start", _): server.emit(#"{"id":2,"result":{}}"#); turn(server)
            case (nil, .some): answered(message, server)
            default: break
            }
        }
        return server
    }

    private let telegramList = #"{"method":"item/completed","params":{"item":{"type":"mcpToolCall","id":"1","server":"telegram","tool":"list_chats","result":{"content":[{"type":"text","text":"[{\"id\":12345,\"name\":\"Ирина\",\"username\":\"@irina\"}]"}]}}}}"#
    private let sendQuestion = #"{"id":7,"method":"mcpServer/elicitation/request","params":{"serverName":"telegram","mode":"form","_meta":{"codex_approval_kind":"mcp_tool_call","tool_name":"send_message","tool_params":{"chat":"12345","text":"Привет"}},"message":"Allow?"}}"#
    private let finish = #"{"method":"turn/completed","params":{"turn":{"id":"x","status":"completed"}}}"#

    func testCodexShowsWhoGetsTheMessageAndWaitsForTheAnswer() async throws {
        for allow in [true, false] {
            let server = script({ [telegramList, sendQuestion] server in
                server.emit(telegramList)
                server.emit(sendQuestion)
            }, answered: { [finish] _, server in
                server.emit(#"{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"2","text":"Готово"}}}"#)
                server.emit(finish)
            })
            var arguments: [String] = []
            // The card outlives the stall deadline several times over.
            let provider = codex(server, args: { arguments = $0 }, hard: 0.2)
            var answer: String?, cards = 0
            for await event in provider.run(prompt: "секрет", resumeSessionID: "t-1",
                                            options: .init(model: "m", effort: "low", serviceTier: "fast",
                                                           workingDirectory: folder, disabledIntegrations: ["telegram"])) {
                switch event {
                case .permissionRequest(let id, let tool, let summary, let input):
                    cards += 1
                    let prompt = PermissionPrompt(id: id, toolName: tool, summary: summary, inputJSON: input)
                    XCTAssertEqual(prompt.heading, "Telegram · Send message")
                    XCTAssertEqual(prompt.title, "Ирина")
                    XCTAssertEqual(prompt.subtitle, "@irina")
                    XCTAssertEqual(prompt.detail, "Привет")
                    try await Task.sleep(for: .milliseconds(600))
                    XCTAssertFalse(server.terminated)
                    provider.respondToPermission(requestId: id, decision: allow ? .allow(inputJSON: input) : .deny(message: "no"))
                    provider.respondToPermission(requestId: id, decision: .allow(inputJSON: input))   // a second press
                case .finalAnswer(let text): answer = text
                case .error(_, let message, _): XCTFail(message)
                default: break
                }
            }
            XCTAssertEqual(cards, 1)
            XCTAssertEqual(answer, "Готово")
            XCTAssertEqual(provider.lastSessionID, "t-9")
            let replies = server.lines.filter { $0["id"] as? Int == 7 }
            XCTAssertEqual(replies.count, 1, "one decision, one answer")
            XCTAssertEqual((replies.first?["result"] as? [String: Any])?["action"] as? String, allow ? "accept" : "decline")
            let thread = try XCTUnwrap(server.lines.first { $0["method"] as? String == "thread/resume" }?["params"] as? [String: Any])
            XCTAssertEqual(thread["threadId"] as? String, "t-1")
            XCTAssertEqual(thread["approvalsReviewer"] as? String, "user")
            XCTAssertEqual(thread["approvalPolicy"] as? String, "on-request")
            for flag in [#"mcp_servers.telegram.default_tools_approval_mode="writes""#, "mcp_servers.telegram.enabled=false",
                         "sandbox_workspace_write.network_access=false", "service_tier=fast"] {
                XCTAssertTrue(arguments.contains(flag), flag)
            }
            XCTAssertFalse(arguments.joined().contains("bad name"), "an override Codex could not read stops it from starting")
            XCTAssertFalse(arguments.joined().contains("секрет"), "the request never reaches argv")
        }
    }

    func testCodexAnswersQuestionsAboutReadingItself() async {
        let expected = 5
        let counter = NSLock()
        var replies = 0
        let server = script({ server in
            // Unmarked reading tool, network read, the Agent's own file, a server's own form, unknown request.
            server.emit(#"{"id":1,"method":"mcpServer/elicitation/request","params":{"serverName":"telegram","_meta":{"codex_approval_kind":"mcp_tool_call","tool_name":"read_messages","tool_params":{}}}}"#)
            server.emit(#"{"id":2,"method":"item/commandExecution/requestApproval","params":{"itemId":"a","command":"/bin/zsh -lc 'gh pr list'"}}"#)
            server.emit(#"{"method":"item/started","params":{"item":{"type":"fileChange","id":"f","changes":[{"path":"\#(self.folder.path)/a.md","kind":{"type":"add"},"diff":"x"}]}}}"#)
            server.emit(#"{"id":3,"method":"item/fileChange/requestApproval","params":{"itemId":"f"}}"#)
            server.emit(#"{"id":4,"method":"mcpServer/elicitation/request","params":{"serverName":"telegram","mode":"form","message":"Password?"}}"#)
            server.emit(#"{"id":5,"method":"item/tool/requestUserInput","params":{}}"#)
        }, answered: { [finish] _, server in
            counter.lock(); replies += 1; let last = replies == expected; counter.unlock()
            if last { server.emit(finish) }
        })
        for await event in codex(server).run(prompt: "x", resumeSessionID: nil, options: .init(workingDirectory: folder)) {
            if case .permissionRequest = event { XCTFail("no card for reading") }
        }
        func result(_ id: Int) -> [String: Any]? { server.lines.first { $0["id"] as? Int == id && $0["method"] == nil }?["result"] as? [String: Any] }
        XCTAssertEqual(result(1)?["action"] as? String, "accept")
        XCTAssertEqual(result(2)?["decision"] as? String, "accept")
        XCTAssertEqual(result(3)?["decision"] as? String, "accept")
        XCTAssertEqual(result(4)?["action"] as? String, "decline")
        XCTAssertNil(result(5))
    }

    func testCodexCommandAndFileCardsShowWhatWillHappen() async {
        let server = script({ server in
            server.emit(#"{"id":1,"method":"item/commandExecution/requestApproval","params":{"itemId":"a","reason":"Clean up?","command":"/bin/zsh -lc 'rm -rf build'"}}"#)
            server.emit(#"{"method":"item/started","params":{"item":{"type":"fileChange","id":"f","changes":[{"path":"/Users/x/notes.md","kind":{"type":"update"},"diff":"-old\n+new"}]}}}"#)
            server.emit(#"{"id":2,"method":"item/fileChange/requestApproval","params":{"itemId":"f"}}"#)
        }, answered: { [finish] message, server in if message["id"] as? Int == 2 { server.emit(finish) } })
        let provider = codex(server)
        var cards: [PermissionPrompt] = []
        for await event in provider.run(prompt: "x", resumeSessionID: nil, options: .init(workingDirectory: folder)) {
            guard case .permissionRequest(let id, let tool, let summary, let input) = event else { continue }
            cards.append(PermissionPrompt(id: id, toolName: tool, summary: summary, inputJSON: input))
            provider.respondToPermission(requestId: id, decision: .deny(message: "no"))
        }
        XCTAssertEqual(cards.map(\.heading), ["Run command", "Edit file"])
        XCTAssertTrue(cards.first?.detail.hasPrefix("rm -rf build") == true)
        XCTAssertEqual(cards.last?.title, "notes.md")
        XCTAssertTrue(cards.last?.detail.contains("/Users/x/notes.md\n-old\n+new") == true)
    }

    func testCodexFailuresReachTheUserOnce() async {
        let lost = Server()
        lost.react = { message, server in
            if message["method"] as? String == "initialize" { server.emit(#"{"id":0,"result":{}}"#) }
            if message["method"] as? String == "thread/resume" { server.emit(#"{"id":1,"error":{"code":-32600,"message":"no rollout found"}}"#) }
        }
        let failed = script({ server in
            server.emit(#"{"method":"error","params":{"error":{"message":"busy"},"willRetry":true}}"#)
            server.emit(#"{"method":"turn/completed","params":{"turn":{"status":"failed","error":{"message":"{\"error\":{\"message\":\"model not supported\"}}"}}}}"#)
        }, answered: { _, _ in })
        for (server, expected) in [(lost, "no rollout found"), (failed, "model not supported")] {
            var errors: [String] = []
            for await event in codex(server).run(prompt: "x", resumeSessionID: "gone", options: .init(workingDirectory: folder)) {
                if case .error(_, let message, _) = event { errors.append(message) }
            }
            XCTAssertEqual(errors, [expected])
        }
    }

    // MARK: Claude Code

    private func question(_ id: String, _ tool: String, _ input: String) -> String {
        #"{"type":"control_request","request_id":"\#(id)","request":{"subtype":"can_use_tool","tool_name":"\#(tool)","input":\#(input)}}"#
    }

    private func claudeTurn(_ questions: [String], status: String?, replies expected: Int) async -> (cards: [String], allowed: Set<String>, asks: Int) {
        let server = Server()
        let counter = NSLock()
        var answered = 0
        var exit: (Int32) -> Void = { _ in }
        server.react = { message, server in
            if message["type"] as? String == "user" { questions.forEach(server.emit) }
            if message["type"] as? String == "control_request", let status { server.emit(status) }
            if message["type"] as? String == "control_response" {
                counter.lock(); answered += 1; let last = answered == expected; counter.unlock()
                if last { server.emit(#"{"type":"result","subtype":"success","session_id":"s","result":"ok"}"#); exit(0) }
            }
        }
        let provider = ClaudeCodeProvider(locate: { URL(fileURLWithPath: "/fake/claude") }, runOneShot: { _, _ in nil },
                                          runStreaming: { _, _, _, onLine, onExit in server.emit = onLine; exit = onExit; return server })
        var cards: [String] = []
        for await event in provider.run(prompt: "x", resumeSessionID: nil, options: .init(workingDirectory: folder)) {
            guard case .permissionRequest(let id, _, _, _) = event else { continue }
            cards.append(id)
            provider.respondToPermission(requestId: id, decision: .deny(message: "no"))
        }
        let responses = server.lines.compactMap { $0["response"] as? [String: Any] }
        let allowed = responses.filter { ($0["response"] as? [String: Any])?["behavior"] as? String == "allow" }
            .compactMap { $0["request_id"] as? String }
        return (cards, Set(allowed), server.lines.filter { $0["type"] as? String == "control_request" }.count)
    }

    func testClaudeAsksOnlyAboutChanges() async {
        let status = #"{"type":"control_response","response":{"subtype":"success","request_id":"whytap-mcp-0","response":{"mcpServers":[{"name":"mail","status":"connected","tools":[{"name":"inbox","annotations":{"readOnly":true}},{"name":"send","annotations":{}}]}]}}}"#
            .replacingOccurrences(of: "whytap-mcp-0", with: Self.statusID)
        let result = await claudeTurn([
            question("read", "mcp__mail__list_threads", "{}"),
            question("marked", "mcp__mail__inbox", "{}"),       // the name says nothing, the server does
            question("send", "mcp__mail__send", #"{"to":"a@b.c"}"#),
            question("own", "Write", #"{"file_path":"\#(folder.path)/a.md","content":"x"}"#),
            question("file", "Write", #"{"file_path":"/Users/x/a.md","content":"x"}"#),
        ], status: status, replies: 5)
        XCTAssertEqual(Set(result.cards), ["send", "file"])
        XCTAssertEqual(result.allowed, ["read", "marked", "own"])
        XCTAssertEqual(result.asks, 1, "the list of servers is asked for once")
    }

    func testClaudeStillAsksWhenTheServerListNeverComes() async {
        let result = await claudeTurn([question("marked", "mcp__mail__inbox", "{}")], status: nil, replies: 1)
        XCTAssertEqual(result.cards, ["marked"])
    }

    private static var statusID: String {
        let object = (try? JSONSerialization.jsonObject(with: Data(ClaudeActionGate.statusRequest.utf8))) as? [String: Any]
        return object?["request_id"] as? String ?? ""
    }
}
