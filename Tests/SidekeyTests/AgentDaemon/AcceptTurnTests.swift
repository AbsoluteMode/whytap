import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class AcceptTurnTests: XCTestCase {
    let server = HarnessIntegration(name: "telegram", state: .available, origin: .user,
                                    launch: .stdioFixture)
    let intent = #"{"server":"telegram","chat":"Ирина","text":"Встреча в 15:00.\n**До встречи!**"}"#
    let catalog = Data(#"{"tools":[{"name":"send_message"},{"name":"list_chats","annotations":{"readOnlyHint":true}}]}"#.utf8)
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
                    XCTAssertEqual(summary, "Ирина\n@irina · ID 12345")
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

    func testPhysicalYWhileTypingDoesNotSend() async throws {
        let keys = AgentApprovalKeys()
        var replies = [Bool]()
        let answer: (Bool) -> Void = { replies.append($0) }
        XCTAssertTrue(keys.handle(.yes, modified: false, repeating: false, decide: answer))
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertTrue(replies.isEmpty)
        XCTAssertTrue(keys.handle(.yes, modified: false, repeating: false, decide: answer))
        XCTAssertFalse(keys.handle(nil, modified: false, repeating: false, decide: answer))
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertTrue(replies.isEmpty)
        XCTAssertTrue(keys.handle(.yes, modified: false, repeating: false, decide: answer))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(keys.handle(.no, modified: false, repeating: false, decide: answer))
        XCTAssertEqual(replies, [true, false])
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
        for width in [260, 336, 400] {
            let text = width == 260 ? String(repeating: "Длинное сообщение без обрезки. ", count: 40) : "Привет! Встречаемся в 15:00 у главного входа. Тебе удобно?"
            let json = try AcceptTurn.json(["name": "send_message", "arguments": ["chat": "@irina", "text": text]] as [String: Any])
            let prompt = PermissionPrompt(id: "fixture", toolName: "telegram", summary: "Ирина\n@irina · ID 12345", inputJSON: json)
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
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("accept-\(width).png"))
            }
        }
    }
}

private extension MCPLaunch {
    static var stdioFixture: MCPLaunch { .init(transport: .stdio(command: "fake", args: [], env: [:], cwd: nil)) }
}
