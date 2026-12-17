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
        var processIdentifier: Int32? { terminated ? nil : 1 }
    }

    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("asking-tests")

    // MARK: Codex

    private var launches = 0
    /// The app owns its harnesses; a turn does not keep one alive.
    private var kept: [InteractiveHarness] = []

    private func codex(_ server: Server, args: @escaping ([String]) -> Void = { _ in }, hard: TimeInterval = 120) -> InteractiveHarness {
        let base = CodexProvider(locate: { URL(fileURLWithPath: "/fake/codex") },
                                 runStreaming: { _, _, _, _, _, _ in XCTFail("exec cannot ask"); return CodexProcessHandle.noop })
        let harness = InteractiveHarness(base, softTimeout: hard / 2, hardTimeout: hard) { _, list, _, _, onLine, _ in
            self.launches += 1
            args(list); server.emit = onLine; return server
        }
        kept.append(harness)
        return harness
    }

    /// Handshake, then `turn` once the turn started.
    private func script(_ turn: @escaping (Server) -> Void, answered: @escaping ([String: Any], Server) -> Void) -> Server {
        let server = Server()
        server.react = { message, server in
            let id = message["id"] as? Int ?? 0
            switch (message["method"] as? String, message["id"]) {
            case ("initialize", _): server.emit(#"{"id":\#(id),"result":{}}"#)
            case ("thread/start", _), ("thread/resume", _):
                server.emit(#"{"id":\#(id),"result":{"thread":{"id":"t-1"},"approvalPolicy":"on-request","approvalsReviewer":"user","sandbox":{"type":"workspaceWrite"}}}"#)
            case ("turn/start", _): server.emit(#"{"id":\#(id),"result":{"turn":{"id":"x"}}}"#); turn(server)
            case (nil, .some): answered(message, server)
            default: break
            }
        }
        return server
    }

    private let telegramList = #"{"method":"item/completed","params":{"threadId":"t-1","turnId":"x","item":{"type":"mcpToolCall","id":"1","server":"telegram","tool":"list_chats","result":{"content":[{"type":"text","text":"[{\"id\":12345,\"name\":\"Ирина\",\"username\":\"@irina\"}]"}]}}}}"#
    private let sendQuestion = #"{"id":7,"method":"mcpServer/elicitation/request","params":{"serverName":"telegram","mode":"form","_meta":{"codex_approval_kind":"mcp_tool_call","tool_name":"send_message","tool_params":{"chat":"12345","text":"Привет"}},"message":"Allow?"}}"#
    private let finish = #"{"method":"turn/completed","params":{"threadId":"t-1","turn":{"id":"x","status":"completed"}}}"#

    func testCodexAppsGmailCardUsesNestedEmail() async {
        let server = script({ server in
            server.emit(#"{"id":7,"method":"mcpServer/elicitation/request","params":{"serverName":"codex_apps","mode":"form","_meta":{"codex_approval_kind":"mcp_tool_call","tool_name":"gmail_send_email","tool_params":{"to":"test@example.com","subject":"Subject","payload":{"body":{"content":"<p>Проверка отправки из Gmail.</p>","base64_url_content":null},"mime_type":"text/html","charset":"UTF-8"},"response_fields":["id","label_ids"]}},"message":"Allow?"}}"#)
        }, answered: { [finish] _, server in server.emit(finish) })
        let provider = codex(server, hard: 3)
        var cards = 0
        for await event in provider.run(prompt: "fixture", resumeSessionID: nil, options: .init(workingDirectory: folder)) {
            if case let .permissionRequest(id, tool, summary, input) = event {
                cards += 1
                let card = PermissionPrompt(id: id, toolName: tool, summary: summary, inputJSON: input)
                XCTAssertEqual([card.heading, card.title, card.subtitle, card.detail],
                               ["Gmail · Send email", "test@example.com", "Subject", "Проверка отправки из Gmail."])
                XCTAssertTrue(input.contains("response_fields"))
                provider.respondToPermission(requestId: id, decision: .deny(message: "fixture"))
            }
        }
        XCTAssertEqual(cards, 1)
    }

    func testCodexShowsWhoGetsTheMessageAndWaitsForTheAnswer() async throws {
        for allow in [true, false] {
            let server = script({ [telegramList, sendQuestion] server in
                server.emit(telegramList)
                server.emit(sendQuestion)
            }, answered: { [finish] _, server in
                server.emit(#"{"method":"item/completed","params":{"threadId":"t-1","turnId":"x","item":{"type":"agentMessage","id":"2","text":"Готово"}}}"#)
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
            XCTAssertEqual(provider.lastSessionID, "t-1")
            let replies = server.lines.filter { $0["id"] as? Int == 7 && $0["method"] == nil }
            XCTAssertEqual(replies.count, 1, "one decision, one answer")
            XCTAssertEqual((replies.first?["result"] as? [String: Any])?["action"] as? String, allow ? "accept" : "decline")
            let thread = try XCTUnwrap(server.lines.first { $0["method"] as? String == "thread/resume" }?["params"] as? [String: Any])
            XCTAssertEqual(thread["threadId"] as? String, "t-1")
            XCTAssertEqual(thread["approvalsReviewer"] as? String, "user")
            XCTAssertEqual(thread["approvalPolicy"] as? String, "on-request")
            XCTAssertEqual(thread["serviceTier"] as? String, "fast")
            XCTAssertTrue(arguments.contains("sandbox_workspace_write.network_access=false"))
            XCTAssertFalse(arguments.joined().contains("секрет"), "the request never reaches argv")
        }
    }

    func testWorkspaceCannotSupplyHarnessSettingsInAnyMode() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Agent.test \"\(UUID())\"")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let physical = try XCTUnwrap(realpath(directory.path, nil))
        defer { free(physical) }
        let path = AgentHarnessFlags.tomlString(String(cString: physical))
        let trust = #"projects={\#(path)={trust_level="untrusted"}}"#
        for (actions, bypass, mode) in [(true, false, "manual"), (true, true, "auto"), (false, false, "dontAsk")] {
            let options = AgentRunOptions(workingDirectory: directory, allowActions: actions, bypassMode: bypass,
                                          whytapMCPCommand: ["/fixture", "mcp"], disabledIntegrations: ["off"])
            let args = CodexConversation.arguments(options, directory: directory, configured: ["off", "mail"])
            XCTAssertTrue(args.contains(trust))
            XCTAssertTrue(args.contains("mcp_servers.off.enabled=false"))
            XCTAssertTrue(args.contains(#"mcp_servers.whytap.command="/fixture""#))
            if options.asksBeforeActions {
                XCTAssertTrue(args.contains(#"mcp_servers.mail.default_tools_approval_mode="writes""#))
            }
            for resume in [nil, "session"] as [String?] {
                let claude = ClaudeCodeProvider.arguments(options, resumeSessionID: resume)
                XCTAssertTrue(claude.joined(separator: " ").contains("--setting-sources user --permission-mode \(mode)"))
                XCTAssertTrue(claude.contains("--mcp-config"))
                XCTAssertTrue(claude.contains(where: { $0.contains("mcp__off") }))
                if options.asksBeforeActions { continue }
                var fallback = options
                fallback.disabledIntegrations = [] // No user configuration lookup in this fixture.
                var captured: [String] = []
                let provider = CodexProvider(locate: { URL(fileURLWithPath: "/fake/codex") },
                    runStreaming: { _, args, _, _, _, exit in captured = args; exit(0); return CodexProcessHandle.noop })
                for await _ in provider.run(prompt: "fixture", resumeSessionID: resume, options: fallback) {}
                XCTAssertTrue(captured.contains(trust))
                XCTAssertEqual(captured.contains("resume"), resume != nil)
            }
        }
    }

    func testCodexIsToldToAskAboutEveryServerItCanBeToldAbout() {
        func arguments(bypass: Bool) -> [String] {
            CodexConversation.arguments(.init(bypassMode: bypass, disabledIntegrations: ["telegram"]), directory: folder, configured: ["telegram", "bad name"])
        }
        for flag in [#"mcp_servers.telegram.default_tools_approval_mode="writes""#, "mcp_servers.telegram.enabled=false",
                     #"approvals_reviewer="user""#, "memories.use_memories=false"] {
            XCTAssertTrue(arguments(bypass: false).contains(flag), flag)
        }
        XCTAssertFalse(arguments(bypass: false).joined().contains("bad name"), "an override Codex could not read stops it from starting")
        XCTAssertTrue(arguments(bypass: true).contains(#"approvals_reviewer="auto_review""#))
    }

    /// The warm process keeps asking: one launch, a card in each turn.
    func testFollowUpInTheSameProcessAsksAgainAndBypassStartsAnother() async {
        let server = script({ [sendQuestion] server in server.emit(sendQuestion) }, answered: { [finish] _, server in server.emit(finish) })
        let provider = codex(server)
        var cards = 0
        provider.prepare(.init(workingDirectory: folder), resume: nil)
        for _ in 0..<2 {
            for await event in provider.run(prompt: "x", resumeSessionID: provider.lastSessionID, options: .init(workingDirectory: folder)) {
                guard case .permissionRequest(let id, _, _, let input) = event else { continue }
                cards += 1
                provider.respondToPermission(requestId: id, decision: .allow(inputJSON: input))
            }
        }
        XCTAssertEqual(cards, 2)
        XCTAssertEqual(launches, 1)
        provider.prepare(.init(workingDirectory: folder, bypassMode: true), resume: provider.lastSessionID)
        provider.shutdownAndWait()
        XCTAssertEqual(launches, 2, "another policy is another process")
    }

    /// `codex exec` would act without the card.
    func testCodexExecRefusesATurnThatMustAsk() async {
        let provider = CodexProvider(locate: { URL(fileURLWithPath: "/fake/codex") },
                                     runStreaming: { _, _, _, _, _, _ in XCTFail("must not start"); return CodexProcessHandle.noop })
        var failed = false
        for await event in provider.run(prompt: "x", resumeSessionID: nil, options: .init(workingDirectory: folder)) {
            if case .error = event { failed = true }
        }
        XCTAssertTrue(failed)
    }

    func testCodexAnswersQuestionsAboutReadingItself() async {
        let expected = 5
        let counter = NSLock()
        var replies = 0
        let server = script({ server in
            // Unmarked reading tool, network read, the Agent's own file, a server's own form, unknown request.
            server.emit(#"{"id":1,"method":"mcpServer/elicitation/request","params":{"serverName":"telegram","_meta":{"codex_approval_kind":"mcp_tool_call","tool_name":"read_messages","tool_params":{}}}}"#)
            server.emit(#"{"id":2,"method":"item/commandExecution/requestApproval","params":{"itemId":"a","command":"/bin/zsh -lc 'gh pr list'"}}"#)
            server.emit(#"{"method":"item/started","params":{"threadId":"t-1","turnId":"x","item":{"type":"fileChange","id":"f","changes":[{"path":"\#(self.folder.path)/a.md","kind":{"type":"add"},"diff":"x"}]}}}"#)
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
            server.emit(#"{"method":"item/started","params":{"threadId":"t-1","turnId":"x","item":{"type":"fileChange","id":"f","changes":[{"path":"/Users/x/notes.md","kind":{"type":"update"},"diff":"-old\n+new"}]}}}"#)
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
            let id = message["id"] as? Int ?? 0
            if message["method"] as? String == "initialize" { server.emit(#"{"id":\#(id),"result":{}}"#) }
            if message["method"] as? String == "thread/resume" { server.emit(#"{"id":\#(id),"error":{"code":-32600,"message":"no rollout found"}}"#) }
        }
        let failed = script({ server in
            server.emit(#"{"method":"error","params":{"threadId":"t-1","turnId":"x","error":{"message":"busy"},"willRetry":true}}"#)
            server.emit(#"{"method":"turn/completed","params":{"threadId":"t-1","turn":{"id":"x","status":"failed","error":{"message":"{\"error\":{\"message\":\"model not supported\"}}"}}}}"#)
        }, answered: { _, _ in })
        for (server, expected) in [(lost, "no rollout found"), (failed, "model not supported")] {
            var errors: [String] = []
            for await event in codex(server).run(prompt: "x", resumeSessionID: "t-1", options: .init(workingDirectory: folder)) {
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
        server.react = { message, server in
            if message["type"] as? String == "user" { questions.forEach(server.emit) }
            if message["type"] as? String == "control_request", let status { server.emit(status) }
            if message["type"] as? String == "control_response" {
                counter.lock(); answered += 1; let last = answered == expected; counter.unlock()
                if last { server.emit(#"{"type":"result","subtype":"success","session_id":"s","result":"ok"}"#) }
            }
        }
        let provider = InteractiveHarness(ClaudeCodeProvider(locate: { URL(fileURLWithPath: "/fake/claude") })) { _, _, _, _, onLine, _ in
            server.emit = onLine; return server
        }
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
