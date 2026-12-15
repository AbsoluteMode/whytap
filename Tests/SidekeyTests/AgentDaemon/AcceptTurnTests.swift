import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class AcceptTurnTests: XCTestCase {
    let server = HarnessIntegration(name: "telegram", state: .available, origin: .user,
                                    launch: .stdioFixture)
    let intent = #"{"server":"telegram","chat":"Ирина","text":"Встреча в 15:00.\n**До встречи!**"}"#
    let catalog = Data(#"{"tools":[{"name":"send_message"},{"name":"send_file"},{"name":"read_messages"},{"name":"list_chats","annotations":{"readOnlyHint":true}}]}"#.utf8)
    let lookup = Data(#"{"structuredContent":{"result":[{"name":"Ирина","username":"@irina","type":"user","id":12345,"last_message":"private"}]}}"#.utf8)

    func testOneDecisionOnlyForExactPayloadAndResolvedRecipient() async throws {
        for outcome in ["yes", "no", "changed", "revoked", "dismiss", "timeout"] {
            var sends = [Data]()
            var permitted = true
            let turn = AcceptTurn(read: { _ in [self.server] }, call: { _, method, params in
                if method == "tools/list" { return self.catalog }
                if try AcceptTurn.object(params)["name"] as? String == "list_chats" { return self.lookup }
                sends.append(params)
                if outcome == "timeout" { throw MCPDirectError.timedOut }
                return Data(#"{"structuredContent":{"sent":true}}"#.utf8)
            }, allowed: { permitted })
            let stream = turn.run("request", harness: .codex, options: .init(acceptMode: true)) { _ in self.intent }
            var asked = false
            var answer = ""
            for await event in stream {
                switch event {
                case let .permissionRequest(id, name, summary, json):
                    asked = true
                    XCTAssertTrue(sends.isEmpty)
                    let prompt = PermissionPrompt(id: id, toolName: name, summary: summary, inputJSON: json)
                    XCTAssertEqual(prompt.detail, "Встреча в 15:00.\n**До встречи!**")
                    XCTAssertEqual(summary, "Ирина\n@irina")
                    XCTAssertFalse(json.contains("private"))
                    XCTAssertEqual((try AcceptTurn.object(Data(json.utf8))["arguments"] as? [String: String])?["chat"], "12345")
                    turn.decide("wrong", .allow(inputJSON: json))
                    if outcome == "revoked" { permitted = false }
                    if outcome == "dismiss" { turn.cancel() }
                    let decision: PermissionDecision = outcome == "no" ? .deny(message: "no")
                        : .allow(inputJSON: outcome == "changed" ? "{}" : json)
                    turn.decide(id, decision)
                    turn.decide(id, .allow(inputJSON: json))
                case .finalAnswer(let message): answer = message
                case .error(_, let message, let retryable):
                    XCTAssertFalse(retryable)
                    answer = message
                default: break
                }
            }
            XCTAssertTrue(asked)
            XCTAssertEqual(sends.count, ["yes", "timeout"].contains(outcome) ? 1 : 0, outcome)
            XCTAssertEqual(answer.hasPrefix("Sent to"), outcome == "yes")
            if outcome == "timeout" { XCTAssertTrue(answer.contains("Check the service")) }
        }
    }

    func testFileAndChatRequireApprovalAndHideRoutingMetadata() async throws {
        for reading in [true, false] {
            for allow in [true, false] {
                let tool = reading ? "read_messages" : "send_file"
                let path = "/srv/team/Макет.pdf"
                let args: AcceptTurn.Object = reading ? ["chat": "Ирина"] :
                    ["chat": "Ирина", "path": path, "caption": "Макет"]
                let draft = try AcceptTurn.json(["server": "telegram", "tool": tool, "arguments": args] as AcceptTurn.Object)
                var calls = [Data]()
                let turn = AcceptTurn(read: { _ in [self.server] }, call: { _, method, params in
                    if method == "tools/list" { return self.catalog }
                    if try AcceptTurn.object(params)["name"] as? String == "list_chats" { return self.lookup }
                    calls.append(params)
                    if reading {
                        return Data(#"{"structuredContent":{"messages":[{"id":777,"from":"Ирина","text":"Привет"}],"older_before_id":777}}"#.utf8)
                    }
                    return Data(#"{"structuredContent":{"sent":true}}"#.utf8)
                }, allowed: { true })
                var proposals = 0
                let stream = turn.run("request " + path, harness: .codex, options: .init(acceptMode: true)) { _ in
                    proposals += 1
                    return draft
                }
                var answer = ""
                var approved: Data?
                for await event in stream {
                    if case let .permissionRequest(id, name, summary, json) = event {
                        XCTAssertTrue(calls.isEmpty)
                        let prompt = PermissionPrompt(id: id, toolName: name, summary: summary, inputJSON: json)
                        XCTAssertEqual(summary, "Ирина\n@irina")
                        XCTAssertEqual(prompt.detail, reading ? "Read the last 20 messages" : "Макет")
                        XCTAssertEqual(prompt.attachmentPath, reading ? nil : path)
                        var expected = args
                        expected["chat"] = "12345"
                        if reading { expected["limit"] = 20 }
                        XCTAssertEqual(json, try AcceptTurn.json(["name": tool, "arguments": expected] as AcceptTurn.Object))
                        approved = Data(json.utf8)
                        turn.decide(id, allow ? .allow(inputJSON: json) : .deny(message: "no"))
                    }
                    if case let .finalAnswer(text) = event { answer = text }
                }
                XCTAssertEqual(proposals, 1)
                let reviewed = try XCTUnwrap(approved)
                XCTAssertEqual(calls, allow ? [reviewed] : [])
                XCTAssertEqual(answer, allow ? (reading ? "Ирина\nПривет" : "Sent to Ирина.") : "Cancelled.")
            }
        }
    }

    func testTelegramLimitsAndHiddenArguments() throws {
        let message = String(repeating: "а", count: 4096)
        XCTAssertNoThrow(try AcceptTurn.telegramArguments("send_message", ["chat": "A", "text": message]))
        XCTAssertThrowsError(try AcceptTurn.telegramArguments("send_message", ["chat": "A", "text": message + "а"]))
        XCTAssertThrowsError(try AcceptTurn.telegramArguments("send_file", ["chat": "A", "path": "relative"]))
        XCTAssertThrowsError(try AcceptTurn.telegramArguments("send_file", ["chat": "A", "path": "/x", "extra": 1]))
        XCTAssertThrowsError(try AcceptTurn.telegramArguments("read_messages", ["chat": "A", "before_id": 123]))
        for limit: Any in [true, 0, 201, 1.5, "20"] {
            XCTAssertThrowsError(try AcceptTurn.telegramArguments("read_messages", ["chat": "A", "limit": limit]))
        }
    }

    func testOnlyOptionChordsDecideAndHeldKeysDoNotSend() async throws {
        let keys = AgentApprovalKeys()
        var replies = [Bool]()
        func press(_ code: Int, _ flags: NSEvent.ModifierFlags, repeatKey: Bool = false) -> Bool {
            keys.handle(keyCode: UInt32(code), flags: flags, repeating: repeatKey) { replies.append($0) }
        }
        XCTAssertEqual(HotkeyConfiguration.agentAccept.contents, [.text(HotkeyGlyph.option), .text("Y")])
        XCTAssertEqual(HotkeyConfiguration.agentDecline.contents, [.text(HotkeyGlyph.option), .text("N")])
        XCTAssertTrue(press(kVK_ANSI_Y, .option))
        try await Task.sleep(for: .milliseconds(550))
        for code in [kVK_ANSI_Y, kVK_ANSI_N] {
            XCTAssertFalse(press(code, []))
            XCTAssertFalse(press(code, .command))
            XCTAssertFalse(press(code, [.option, .shift]))
            XCTAssertFalse(press(code, [.option, .command]))
            XCTAssertFalse(press(code, [.option, .control]))
            XCTAssertFalse(press(code, [.option, .function]))
            XCTAssertTrue(press(code, .option, repeatKey: true))
        }
        XCTAssertTrue(replies.isEmpty)
        XCTAssertTrue(press(kVK_ANSI_Y, .option))
        keys.reset()
        XCTAssertTrue(press(kVK_ANSI_Y, .option))
        XCTAssertTrue(press(kVK_ANSI_N, .option))
        XCTAssertTrue(press(kVK_Escape, []))
        XCTAssertEqual(replies, [true, false, false])
    }

    func testHandleAndNumericIDMustResolveToOneActualRecipient() throws {
        XCTAssertEqual(try AcceptTurn.target(lookup, matching: "@IRINA").id, "12345")
        XCTAssertEqual(try AcceptTurn.target(lookup, matching: "12345").id, "12345")
        XCTAssertThrowsError(try AcceptTurn.target(lookup, matching: "123"))
        XCTAssertThrowsError(try AcceptTurn.target(lookup, matching: "@ira"))
    }

    func testAmbiguityAndInvalidChatFailClosed() throws {
        for value in [#"{"structuredContent":{"result":[]}}"#,
                      #"{"structuredContent":{"result":[{"name":"A","id":1},{"name":"A","id":2}]}}"#,
                      #"{"structuredContent":{"result":[{"name":"A\nB","id":1}]}}"#,
                      #"{"isError":true,"structuredContent":{"result":[{"name":"A","id":1}]}}"#] {
            XCTAssertThrowsError(try AcceptTurn.target(Data(value.utf8)))
        }
    }

    func testUnavailableActionsNeverCallServer() async {
        for options in [AgentRunOptions(allowActions: false, acceptMode: true),
                        AgentRunOptions(disabledIntegrations: ["telegram"], acceptMode: true)] {
            let turn = AcceptTurn(read: { _ in [self.server] }, call: { _, _, _ in
                XCTFail("No tools may be called"); throw MCPDirectError.refused
            }, allowed: { true })
            var refused = false
            for await event in turn.run("request", harness: .claude, options: options, plan: { _ in self.intent }) {
                if case .error = event { refused = true }
                if case .permissionRequest = event { XCTFail(); turn.cancel() }
            }
            XCTAssertTrue(refused)
        }
    }

    func testGenericToolIsBoundToCatalogAndAllArgumentsAreVisible() async {
        for disabled in [false, true] {
            var api = HarnessIntegration(name: "calendar", state: .available, origin: .user, launch: .stdioFixture)
            api.disabledTools = disabled ? ["create"] : []
            var requests = 0
            let turn = AcceptTurn(read: { _ in [api] }, call: { _, method, _ in
                XCTAssertEqual(method, "tools/list")
                return Data(#"{"tools":[{"name":"create","inputSchema":{}}]}"#.utf8)
            }, allowed: { true })
            let stream = turn.run("test", harness: .codex, options: .init(acceptMode: true)) { _ in
                requests += 1
                return requests == 1 ? #"{"server":"calendar"}"# : #"{"tool":"create","arguments":{"guest":"A","hidden":42}}"#
            }
            var asked = false
            for await event in stream {
                if case let .permissionRequest(id, name, summary, json) = event {
                    asked = true
                    let prompt = PermissionPrompt(id: id, toolName: name, summary: summary, inputJSON: json)
                    XCTAssertEqual(prompt.action, "create")
                    XCTAssertTrue(prompt.detail.contains("hidden"))
                    turn.decide(id, .deny(message: "No"))
                }
            }
            XCTAssertEqual(asked, !disabled)
        }
    }

    func testCodexPlanIsFreshAndCannotLaunchIntegrations() async throws {
        let provider = CodexProvider(locate: { URL(fileURLWithPath: "/fake") }, runStreaming: { _, args, _, input, line, exit in
            XCTAssertEqual(String(decoding: input, as: UTF8.self), "draft")
            for flag in ["--ignore-user-config", "--ephemeral", "features.plugins=false", "features.apps=false",
                         "features.shell_tool=false", "mcp_servers={}", #"sandbox_mode="read-only""#] {
                XCTAssertTrue(args.contains(flag), flag)
            }
            XCTAssertFalse(args.contains("resume"))
            XCTAssertFalse(args.joined().contains("helper"))
            line(#"{"type":"item.completed","item":{"type":"agent_message","text":"draft"}}"#)
            line(#"{"type":"turn.completed"}"#)
            exit(0)
            return CodexProcessHandle.noop
        })
        let value = try await AcceptTurn.propose("draft", via: provider, options: .init(whytapMCPCommand: ["helper"]))
        XCTAssertEqual(value, "draft")
    }

    func testPlainAnswersSkipAllDiscoveryEvenWithBrokenIntegrations() async {
        for harness in [CLIProviderID.codex, .claude] {
            for actions in [false, true] {
                let turn = AcceptTurn(read: { _ in
                    XCTFail("Plain answers cannot depend on the inventory")
                    throw HarnessIntegrationsError.timedOut
                }, call: { _, _, _ in
                    XCTFail("Unexpected tool call")
                    throw MCPDirectError.refused
                }, allowed: { actions })
                var plans = 0
                let stream = turn.run("Question", harness: harness, options: .init(allowActions: actions, acceptMode: true)) { _ in
                    plans += 1
                    return #"{"answer":"ok"}"#
                }
                var answer = ""
                for await event in stream {
                    if case .finalAnswer(let text) = event { answer = text }
                    if case .permissionRequest = event { XCTFail(); turn.cancel() }
                }
                XCTAssertEqual(answer, "ok")
                XCTAssertEqual(plans, 1)
            }
        }
    }

    func testDirectActionChecksFreshPermissionsAfterDiscovery() async {
        for revoke in [true, false] {
            var steps: [String] = []
            var permitted = true
            let turn = AcceptTurn(read: { _ in
                steps.append("read")
                permitted = !revoke
                return [self.server]
            }, call: { _, method, _ in
                steps.append(method)
                return method == "tools/list" ? self.catalog : self.lookup
            }, allowed: { permitted })
            let stream = turn.run("request", harness: .codex, options: .init(acceptMode: true)) { _ in
                steps.append("draft")
                return self.intent
            }
            for await event in stream {
                if case .permissionRequest(let id, _, _, _) = event {
                    steps.append("review")
                    turn.decide(id, .deny(message: "no"))
                }
            }
            XCTAssertEqual(steps, revoke ? ["draft", "read"] : ["draft", "read", "tools/list", "tools/call", "review"])
        }
    }

    func testTelegramPluginMustBeUniqueAndCannotReplaceDisabledServer() async {
        let plugin = HarnessIntegration(name: "plugin:chat:telegram", state: .available,
                                        origin: .plugin("chat"), launch: .stdioFixture)
        let other = HarnessIntegration(name: "plugin:work:telegram", state: .available,
                                       origin: .plugin("work"), launch: .stdioFixture)
        for inventory in [[plugin], [plugin, other], [plugin, server]] {
            let turn = AcceptTurn(read: { _ in inventory }, call: { _, method, _ in
                XCTAssertEqual(inventory.count, 1)
                return method == "tools/list" ? self.catalog : self.lookup
            }, allowed: { true })
            let disabled = inventory.contains(server) ? ["telegram"] : []
            let options = AgentRunOptions(disabledIntegrations: disabled, acceptMode: true)
            var asked = false
            for await event in turn.run("request", harness: .claude, options: options, plan: { _ in self.intent }) {
                if case .permissionRequest(let id, let name, _, _) = event {
                    asked = true
                    XCTAssertEqual(name, plugin.name)
                    turn.decide(id, .deny(message: "no"))
                }
            }
            XCTAssertEqual(asked, inventory.count == 1)
        }
    }

    func testDiscoverUsesOnlyEnabledNamesAndNeverRunsAProposedServer() async {
        let hidden = HarnessIntegration(name: "not-shared", state: .available, origin: .user, launch: .stdioFixture)
        var reads = 0
        var plans = 0
        let turn = AcceptTurn(read: { _ in
            reads += 1
            return [hidden, self.server]
        }, call: { _, _, _ in
            XCTFail("A discovery request must not execute a call")
            throw MCPDirectError.refused
        }, allowed: { true })
        let options = AgentRunOptions(disabledIntegrations: ["not-shared"], acceptMode: true)
        let stream = turn.run("services?", harness: .claude, options: options) { prompt in
            plans += 1
            XCTAssertFalse(prompt.contains("not-shared"))
            if plans == 1 { return #"{"discover":true}"# }
            XCTAssertTrue(prompt.contains(#"["telegram"]"#))
            return #"{"answer":"Telegram"}"#
        }
        var events = [AgentSSEEvent]()
        for await event in stream { events.append(event) }
        XCTAssertEqual(plans, 2)
        XCTAssertEqual(reads, 1)
        XCTAssertTrue(events.contains(.finalAnswer(text: "Telegram")))
    }

    func testFlashFlagsPreserveLoginAndExcludeMemorySummaries() {
        var proposal = AgentRunOptions(acceptMode: true)
        proposal.proposalOnly = true
        let claude = ClaudeCodeProvider.arguments(proposal, resumeSessionID: nil)
        for flag in ["--restricted", "--no-session-persistence", "--disable-slash-commands",
                     "--strict-mcp-config", AgentHarnessFlags.proposalInstruction, #"{"autoMemoryEnabled":false}"#] {
            XCTAssertTrue(claude.contains(flag))
        }
        XCTAssertFalse(claude.contains("--bare"))
        XCTAssertFalse(ClaudeCodeProvider.arguments(.init(), resumeSessionID: nil).contains("--system-prompt"))
        for args in [AgentHarnessFlags.codexProposal, CodexConversation.arguments(.init())] {
            XCTAssertTrue(args.contains("memories.use_memories=false"))
            XCTAssertTrue(args.contains("memories.generate_memories=false"))
        }
        XCTAssertTrue(AgentHarnessFlags.codexProposal.contains("project_doc_max_bytes=0"))
        XCTAssertFalse(CodexConversation.arguments(.init()).contains("project_doc_max_bytes=0"))
    }

    func testOldCodexContextIsNotResumedAfterMemoryChange() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date()
        let legacy: [String: Any] = ["codex": "old", "codexUpdatedAt": now.timeIntervalSinceReferenceDate,
                                     "claude": "claude", "claudeUpdatedAt": now.timeIntervalSinceReferenceDate]
        try JSONSerialization.data(withJSONObject: legacy).write(to: url)
        let store = AgentSessionStore(fileURL: url, now: { now })
        XCTAssertNil(store.sessionID(for: .codex))
        XCTAssertEqual(store.sessionID(for: .claude), "claude")
        store.setSessionID("new", for: .codex)
        XCTAssertEqual(AgentSessionStore(fileURL: url, now: { now }).sessionID(for: .codex), "new")
    }


    func testModePersistsSeparatelyFromNormalPermission() {
        let key = UUID().uuidString
        let defaults = UserDefaults(suiteName: key)!
        defer { defaults.removePersistentDomain(forName: key) }
        let settings = AgentSettingsStore(defaults: defaults, codexConfig: .init())
        XCTAssertFalse(settings.acceptMode)
        settings.allowActions = false
        settings.acceptMode = true
        let restored = AgentSettingsStore(defaults: defaults, codexConfig: .init())
        for id in [CLIProviderID.claude, .codex] {
            XCTAssertTrue(restored.options(for: id).acceptMode)
            XCTAssertFalse(restored.options(for: id).allowActions)
        }
    }

    func testLocalTelegramCatalogWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["WHYTAP_ACCEPT_TELEGRAM_CATALOG"] == "1" else {
            throw XCTSkip("Opt in to check the configured Telegram tool list only")
        }
        let servers = try await CodexIntegrationsReader().read()
        let server = try XCTUnwrap(servers.first { $0.name == "telegram" })
        let launch = try XCTUnwrap(server.launch)
        let result = try await MCPDirectClient.perform(launch, method: "tools/list", params: Data("{}".utf8))
        let tools = try XCTUnwrap(try AcceptTurn.object(result)["tools"] as? [[String: Any]])
        XCTAssertTrue(tools.contains { $0["name"] as? String == "send_message" })
        XCTAssertTrue(tools.contains { $0["name"] as? String == "list_chats" &&
            ($0["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true })
    }

    func testCardLayout() async throws {
        let text = """
        Привет! Собрал в одном месте всё, о чём договорились на встрече. Проверь, пожалуйста, ничего ли я не упустил.

        В среду к 11:00 жду от тебя финальный текст для главной страницы. Я подберу фотографии и соберу первый вариант макета. Если успеем до обеда, в тот же день покажем его ребятам из редакции.

        В четверг предлагаю созвониться на полчаса и пройтись по замечаниям. Давай отдельно обсудим обложку и подписи к иллюстрациям.

        В пятницу с утра отправлю готовую версию на согласование. Если сроки изменятся, напиши мне, пожалуйста, до вторника.
        """
        let user = "Ирина\n@irina"
        let examples: [(String, Int, String, String, [String: Any])] = [
            ("short", 336, "send_message", user, ["text": "Привет! Встречаемся в 15:00?"]),
            ("file", 336, "send_file", user, ["path": "/srv/team/Макет.pdf", "caption": "Ира, отправляю финальный макет."]),
            ("read", 336, "read_messages", "Редакция\nGroup", ["limit": 20]),
            ("long", 336, "send_message", user, ["text": text]),
            ("narrow", 260, "send_message", user, ["text": String(repeating: "а", count: 4096)]),
            ("wide", 400, "send_message", user, ["text": text])
        ]
        for (key, width, tool, title, payload) in examples {
            var args = payload
            args["chat"] = "12345"
            let json = try AcceptTurn.json(["name": tool, "arguments": args] as [String: Any])
            let prompt = PermissionPrompt(id: "fixture", toolName: "telegram", summary: title, inputJSON: json)
            XCTAssertFalse(prompt.detail.contains("12345"))
            let view = PermissionPromptView(prompt: prompt, onAllow: {}, onDeny: {})
                .frame(width: CGFloat(width)).padding(12)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width + 24, height: 450),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(600))
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThan(host.fittingSize.height, 450)
            if let output = ProcessInfo.processInfo.environment["WHYTAP_ACCEPT_PREVIEWS"] {
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("accept-\(key).png"))
            }
        }
    }
}

private extension MCPLaunch {
    static var stdioFixture: MCPLaunch { .init(transport: .stdio(command: "fake", args: [], env: [:], cwd: nil)) }
}
