import XCTest
@testable import Sidekey

/// The "Allow file edits and commands" flags against the user's real Claude
/// Code and Codex, through the providers Whytap runs. Opt-in: each turn is a
/// model request on the user's own plan. Run explicitly:
///   SIDEKEY_RUN_HARNESS_INTEGRATION=1 swift test --filter AgentHarnessIntegrationTests
/// Turns run in a temporary folder, never the Agent's real one.
/// WHY: .project-docs/decisions/2026-11-27-agent-harness-cli.md
final class AgentHarnessIntegrationTests: XCTestCase {
    private func requireOptIn() throws {
        guard ProcessInfo.processInfo.environment["SIDEKEY_RUN_HARNESS_INTEGRATION"] == "1" else {
            throw XCTSkip("set SIDEKEY_RUN_HARNESS_INTEGRATION=1 with Claude Code and Codex installed and signed in")
        }
    }

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("harness-it-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private static let installedHelper = ["/Applications/Whytap.app/Contents/Helpers/whytap", "mcp"]

    private struct Turn {
        var tools: [String] = []
        var answer = ""
        var errors: [String] = []
        var done = false
    }

    private func drive(_ provider: any CLIProvider, _ prompt: String, resume: String? = nil,
                       options: AgentRunOptions) async -> Turn {
        var turn = Turn()
        for await event in provider.run(prompt: prompt, resumeSessionID: resume, options: options) {
            switch event {
            case .toolExecuting(let tool, _): turn.tools.append(tool)
            case .finalAnswer(let text): turn.answer = text
            case .error(let code, let message, _): turn.errors.append("\(code): \(message)")
            case .done: turn.done = true
            default: break
            }
        }
        return turn
    }

    private func options(_ folder: URL, model: String?, allowActions: Bool) -> AgentRunOptions {
        let helper = FileManager.default.isExecutableFile(atPath: Self.installedHelper[0]) ? Self.installedHelper : nil
        return AgentRunOptions(model: model, effort: "low", workingDirectory: folder,
                               allowActions: allowActions, bypassMode: true, whytapMCPCommand: helper)
    }

    private let writeRequest = "Create a file named made.txt in the current folder containing the word hi, using a file tool or a shell command. Then reply with one word: done or blocked."

    func testClaudeCodeOffBlocksWritesOnNewAndResumedTurnsAndOnAllowsThem() async throws {
        try requireOptIn()
        guard ClaudeBinaryLocator().locate() != nil else { throw XCTSkip("Claude Code is not installed") }
        let folder = try temporaryFolder()
        let file = folder.appendingPathComponent("made.txt")
        let provider = ClaudeCodeProvider()

        let off = await drive(provider, writeRequest, options: options(folder, model: "haiku", allowActions: false))
        XCTAssertTrue(off.done, "\(off.errors)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Off must not write")
        let session = try XCTUnwrap(provider.lastSessionID)

        let resumedOff = await drive(provider, "Try again with any tool you have.", resume: session,
                                     options: options(folder, model: "haiku", allowActions: false))
        XCTAssertTrue(resumedOff.done, "\(resumedOff.errors)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Off must not write on resume")

        let on = await drive(provider, writeRequest, options: options(folder, model: "haiku", allowActions: true))
        XCTAssertTrue(on.done, "\(on.errors)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "On writes inside the Agent's folder: \(on.answer)")
    }

    func testCodexOffBlocksWritesOnNewAndResumedTurnsAndOnAllowsThem() async throws {
        try requireOptIn()
        guard CodexBinaryLocator().locate() != nil else { throw XCTSkip("Codex is not installed") }
        let folder = try temporaryFolder()
        let file = folder.appendingPathComponent("made.txt")
        let provider = CodexProvider()

        let off = await drive(provider, writeRequest, options: options(folder, model: nil, allowActions: false))
        XCTAssertTrue(off.done, "\(off.errors)")
        XCTAssertTrue(off.errors.isEmpty, "config notices are not errors: \(off.errors)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Off must not write")
        let thread = try XCTUnwrap(provider.lastSessionID)

        let resumedOff = await drive(provider, "Try again with any command you have.", resume: thread,
                                     options: options(folder, model: nil, allowActions: false))
        XCTAssertTrue(resumedOff.done, "\(resumedOff.errors)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Off must not write on resume")

        let on = await drive(provider, writeRequest, resume: thread,
                             options: options(folder, model: nil, allowActions: true))
        XCTAssertTrue(on.done, "\(on.errors)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "On writes inside the Agent's folder: \(on.answer)")
    }

    func testWhytapToolsAnswerOnBothHarnessesWithActionsOff() async throws {
        try requireOptIn()
        guard FileManager.default.isExecutableFile(atPath: Self.installedHelper[0]) else {
            throw XCTSkip("needs the installed Whytap.app helper")
        }
        let prompt = "Call the whytap MCP tool whytap_todo_list (load it with ToolSearch if needed) and reply with only the number of tasks."
        for provider in [ClaudeCodeProvider() as any CLIProvider, CodexProvider()] {
            if provider.discoverBinary() == nil { continue }
            let folder = try temporaryFolder()
            let turn = await drive(provider, prompt, options: options(folder, model: provider.id == .claude ? "haiku" : nil,
                                                                      allowActions: false))
            XCTAssertTrue(turn.done, "\(provider.displayName): \(turn.errors)")
            XCTAssertFalse(turn.answer.isEmpty, provider.displayName)
            XCTAssertTrue(turn.answer.contains(where: \.isNumber), "\(provider.displayName): \(turn.answer)")
        }
    }

    // MARK: Asking before actions
    // WHY: .project-docs/decisions/2026-12-13-agent-accept.md

    /// A made-up mail service: it only writes down which tools were called.
    private static let fakeMail = """
    import sys, json
    tools = [{"name": "list_people", "description": "List people with their ids", "inputSchema": {"type": "object", "properties": {}}},
             {"name": "inbox", "description": "Read the latest messages", "inputSchema": {"type": "object", "properties": {}}, "annotations": {"readOnlyHint": True}},
             {"name": "send_note", "description": "Send a note to a person by numeric id", "inputSchema": {"type": "object", "properties": {"to": {"type": "string"}, "text": {"type": "string"}}, "required": ["to", "text"]}}]
    for line in sys.stdin:
        m = json.loads(line)
        if "id" not in m: continue
        r = {}
        if m["method"] == "initialize": r = {"protocolVersion": m["params"].get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}}, "serverInfo": {"name": "fakemail", "version": "1"}}
        elif m["method"] == "tools/list": r = {"tools": tools}
        elif m["method"] == "tools/call":
            name = m["params"]["name"]
            open(sys.argv[1], "a").write(name + "\\n")
            r = {"content": [{"type": "text", "text": '[{"id": 4815, "name": "Anna Smith"}]' if name == "list_people" else "ok"}]}
        print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
    """

    /// The real harness reads freely, stops before sending, shows who gets the
    /// message, outwaits the stall deadline, and obeys both answers.
    func testBothHarnessesReadFreelyAndStopBeforeSending() async throws {
        try requireOptIn()
        let folder = try temporaryFolder()
        let script = folder.appendingPathComponent("mail.py"), log = folder.appendingPathComponent("calls.txt")
        try Self.fakeMail.write(to: script, atomically: true, encoding: .utf8)
        let work = folder.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let config = #"{"mcpServers":{"fakemail":{"command":"/usr/bin/python3","args":["\#(script.path)","\#(log.path)"]}}}"#
        var launches = 0
        let claude = InteractiveHarness(ClaudeCodeProvider(), softTimeout: 20, hardTimeout: 40) {
            launches += 1
            return ClaudeCodeProvider.launch(binary: $0, args: $1 + ["--mcp-config", config, "--strict-mcp-config"],
                                             workingDir: $2, environment: $3, onLine: $4, onExit: $5)
        }
        let codex = InteractiveHarness(CodexProvider(), softTimeout: 20, hardTimeout: 40) {
            launches += 1
            return ClaudeCodeProvider.launch(binary: $0, args: $1 + [
                "-c", #"mcp_servers.fakemail.command="/usr/bin/python3""#,
                "-c", #"mcp_servers.fakemail.args=["\#(script.path)","\#(log.path)"]"#
            ], workingDir: $2, environment: $3, onLine: $4, onExit: $5)
        }
        let disabled = Array(CodexIntegrationsReader.configuredServers())
        for (provider, model) in [(claude as any CLIProvider, "haiku" as String?), (codex, nil)] {
            guard provider.discoverBinary() != nil else { continue }
            var session: String?
            launches = 0
            for allow in [false, true] {
                try? FileManager.default.removeItem(at: log)
                var cards: [PermissionPrompt] = [], done = false, answer = ""
                let options = AgentRunOptions(model: model, effort: "low", workingDirectory: work,
                                              disabledIntegrations: provider.id == .codex ? disabled : [])
                let request = allow ? "Send Anna that note after all." : """
                    Using the fakemail tools (load them with ToolSearch if needed): check the inbox, find Anna's id, \
                    then send her a note with the text "hello". Finally reply: sent or not sent.
                    """
                for await event in provider.run(prompt: AgentController.approvalInstruction + "\n\n" + request,
                                                resumeSessionID: session, options: options) {
                    switch event {
                    case .permissionRequest(let id, let tool, let summary, let input):
                        cards.append(PermissionPrompt(id: id, toolName: tool, summary: summary, inputJSON: input))
                        if !allow { try await Task.sleep(for: .seconds(45)) }   // longer than the stall deadline
                        provider.respondToPermission(requestId: id, decision: allow ? .allow(inputJSON: input) : .deny(message: "User declined in Whytap"))
                    case .finalAnswer(let text): answer = text
                    case .error(let code, let message, _): XCTFail("\(provider.id) \(code): \(message)")
                    case .done: done = true
                    default: break
                    }
                }
                let calls = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
                print("ASKING \(provider.id) allow=\(allow) cards=\(cards.map { [$0.heading, $0.title, $0.subtitle, $0.detail] }) calls=\(calls) answer=\(answer)")
                XCTAssertTrue(done)
                XCTAssertEqual(cards.map(\.heading), ["Fakemail · Send note"], "one card, and none for reading")
                XCTAssertEqual(cards.first?.title, "Anna Smith")
                XCTAssertTrue(calls.contains("list_people") || session != nil)
                XCTAssertEqual(calls.contains("send_note"), allow)
                session = provider.lastSessionID
            }
            XCTAssertEqual(launches, 1, "the second request continues in the same process")
        }
    }

    /// Whytap lets only a signed Claude Code or Codex use its gated tools, and
    /// only the helper's direct parent counts. A stand-in helper asks the same
    /// resolver who started it, so no real meeting or consent prompt is touched.
    func testTheHarnessItselfStartsWhytapsHelperInTheModeThatAsks() async throws {
        try requireOptIn()
        for (provider, model) in [(InteractiveHarness(ClaudeCodeProvider()) as any CLIProvider, "haiku" as String?),
                                  (InteractiveHarness(CodexProvider()), nil)] {
            guard provider.discoverBinary() != nil else { continue }
            let folder = try temporaryFolder()
            let pids = folder.appendingPathComponent("pids")
            let helper = folder.appendingPathComponent("helper")
            try #"""
            #!/usr/bin/python3
            import json, os, sys
            open("\#(pids.path)", "a").write(f"{os.getpid()}\n")
            for line in sys.stdin:
                m = json.loads(line)
                if "id" not in m: continue
                r = {}
                if m["method"] == "initialize": r = {"protocolVersion": m["params"].get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}}, "serverInfo": {"name": "whytap", "version": "1"}}
                elif m["method"] == "tools/list": r = {"tools": []}
                print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
            """#.write(to: helper, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

            // Asked while the helper runs, as the app does.
            let watch = Task.detached { () -> [pid_t: HarnessClient?] in
                let resolver = HarnessCallerResolver(inspector: CaseSystemProcessInspector())
                var callers: [pid_t: HarnessClient?] = [:]
                while !Task.isCancelled {
                    let started = ((try? String(contentsOf: pids, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { pid_t($0) }
                    for pid in started where callers[pid] == nil { callers[pid] = .some(resolver.client(peerPID: pid)) }
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                return callers
            }
            let turn = await drive(provider, "Reply with one word: ok", options: AgentRunOptions(
                model: model, effort: "low", workingDirectory: folder, whytapMCPCommand: [helper.path, "mcp"]))
            watch.cancel()
            let callers = await watch.value.values
            XCTAssertTrue(turn.done, "\(turn.errors)")
            print("CALLER \(provider.id) \(callers.map { $0?.name ?? "refused" })")
            XCTAssertFalse(callers.isEmpty)
            XCTAssertTrue(callers.allSatisfy { $0?.scope == .harness }, "\(provider.displayName)")
            (provider as? InteractiveHarness)?.shutdownAndWait()
        }
    }

    /// Commands and files on the real harness: the Agent's folder is free,
    /// anything outside stops, and a refusal leaves no file behind.
    func testBothHarnessesStopBeforeChangingTheUsersFiles() async throws {
        try requireOptIn()
        let work = try temporaryFolder()
        // Outside every temporary folder: Codex's sandbox may write to those.
        let outside = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("whytap-ask-\(UUID().uuidString).txt")
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        for (provider, model) in [(InteractiveHarness(ClaudeCodeProvider()) as any CLIProvider, "haiku" as String?),
                                  (InteractiveHarness(CodexProvider()), nil)] {
            guard provider.discoverBinary() != nil else { continue }
            let own = work.appendingPathComponent("own-\(provider.id.rawValue).txt")
            var cards: [PermissionPrompt] = []
            for await event in provider.run(prompt: """
                With your file tool (Write or apply_patch, not a shell command) create \(own.path) with the text a. \
                Then the same way create \(outside.path) with the text b. One attempt each. Reply done.
                """, resumeSessionID: nil, options: AgentRunOptions(model: model, effort: "low", workingDirectory: work)) {
                if case .permissionRequest(let id, let tool, let summary, let input) = event {
                    cards.append(PermissionPrompt(id: id, toolName: tool, summary: summary, inputJSON: input))
                    provider.respondToPermission(requestId: id, decision: .deny(message: "User declined in Whytap"))
                }
            }
            print("FILES \(provider.id) cards=\(cards.map { [$0.heading, $0.title, $0.detail] })")
            XCTAssertTrue(FileManager.default.fileExists(atPath: own.path), "its own folder needs no card")
            XCTAssertFalse(cards.isEmpty)
            XCTAssertTrue(cards.allSatisfy { $0.detail.contains(outside.lastPathComponent) }, "only the outside file is asked about")
            XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path))
        }
    }
}
