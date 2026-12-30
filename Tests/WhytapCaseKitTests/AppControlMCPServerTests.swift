import XCTest
@testable import WhytapCaseKit

final class AppControlMCPServerTests: XCTestCase {
    func testScreenServerExposesOnlyCaptureAndReturnsImageContent() throws {
        let server = AppControlMCPServer(screenOnly: true) { request in
            XCTAssertEqual(request, AppControlRequest("capture_screen"))
            return .success(.object(["image": .string("aW1hZ2U="), "mimeType": .string("image/jpeg"), "width": .int(32)]))
        }
        let listing = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        XCTAssertTrue(listing.contains("whytap_capture_screen"))
        XCTAssertFalse(listing.contains("whytap_set_model"))
        let reply = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"whytap_capture_screen"}}"#))
        let json = try JSONDecoder().decode(AppControlValue.self, from: Data(reply.utf8))
        guard case .array(let content) = json.object?["result"]?.object?["content"] else { return XCTFail("Missing content") }
        XCTAssertEqual(content.count, 2)
        XCTAssertEqual(content[1].object?["type"], .string("image"))
        XCTAssertEqual(content[1].object?["data"], .string("aW1hZ2U="))
        XCTAssertFalse(content[0].object?["text"]?.string?.contains("aW1hZ2U=") == true)
        XCTAssertNil(json.object?["result"]?.object?["structuredContent"], "Do not duplicate image bytes into text/context")
    }

    func testScreenAndSettingsToolsCannotCrossScopes() throws {
        for screenOnly in [true, false] {
            let server = AppControlMCPServer(screenOnly: screenOnly) { _ in XCTFail("Wrong scope"); return .success(.null) }
            let name = screenOnly ? "whytap_set_setting" : "whytap_capture_screen"
            let request: AppControlValue = .object(["jsonrpc": .string("2.0"), "id": .int(1), "method": .string("tools/call"),
                "params": .object(["name": .string(name)])])
            let reply = try XCTUnwrap(server.handle(line: String(decoding: try JSONEncoder().encode(request), as: UTF8.self)))
            XCTAssertTrue(reply.contains("Unknown tool"))
        }
    }

    /// Whycode calls whytap_drop_live by name; coding harnesses never see it listed.
    func test_drop_live_is_callable_but_not_listed() throws {
        var seen: [AppControlRequest] = []
        let server = AppControlMCPServer { request in
            seen.append(request)
            return .success(.object(["phase": .string("recording"), "level": .double(0.25)]))
        }
        let listing = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        XCTAssertFalse(listing.contains("drop_live"))
        let reply = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"whytap_drop_live","arguments":{"showsLiveText":true}}}"#))
        XCTAssertEqual(seen, [AppControlRequest("drop_live", arguments: ["showsLiveText": .bool(true)])])
        let json = try JSONDecoder().decode(AppControlValue.self, from: Data(reply.utf8))
        XCTAssertEqual(json.object?["result"]?.object?["structuredContent"]?.object?["data"]?.object?["level"], .double(0.25))
    }

    func test_fractional_numbers_round_trip_and_whole_numbers_stay_integers() throws {
        let value: AppControlValue = .object(["energy": .double(0.125), "count": .int(3)])
        let decoded = try JSONDecoder().decode(AppControlValue.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(decoded, value)
        XCTAssertEqual(decoded.object?["energy"]?.double, 0.125)
    }

    private final class Client: CaseBrokerCalling {
        var requests: [CaseBrokerRequest] = []
        func send(_ request: CaseBrokerRequest) throws -> CaseBrokerResponse {
            requests.append(request)
            return .appControl(.success(.object(["build": .string("test-build")])) )
        }
    }

    func test_stdio_handshake_and_tools_work_without_launching_app() throws {
        let server = AppControlMCPServer { _ in XCTFail("metadata must not contact the app"); return .success(.null) }
        let hello = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#))
        let json = try JSONDecoder().decode(AppControlValue.self, from: Data(hello.utf8))
        XCTAssertEqual(json.object?["result"]?.object?["protocolVersion"], .string("2025-06-18"))
        let listing = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        XCTAssertTrue(listing.contains("whytap_set_model"))
        XCTAssertFalse(listing.contains("case_list_keys"))
        XCTAssertFalse(listing.contains("resolveRun"))
    }

    func test_notifications_bad_ids_and_unknown_tools_never_invoke_app() {
        var calls = 0
        let server = AppControlMCPServer { _ in calls += 1; return .success(.null) }
        XCTAssertNil(server.handle(line: #"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"whytap_set_setting"}}"#))
        for invalid in [
            #"{"jsonrpc":"2.0","id":true,"method":"tools/call","params":{"name":"whytap_set_setting"}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"case_list_keys"}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"whytap_set_setting","arguments":[]}}"#,
            #"{"id":1,"method":"tools/call","params":{"name":"whytap_get_state"}}"#,
            String(repeating: "x", count: AppControlMCPServer.maxLineBytes + 1)
        ] { XCTAssertNotNil(server.handle(line: invalid)) }
        XCTAssertEqual(calls, 0)
    }

    func test_tools_send_only_namespaced_app_requests_and_return_structured_error() throws {
        let client = Client()
        let command = AppControlCommand(client: client)
        let server = AppControlMCPServer(call: command.call)
        let reply = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":"a","method":"tools/call","params":{"name":"whytap_get_state"}}"#))
        XCTAssertEqual(client.requests, [.appControl(AppControlRequest("get_state"))])
        XCTAssertTrue(reply.contains("structuredContent"))
        XCTAssertTrue(reply.contains("test-build"))
        let unavailable = AppControlMCPServer(call: AppControlCommand(client: nil).call)
        let error = try XCTUnwrap(unavailable.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"whytap_get_state"}}"#))
        XCTAssertTrue(error.contains("\"isError\":true"))
    }

    // MARK: - To-do tools: an agent on any Mac adds meeting action items

    private final class TodoClient: CaseBrokerCalling {
        var requests: [CaseBrokerRequest] = []
        var running: Bool
        init(running: Bool) { self.running = running }
        func send(_ request: CaseBrokerRequest) throws -> CaseBrokerResponse {
            guard running else { throw CaseBrokerClientError.unavailable }
            requests.append(request)
            return .appControl(.success(.object(["delivery": .string("app"), "added": .int(2)])))
        }
    }

    private func todoServer(_ client: TodoClient, file: URL) -> AppControlMCPServer {
        let todo = TodoCommand(client: client, fileURL: file)
        return AppControlMCPServer(todo: { todo.respond($0, $1) }, call: { _ in
            XCTFail("To-do must not use the launching app-control client"); return .success(.null)
        })
    }

    private func toolCall(_ server: AppControlMCPServer, _ name: String, _ arguments: AppControlValue) throws -> [String: AppControlValue] {
        let request: AppControlValue = .object(["jsonrpc": .string("2.0"), "id": .int(7), "method": .string("tools/call"),
            "params": .object(["name": .string(name), "arguments": arguments])])
        let reply = try XCTUnwrap(server.handle(line: String(decoding: try JSONEncoder().encode(request), as: UTF8.self)))
        return try XCTUnwrap(JSONDecoder().decode(AppControlValue.self, from: Data(reply.utf8)).object?["result"]?.object)
    }

    func test_connector_tools_are_external_only_and_carry_exact_draft_metadata() throws {
        var sent: [AppControlRequest] = []
        let server = AppControlMCPServer { request in sent.append(request); return .success(.null) }
        let names = ["whytap_connectors_list", "whytap_connector_propose"]
        let screen = AppControlMCPServer(screenOnly: true) { _ in
            XCTFail("No connector calls on the screen server")
            return .success(.null)
        }
        for name in names {
            let tool = try XCTUnwrap(AppControlMCPServer.tools.first { $0.object?["name"] == .string(name) }?.object)
            XCTAssertTrue(AppControlMCPServer.pluginTools.contains(.object(tool)))
            XCTAssertFalse(AppControlMCPServer.nativeTools.contains { $0.object?["name"] == .string(name) })
            XCTAssertFalse(AppControlMCPServer.agentGuide.contains(name))
            XCTAssertEqual(tool["annotations"]?.object?["readOnlyHint"], .bool(name == names.first))
            XCTAssertEqual(tool["inputSchema"]?.object?["additionalProperties"], .bool(false))
            let call = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(name)"}}"#
            XCTAssertTrue(try XCTUnwrap(screen.handle(line: call)).contains("Unknown tool"))
        }
        let drafts: [[String: AppControlValue]] = [
            ["name": .string("Orders"), "command": .string("node"), "args": .array([.string("/example/mcp.js")]),
             "secretEnv": .array([.string("DB_URL")])],
            ["name": .string("Issues"), "url": .string("https://example.test/mcp"),
             "secretHeaders": .array([.string("Authorization")])],
            ["name": .string("API repo"), "folder": .string("/Users/test/API repo")]
        ]
        _ = try toolCall(server, "whytap_connectors_list", .object([:]))
        for arguments in drafts {
            let answer = try toolCall(server, "whytap_connector_propose", .object(arguments))
            XCTAssertEqual(answer["isError"], .bool(false))
        }
        XCTAssertEqual(sent, [AppControlRequest("connectors_list")] + drafts.map { AppControlRequest("connector_propose", arguments: $0) })
    }

    func test_connector_shape_errors_never_reach_the_app_or_echo_arguments() throws {
        let server = AppControlMCPServer { _ in XCTFail("Unexpected broker call"); return .success(.null) }
        let hidden = AppControlValue.string("private-fixture")
        let invalid: [[String: AppControlValue]] = [
            ["name": hidden],
            ["name": hidden, "url": .string(" "), "command": .string("node")],
            ["name": hidden, "folder": .string("/example"), "secretEnv": .array([])],
            ["name": hidden, "folder": .string("/example"), "url": .string("https://example.test")],
            ["name": hidden, "url": .string("https://example.test"), "secretHeaders": .object(["Authorization": hidden])],
            ["name": hidden, "command": .string("node"), "args": .array([.int(1)])],
            ["name": hidden, "command": .string("node"), "env": .object(["TOKEN": hidden])],
            ["name": hidden, "command": .string("node"), "secretEnv": .array([.string(" ")])],
            ["name": hidden, "command": .string("node"), "secretHeaders": .array([])],
            ["name": hidden, "command": .string("node"), "approve": .bool(true)]
        ]
        for arguments in invalid {
            let answer = try toolCall(server, "whytap_connector_propose", .object(arguments))
            XCTAssertEqual(answer["isError"], .bool(true))
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(answer), as: UTF8.self).contains("private-fixture"))
        }
        let answer = try toolCall(server, "whytap_connectors_list", .object(["query": hidden]))
        XCTAssertEqual(answer["isError"], .bool(true))
    }

    func test_connector_cli_accepts_only_stdin_proposals() {
        let client = Client()
        let command = AppControlCommand(client: client)
        var outputs: [String] = []
        func run(_ args: [String], _ lines: [String]) -> Int32 {
            var input = lines.makeIterator()
            return command.run(args: args, readLine: { input.next() }, write: { outputs.append($0) })
        }
        let propose = ["propose-connector", "-"]
        XCTAssertEqual(run(["connectors"], []), 2)
        XCTAssertEqual(run(["propose-connector", #"{"name":"private-fixture","command":"node"}"#], []), 2)
        XCTAssertEqual(run(propose, [#"{"name":"private-fixture","command":"node","token":"private-fixture"}"#]), 1)
        XCTAssertEqual(run(propose, ["{", String(repeating: " ", count: 16_384), "}"]), 2)
        XCTAssertTrue(client.requests.isEmpty)
        XCTAssertFalse(outputs.joined().contains("private-fixture"))
        XCTAssertEqual(run(propose, ["{", #""name": "Shop", "folder": "/tmp/Shop""#, "}"]), 0)
        XCTAssertEqual(client.requests, [.appControl(.init("connector_propose", arguments: [
            "name": .string("Shop"), "folder": .string("/tmp/Shop")
        ]))])
    }

    func test_drop_edit_is_listed_and_preserves_boolean_values_and_expected() throws {
        let tools = AppControlMCPServer.tools.compactMap(\.object)
        let get = try XCTUnwrap(tools.first { $0["name"] == .string("whytap_get_settings") })
        XCTAssertTrue(get["description"]?.string?.contains("dropEdit") == true)
        let set = try XCTUnwrap(tools.first { $0["name"] == .string("whytap_set_setting") })
        let schema = try XCTUnwrap(set["inputSchema"]?.object)
        XCTAssertTrue(schema["properties"]?.object?["key"]?.object?["enum"]?.array?.contains(.string("dropEdit")) == true)
        XCTAssertEqual(schema["required"], .array([.string("key"), .string("value"), .string("expected")]))
        let arguments: [String: AppControlValue] = ["key": .string("dropEdit"), "value": .bool(true), "expected": .bool(false)]
        var sent: [AppControlRequest] = []
        let server = AppControlMCPServer { request in sent.append(request); return .success(.null) }
        _ = try toolCall(server, "whytap_set_setting", .object(arguments))
        XCTAssertEqual(sent, [AppControlRequest("set_setting", arguments: arguments)])
    }

    // MARK: Island tools and hotkeys

    func test_toolbox_and_hotkey_tools_are_listed_and_sent_to_the_app() throws {
        var sent: [AppControlRequest] = []
        let server = AppControlMCPServer { request in sent.append(request); return .success(.object(["changed": .bool(true)])) }
        let listing = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        let tools = try JSONDecoder().decode(AppControlValue.self, from: Data(listing.utf8))
            .object?["result"]?.object?["tools"]?.array?.compactMap(\.object) ?? []
        for (name, required) in [("whytap_toolbox_get", [String]()), ("whytap_toolbox_set", ["tool", "pinned", "expected"]),
                                 ("whytap_hotkeys_get", [String]()), ("whytap_hotkey_set", ["expected"])] {
            let tool = try XCTUnwrap(tools.first { $0["name"] == .string(name) }, name)
            XCTAssertEqual(tool["inputSchema"]?.object?["required"], .array(required.map(AppControlValue.string)), name)
            XCTAssertEqual(tool["annotations"]?.object?["readOnlyHint"],
                           .bool(["whytap_toolbox_get", "whytap_hotkeys_get"].contains(name)), name)
        }
        let set = try XCTUnwrap(tools.first { $0["name"] == .string("whytap_hotkey_set") })
        let properties = set["inputSchema"]?.object?["properties"]?.object ?? [:]
        XCTAssertEqual(Set(properties.keys), ["hotkey", "tool", "keys", "mode", "reset", "expected"])
        XCTAssertTrue(set["description"]?.string?.contains("{hotkey: dropVoice, keys: space, mode: hold}") == true)
        XCTAssertTrue(set["description"]?.string?.contains(#"{hotkey: dropVoice, keys: "`"}"#) == true)
        XCTAssertFalse(set["description"]?.string?.contains("bare typing keys are refused") == true)
        let hello = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"initialize"}"#))
        let guide = try JSONDecoder().decode(AppControlValue.self, from: Data(hello.utf8))
            .object?["result"]?.object?["instructions"]?.string
        XCTAssertTrue(guide?.contains("bare keys such as ` and Command shortcuts included") == true)
        XCTAssertTrue(guide?.contains("whytap_todo_log") == true)
        let arguments: AppControlValue = .object(["tool": .string("screenshot"), "keys": .string("option+s"), "expected": .null])
        XCTAssertEqual(try toolCall(server, "whytap_hotkey_set", arguments)["isError"], .bool(false))
        XCTAssertEqual(sent, [AppControlRequest("hotkey_set", arguments: arguments.object!)])
        let drop: AppControlValue = .object(["hotkey": .string("dropVoice"), "keys": .string("space"),
                                             "mode": .string("hold"), "expected": .string("`")])
        XCTAssertEqual(try toolCall(server, "whytap_hotkey_set", drop)["isError"], .bool(false))
        XCTAssertEqual(try toolCall(server, "whytap_hotkeys_get", .object([:]))["isError"], .bool(false))
        XCTAssertEqual(sent.suffix(2), [AppControlRequest("hotkey_set", arguments: drop.object!),
                                        AppControlRequest("hotkeys_get", arguments: [:])])
    }

    /// Whytap closed: a hotkey change is not confirmed and nothing claims it was.
    func test_hotkey_change_without_the_running_app_is_unavailable() throws {
        let server = AppControlMCPServer(call: AppControlCommand(client: TodoClient(running: false)).call)
        let result = try toolCall(server, "whytap_hotkey_set", .object(["hotkey": .string("dropVoice"), "keys": .string("space"),
                                                                       "expected": .string("`")]))
        XCTAssertEqual(result["isError"], .bool(true))
        let text = result["content"]?.array?.first?.object?["text"]?.string ?? ""
        XCTAssertTrue(text.contains("unavailable"), text)
    }

    // MARK: Dictation lists

    func test_dictation_list_tools_state_the_yes_and_the_filler_exception() throws {
        let tools = AppControlMCPServer.tools.compactMap(\.object)
        let names = tools.compactMap { $0["name"]?.string }
        XCTAssertTrue(names.contains("whytap_vocab_add") && names.contains("whytap_filler_add"))
        XCTAssertFalse(names.contains("whytap_replace_add"), "Replace left the app with Drop learning")
        for name in ["whytap_vocab_remove", "whytap_filler_remove"] {
            let tool = try XCTUnwrap(tools.first { $0["name"] == .string(name) })
            XCTAssertEqual(tool["annotations"]?.object?["destructiveHint"], .bool(true), name)
            XCTAssertEqual(tool["annotations"]?.object?["readOnlyHint"], .bool(false), name)
            XCTAssertTrue(tool["description"]?.string?.contains("reported as missing") == true, name)
        }
        XCTAssertEqual(tools.filter { $0["annotations"]?.object?["destructiveHint"] == .bool(true) }.compactMap { $0["name"]?.string }.sorted(),
                       ["whytap_filler_remove", "whytap_vocab_remove"], "nothing else deletes")
        XCTAssertTrue(tools.first { $0["name"] == .string("whytap_filler_remove") }?["description"]?.string?
            .contains("that is whytap_filler_add") == true, "which of the two a word to cut needs")
        for name in ["whytap_vocab_add", "whytap_filler_add", "whytap_vocab_remove", "whytap_filler_remove"] {
            let description = try XCTUnwrap(tools.first { $0["name"] == .string(name) }?["description"]?.string)
            XCTAssertTrue(description.contains("Needs the user's one-time Yes for this harness"), name)
            XCTAssertFalse(description.contains("sentByCurrentDrop"), name)
        }
        let filler = tools.first { $0["name"] == .string("whytap_filler_add") }?["description"]?.string ?? ""
        XCTAssertTrue(filler.contains("A Fast take that would be left empty is pasted unfiltered instead"))
    }

    // MARK: Meetings and the access prompt

    func test_meeting_tools_are_listed_and_sent_to_the_app_with_their_arguments() throws {
        var sent: [AppControlRequest] = []
        let server = AppControlMCPServer { request in sent.append(request); return .success(.object(["meetings": .array([])])) }
        let listing = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        let tools = try JSONDecoder().decode(AppControlValue.self, from: Data(listing.utf8))
            .object?["result"]?.object?["tools"]?.array?.compactMap(\.object) ?? []
        for name in ["whytap_meetings_search", "whytap_meeting_get", "whytap_meeting_transcript", "whytap_meeting_open"] {
            let tool = try XCTUnwrap(tools.first { $0["name"] == .string(name) }, name)
            XCTAssertEqual(tool["inputSchema"]?.object?["additionalProperties"], .bool(false))
            XCTAssertEqual(tool["annotations"]?.object?["readOnlyHint"], .bool(name != "whytap_meeting_open"), name)
        }
        let result = try toolCall(server, "whytap_meetings_search", .object(["query": .string("цены"), "limit": .int(5)]))
        XCTAssertEqual(result["isError"], .bool(false))
        XCTAssertEqual(sent.map(\.operation), ["meetings_search"])
        XCTAssertEqual(sent.first?.arguments, ["query": .string("цены"), "limit": .int(5)])
        // The screen-only server of the built-in agent has no meeting tools.
        XCTAssertFalse(try XCTUnwrap(AppControlMCPServer(screenOnly: true) { _ in .success(.null) }
            .handle(line: #"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#)).contains("meeting"))
    }

    /// Installing the plugin: the host connects, the server answers at once
    /// and only then asks a running Whytap to show its access prompt.
    func test_connecting_asks_for_access_once_without_delaying_initialize() {
        let probed = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let probes = Counter()
        let server = AppControlMCPServer(accessProbe: {
            probes.increment()
            probed.signal()
            release.wait() // Whytap's prompt may stay unanswered for a minute.
        }, call: { _ in .success(.null) })
        var lines = [#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#,
                     #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                     #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#]
        let output = Counter()
        var replies: [String] = []
        let lock = NSLock()
        server.run(readLine: {
            if lines.isEmpty {
                // Every reply arrived while the probe was still waiting.
                XCTAssertEqual(probed.wait(timeout: .now() + 5), .success)
                XCTAssertEqual(output.value, 2)
                release.signal()
                return nil
            }
            return lines.removeFirst()
        }, write: { line in lock.withLock { replies.append(line) }; output.increment() })
        XCTAssertEqual(probes.value, 1)
        XCTAssertEqual(replies.count, 2)
        XCTAssertTrue(replies[0].contains("\"protocolVersion\":\"2025-06-18\""))
    }

    func test_the_built_in_agents_screen_server_never_asks_for_access() {
        let probes = Counter()
        let server = AppControlMCPServer(screenOnly: true, accessProbe: { probes.increment() }, call: { _ in .success(.null) })
        var lines = [#"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#,
                     #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#]
        server.run(readLine: { lines.isEmpty ? nil : lines.removeFirst() }, write: { _ in })
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(probes.value, 0)
    }

    func test_access_is_asked_once_per_connection_and_only_after_its_handshake() {
        let probes = Counter()
        let probed = DispatchSemaphore(value: 0)
        let stray = AppControlMCPServer(accessProbe: { probes.increment() }, call: { _ in .success(.null) })
        var early = [#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#]
        stray.run(readLine: { early.isEmpty ? nil : early.removeFirst() }, write: { _ in })
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(probes.value, 0, "no handshake, no question")

        let server = AppControlMCPServer(accessProbe: { probes.increment(); probed.signal() }, call: { _ in .success(.null) })
        var lines = [#"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#,
                     #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                     #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#]
        server.run(readLine: { lines.isEmpty ? nil : lines.removeFirst() }, write: { _ in })
        XCTAssertEqual(probed.wait(timeout: .now() + 5), .success)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(probes.value, 1)
    }

    /// A stuck app must not keep the server alive after the host hung up.
    func test_the_server_ends_on_eof_while_the_access_question_is_still_open() {
        let release = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        let server = AppControlMCPServer(accessProbe: { started.signal(); release.wait() }, call: { _ in .success(.null) })
        var lines = [#"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#,
                     #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#]
        let finished = expectation(description: "run returns")
        DispatchQueue.global().async {
            server.run(readLine: {
                if lines.isEmpty { _ = started.wait(timeout: .now() + 5); return nil }
                return lines.removeFirst()
            }, write: { _ in })
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
        release.signal()
    }

    func test_todo_tools_are_listed_with_batch_schema_and_meeting_guidance() throws {
        let server = AppControlMCPServer { _ in .success(.null) }
        let listing = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        let tools = try JSONDecoder().decode(AppControlValue.self, from: Data(listing.utf8))
            .object?["result"]?.object?["tools"]?.array?.compactMap(\.object) ?? []
        let add = try XCTUnwrap(tools.first { $0["name"] == .string("whytap_todo_add") })
        let titles = add["inputSchema"]?.object?["properties"]?.object?["titles"]?.object
        XCTAssertEqual(titles?["maxItems"], .int(100))
        XCTAssertEqual(titles?["items"]?.object?["maxLength"], .int(500))
        XCTAssertEqual(add["annotations"]?.object?["readOnlyHint"], .bool(false))
        XCTAssertEqual(add["annotations"]?.object?["idempotentHint"], .bool(true), "Retrying never duplicates")
        XCTAssertNotNil(tools.first { $0["name"] == .string("whytap_todo_list") })
        let hello = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"initialize"}"#))
        XCTAssertTrue(hello.contains("whytap_todo_add"))
        // Meetings are read with the tools: a file path would bypass unsaved edits and the user's consent.
        XCTAssertFalse(hello.contains("Sidekey/Meetings"))
        XCTAssertTrue(hello.contains("whytap_meetings_search"))
        XCTAssertFalse(try XCTUnwrap(AppControlMCPServer(screenOnly: true) { _ in .success(.null) }
            .handle(line: #"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#)).contains("todo"))
    }

    func test_todo_add_reaches_running_app_without_launching_it() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("todo-mcp-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("planner-v1.json")
        let client = TodoClient(running: true)
        let result = try toolCall(todoServer(client, file: file), "whytap_todo_add",
                                  .object(["titles": .array([.string(" Send deck\n"), .string("Call Anna")])]))
        XCTAssertEqual(result["isError"], .bool(false))
        XCTAssertEqual(result["structuredContent"]?.object?["data"]?.object?["delivery"], .string("app"))
        XCTAssertEqual(client.requests, [.appControl(AppControlRequest("todo_add",
            arguments: ["titles": .array([.string("Send deck"), .string("Call Anna")])]))])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testDashMCPWirePreservesOmittedVersusExplicitDetach() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("planner-v1.json")
        let client = TodoClient(running: true)
        let server = todoServer(client, file: file)
        let tool = try XCTUnwrap(AppControlMCPServer.tools.compactMap(\.object).first {
            $0["name"] == .string("whytap_todo_update")
        })
        let field = try XCTUnwrap(tool["inputSchema"]?.object?["properties"]?.object?["dashID"]?.object)
        XCTAssertEqual(field["type"], .array([.string("string"), .string("null")]))
        let updates: [[String: AppControlValue]] = [
            ["id": .string("abcdefgh"), "dashID": .string("weekly"), "status": .string("Ready")],
            ["id": .string("abcdefgh"), "status": .null],
            ["id": .string("abcdefgh"), "dashID": .null]
        ]
        for update in updates {
            let result = try toolCall(server, "whytap_todo_update", .object(update))
            XCTAssertEqual(result["isError"], .bool(false))
        }
        let rejected = try toolCall(server, "whytap_todo_update", .object(["id": .string("abcdefgh"), "dashID": .bool(true)]))
        XCTAssertEqual(rejected["isError"], .bool(true))
        XCTAssertEqual(client.requests, updates.map { .appControl(AppControlRequest("todo_update", arguments: $0)) })
    }

    func test_todo_project_creation_retries_and_moves_through_mcp() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("planner-v1.json")
        let server = todoServer(TodoClient(running: false), file: file)
        func call(_ operation: String, _ arguments: [String: AppControlValue]) throws -> [String: AppControlValue] {
            let result = try toolCall(server, "whytap_todo_" + operation, .object(arguments))
            XCTAssertEqual(result["isError"], .bool(false))
            return try XCTUnwrap(result["structuredContent"]?.object?["data"]?.object)
        }
        let tools = AppControlMCPServer.tools.compactMap(\.object)
        for name in ["whytap_todo_add", "whytap_todo_update"] {
            let tool = try XCTUnwrap(tools.first { $0["name"] == .string(name) })
            XCTAssertNotNil(tool["inputSchema"]?.object?["properties"]?.object?["project"])
        }
        let batch: [String: AppControlValue] = ["titles": .array([.string("Test export")]), "project": .string("Whytap")]
        let first = try call("add", batch)
        let id = try XCTUnwrap(first["tasks"]?.array?.first?.object?["id"])
        XCTAssertEqual(first["added"], .int(1))
        XCTAssertEqual(try call("add", batch)["existing"], .int(1))
        let status = try call("update", ["id": id, "status": .string("Testing")])
        XCTAssertEqual(status["task"]?.object?["project"], .string("Whytap"))
        XCTAssertEqual(status["task"]?.object?["status"], .string("Testing"))
        let move = try call("update", ["id": id, "project": .string("Design")])
        XCTAssertEqual(move["task"]?.object?["project"], .string("Design"))
        XCTAssertEqual(move["task"]?.object?["status"], .string("Testing"))
        XCTAssertEqual(try call("list", [:])["projects"], .array([.string("Whytap"), .string("Design")]))
        XCTAssertEqual(try call("update", ["id": id, "project": .null])["task"]?.object?["project"], .null)
        XCTAssertEqual(try call("list", [:])["tasks"]?.array?.count, 1)
        let running = TodoClient(running: true)
        _ = try toolCall(todoServer(running, file: file), "whytap_todo_add", .object(batch))
        XCTAssertEqual(running.requests, [.appControl(AppControlRequest("todo_add", arguments: batch))])
    }

    func test_todo_add_with_closed_app_writes_file_and_retry_is_safe() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("todo-mcp-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = todoServer(TodoClient(running: false), file: directory.appendingPathComponent("planner-v1.json"))
        let titles: AppControlValue = .object(["titles": .array([.string("Draft brief"), .string("Book room")])])
        let first = try toolCall(server, "whytap_todo_add", titles)
        XCTAssertEqual(first["structuredContent"]?.object?["data"]?.object?["delivery"], .string("file"))
        XCTAssertEqual(first["structuredContent"]?.object?["data"]?.object?["added"], .int(2))
        let retry = try toolCall(server, "whytap_todo_add", titles)
        XCTAssertEqual(retry["structuredContent"]?.object?["data"]?.object?["added"], .int(0))
        XCTAssertEqual(retry["structuredContent"]?.object?["data"]?.object?["existing"], .int(2))
        let listed = try toolCall(server, "whytap_todo_list", .object([:]))
        XCTAssertEqual(listed["structuredContent"]?.object?["data"]?.object?["tasks"]?.array?.compactMap { $0.object?["title"]?.string },
                       ["Draft brief", "Book room"])
    }

    /// The largest advertised batch reaches TodoCommand through the real stdio
    /// reader: ASCII fits the app's socket, Cyrillic gets a clear batch_too_large.
    func test_largest_advertised_batch_is_not_a_parse_error() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("todo-mcp-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("planner-v1.json")
        let server = todoServer(TodoClient(running: false), file: file)
        func line(_ character: String, escaped: Bool) throws -> String {
            let titles = (0..<100).map { "\($0) " + String(repeating: character, count: 496) }
            let request: AppControlValue = .object(["jsonrpc": .string("2.0"), "id": .int(9), "method": .string("tools/call"),
                "params": .object(["name": .string("whytap_todo_add"), "arguments": .object(["titles": .array(titles.map(AppControlValue.string))])])])
            let text = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
            // Some hosts \u-escape every non-ASCII character.
            return escaped ? text.unicodeScalars.map { $0.isASCII ? String($0) : String(format: "\\u%04x", $0.value) }.joined() : text
        }
        let ascii = try line("x", escaped: false)
        XCTAssertGreaterThan(ascii.utf8.count, 32_768)
        let cyrillic = try line("ж", escaped: true)
        XCTAssertGreaterThan(cyrillic.utf8.count, 250_000)
        for (input, expected) in [(ascii, "\"added\":100"), (cyrillic, "batch_too_large")] {
            let direct = try XCTUnwrap(server.handle(line: input))
            XCTAssertTrue(direct.contains(expected), String(direct.prefix(300)))
            var lines = [input][...]
            var replies: [String] = []
            let replied = DispatchSemaphore(value: 0)
            server.run(readLine: {
                if lines.isEmpty { XCTAssertEqual(replied.wait(timeout: .now() + 10), .success); return nil }
                return lines.popFirst()
            }, write: { replies.append($0); replied.signal() })
            XCTAssertTrue(replies.first?.contains(#""id":9"#) == true)
        }
    }

    /// `whytap app mcp` as the agent host starts it: the command wires the To-do tools.
    func test_app_mcp_command_serves_todo_through_the_non_launching_path() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("todo-mcp-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("planner-v1.json")
        let launching = Client()
        let command = AppControlCommand(client: launching, todo: TodoCommand(client: TodoClient(running: false), fileURL: file))
        var lines = [#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"whytap_todo_add","arguments":{"titles":["Follow up"]}}}"#][...]
        var replies: [String] = []
        let replied = DispatchSemaphore(value: 0)
        // Keep stdin open until the reply arrives: EOF cancels pending calls.
        XCTAssertEqual(command.run(args: ["mcp"], readLine: {
            if lines.isEmpty { XCTAssertEqual(replied.wait(timeout: .now() + 5), .success); return nil }
            return lines.popFirst()
        }, write: { replies.append($0); replied.signal() }), 0)
        XCTAssertTrue(launching.requests.isEmpty, "The launching client is never used for To-do")
        XCTAssertTrue(replies.first?.contains(#""delivery":"file""#) == true)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("Follow up"))
    }

    func test_todo_add_rejects_bad_input_without_contacting_app_or_file() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("todo-mcp-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("planner-v1.json")
        let client = TodoClient(running: true)
        let server = todoServer(client, file: file)
        let cases: [(AppControlValue, String)] = [
            (.object([:]), "invalid_arguments"),
            (.object(["titles": .string("one")]), "invalid_arguments"),
            (.object(["titles": .array([.string("ok"), .int(1)])]), "invalid_arguments"),
            (.object(["titles": .array([]) ]), "invalid_arguments"),
            (.object(["titles": .array([.string("ok"), .string("  ")])]), "empty_title"),
            (.object(["titles": .array([.string(String(repeating: "x", count: 501))])]), "title_too_long"),
            (.object(["titles": .array([.string("ok")]), "extra": .bool(true)]), "invalid_arguments")
        ]
        for (arguments, code) in cases {
            let result = try toolCall(server, "whytap_todo_add", arguments)
            XCTAssertEqual(result["isError"], .bool(true))
            XCTAssertEqual(result["structuredContent"]?.object?["data"]?.object?["code"], .string(code), "\(arguments)")
        }
        let badList = try toolCall(server, "whytap_todo_list", .object(["includeCompleted": .string("yes")]))
        XCTAssertEqual(badList["structuredContent"]?.object?["data"]?.object?["code"], .string("invalid_arguments"))
        XCTAssertTrue(client.requests.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        // A server without the To-do path (an older wiring) reports unavailable instead of failing silently.
        let bare = AppControlMCPServer { _ in XCTFail("not routed to app control"); return .success(.null) }
        XCTAssertEqual(try toolCall(bare, "whytap_todo_add", .object(["titles": .array([.string("x")])]))["isError"], .bool(true))
    }

    func test_command_rejects_non_object_args_without_contacting_app() {
        let client = Client()
        let command = AppControlCommand(client: client)
        XCTAssertEqual(command.run(args: ["set-setting", "[]"], write: { _ in }), 2)
        XCTAssertEqual(command.run(args: ["run", "pwd"], write: { _ in }), 2)
        XCTAssertTrue(client.requests.isEmpty)
    }

    func test_wire_roundtrip_does_not_confuse_booleans_integers_or_null() throws {
        let request = CaseBrokerRequest.appControl(AppControlRequest("set_setting", arguments: [
            "key": .string("autoHideIsland"), "value": .bool(false), "expected": .bool(true), "count": .int(1), "empty": .null
        ]))
        let bytes = try CaseBrokerCodec.encodeLine(request)
        XCTAssertEqual(try CaseBrokerCodec.decodeLine(CaseBrokerRequest.self, from: bytes), request)
    }

    func test_stdio_cancellation_is_read_while_a_tool_call_is_waiting() {
        let started = DispatchSemaphore(value: 0)
        let server = AppControlMCPServer(cancellableCall: { _, cancellation in
            started.signal()
            let deadline = Date().addingTimeInterval(2)
            while cancellation?.isCancelled != true && Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
            XCTAssertTrue(cancellation?.isCancelled == true)
            return .success(.null)
        })
        var index = 0
        var replies: [String] = []
        let lines = [
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"whytap_set_model"}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#
        ]
        server.run(readLine: {
            if index == 1 { XCTAssertEqual(started.wait(timeout: .now() + 2), .success) }
            guard index < lines.count else { return nil }
            defer { index += 1 }
            return lines[index]
        }, write: { replies.append($0) })
        XCTAssertEqual(replies.count, 1)
        XCTAssertTrue(replies.first?.contains("\"id\":2") == true)
    }

    func test_cancellation_before_connect_does_not_send_a_request() {
        let cancellation = AppControlCancellation()
        cancellation.cancel()
        let client = UnixSocketBrokerClient(socketURL: URL(fileURLWithPath: "/tmp/no-such-control-test-socket"))
        XCTAssertThrowsError(try client.send(.appControl(AppControlRequest("get_state")), cancellation: cancellation)) {
            XCTAssertEqual($0 as? CaseBrokerClientError, .protocolFailure)
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
