import WhytapCaseKit
import XCTest
@testable import Sidekey

/// To-do watches a service without a model: Whytap asks the server itself and
/// calls the harness only when something new came in.
@MainActor
final class TodoPollingTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let suite = "TodoPollingTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private static let toolsList = Data(#"""
    {"tools":[
     {"name":"search_issues","description":"Search issues","inputSchema":{"type":"object","properties":{"since":{"type":"string"}}},"annotations":{"readOnlyHint":true}},
     {"name":"add_comment","description":"Comment","annotations":{"readOnlyHint":false}},
     {"name":"delete_all","annotations":{"readOnlyHint":true,"destructiveHint":true}},
     {"name":"unmarked"}]}
    """#.utf8)

    private func call(_ items: [(String, String)]) -> Data {
        let list = items.map { #"{"key":"\#($0.0)","summary":"\#($0.1)"}"# }.joined(separator: ",")
        let text = #"{"issues":[\#(list)]}"#
        return try! JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": text]]])
    }

    // MARK: The recipe

    func testOnlyToolsTheServerMarksReadOnlyCanBeAsked() {
        let tools = TodoPoll.readOnlyTools(inList: Self.toolsList)
        XCTAssertEqual(tools.map(\.name), ["search_issues"])
        XCTAssertTrue(tools[0].schema.contains("since"))
    }

    func testTheHarnessAnswerIsAcceptedOnlyForAReadOnlyTool() {
        let tools = TodoPoll.readOnlyTools(inList: Self.toolsList)
        let good = #"Here: {"tool":"search_issues","arguments":{"since":"{since_iso}","limit":20},"id_field":"key"}"#
        XCTAssertEqual(TodoPoll.learned(fromAnswer: good, tools: tools),
                       .recipe(TodoPollRecipe(tool: "search_issues", arguments: #"{"limit":20,"since":"{since_iso}"}"#, idField: "key")))
        XCTAssertEqual(TodoPoll.learned(fromAnswer: #"{"tool":"add_comment","arguments":{}}"#, tools: tools),
                       .none("The harness named a tool that is not read-only."))
        XCTAssertEqual(TodoPoll.learned(fromAnswer: #"{"tool":null,"reason":"It only sends."}"#, tools: tools), .none("It only sends."))
        XCTAssertEqual(TodoPoll.learned(fromAnswer: "no idea", tools: tools),
                       .none("The harness did not say how to ask this service."))
        XCTAssertTrue(TodoPoll.learnPrompt(service: "Jira", tools: tools).contains("- search_issues: Search issues"))
    }

    func testArgumentsGetTheWindow() throws {
        let recipe = TodoPollRecipe(tool: "t", arguments: #"{"q":"updated >= {since_date}","after":"{since_iso}","ts":"{since_unix}","m":"{since_minutes}","n":5,"deep":[{"x":"{since_unix}s"}]}"#, idField: nil)
        let since = Date(timeIntervalSince1970: 1_700_000_000)
        let args = try XCTUnwrap(TodoPoll.arguments(recipe, since: since, now: since.addingTimeInterval(601)))
        XCTAssertEqual(args["q"] as? String, "updated >= 2023-11-14")
        XCTAssertEqual(args["after"] as? String, "2023-11-14T22:13:20Z")
        XCTAssertEqual(args["ts"] as? Int, 1_700_000_000)
        XCTAssertEqual(args["m"] as? Int, 11)
        XCTAssertEqual(args["n"] as? Int, 5)
        XCTAssertEqual(((args["deep"] as? [[String: Any]])?.first?["x"]) as? String, "1700000000s")
        XCTAssertNil(TodoPoll.arguments(TodoPollRecipe(tool: "t", arguments: "[1]", idField: nil), since: since, now: since))
    }

    func testNewItemsAreTheOnesNotSeenBeforeOrChangedSince() throws {
        let first = try XCTUnwrap(TodoPoll.answer(inCall: call([("A-1", "one"), ("A-2", "two")]), idField: "key"))
        XCTAssertEqual(first.ids.map { $0.split(separator: "#")[0] }, ["A-1", "A-2"])
        var compared = TodoPoll.compare(first, seen: [])
        XCTAssertEqual(compared.new.count, 2)
        let second = try XCTUnwrap(TodoPoll.answer(inCall: call([("A-3", "three"), ("A-2", "two")]), idField: "key"))
        compared = TodoPoll.compare(second, seen: compared.seen)
        XCTAssertEqual(compared.new.map { second.texts[$0] }, [#"{"key":"A-3","summary":"three"}"#])
        XCTAssertEqual(compared.seen.count, 3)
        // The same chat with a new message, the same issue with a new status.
        let changed = try XCTUnwrap(TodoPoll.answer(inCall: call([("A-2", "two, reopened")]), idField: "key"))
        compared = TodoPoll.compare(changed, seen: compared.seen)
        XCTAssertEqual(compared.new.count, 1, "An item whose content changed is new again")
        XCTAssertTrue(TodoPoll.compare(changed, seen: compared.seen).new.isEmpty)
    }

    func testWithoutAnIdFieldTheWholeAnswerIsCompared_AndAnErrorIsNoAnswer() throws {
        let plain = try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": "3 unread chats"]]])
        let one = try XCTUnwrap(TodoPoll.answer(inCall: plain, idField: nil))
        XCTAssertEqual(one.ids.count, 1)
        XCTAssertTrue(TodoPoll.compare(one, seen: one.ids).new.isEmpty, "The same answer is not new")
        let empty = try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": "  "]]])
        XCTAssertEqual(TodoPoll.answer(inCall: empty, idField: nil)?.ids, [])
        let failed = try JSONSerialization.data(withJSONObject: ["isError": true, "content": [["type": "text", "text": "401"]]])
        XCTAssertNil(TodoPoll.answer(inCall: failed, idField: "key"))
        XCTAssertEqual(TodoPoll.answer(inCall: call([]), idField: "key")?.ids, [], "An empty list is an answer with nothing new")
    }

    // MARK: Launch settings stay out of sight

    func testLaunchSettingsAreReadButNeverPrinted() throws {
        let stdio = try XCTUnwrap(MCPLaunch.claude(config: ["type": "stdio", "command": "node", "args": ["s.js"], "env": ["TOKEN": "secret-1"]]))
        XCTAssertEqual(stdio.transport, .stdio(command: "node", args: ["s.js"], env: ["TOKEN": "secret-1"], cwd: nil))
        XCTAssertFalse("\(stdio)".contains("secret-1"))
        XCTAssertFalse(String(reflecting: stdio).contains("secret-1"))
        XCTAssertNil(MCPLaunch.claude(config: ["type": "claudeai-proxy", "url": "https://x", "id": "1"]), "Only Claude Code reaches a claude.ai connector")
        XCTAssertNil(MCPLaunch.claude(config: ["type": "http", "url": "https://x.example/mcp"]), "It signs in through the harness")
        XCTAssertNil(MCPLaunch.claude(config: ["type": "http", "url": "http://x.example/mcp", "headers": ["A": "b"]]), "No plain http away from this Mac")
        XCTAssertNotNil(MCPLaunch.claude(config: ["type": "http", "url": "https://x.example/mcp", "headers": ["Authorization": "Bearer t"]]))

        let codex = try XCTUnwrap(MCPLaunch.codex(
            transport: ["type": "streamable_http", "url": "https://x.example/mcp", "http_headers": ["X-A": "1"],
                        "env_http_headers": ["X-Key": "MY_KEY"], "bearer_token_env_var": "MY_TOKEN"],
            environment: ["MY_KEY": "k", "MY_TOKEN": "t"]))
        XCTAssertEqual(codex.transport, .http(url: URL(string: "https://x.example/mcp")!,
                                              headers: ["X-A": "1", "X-Key": "k", "Authorization": "Bearer t"]))
        let local = try XCTUnwrap(MCPLaunch.codex(transport: ["type": "stdio", "command": "srv", "args": [], "env": ["A": "1"], "env_vars": ["HOME", "A"]],
                                                  environment: ["HOME": "/h", "A": "2"]))
        XCTAssertEqual(local.transport, .stdio(command: "srv", args: [], env: ["A": "1", "HOME": "/h"], cwd: nil))
    }

    // MARK: Whytap asks a real server process

    private func fakeServer() throws -> MCPLaunch {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("whytap-mcp-\(UUID()).sh")
        addTeardownBlock { try? FileManager.default.removeItem(at: script) }
        try #"""
        #!/bin/sh
        while IFS= read -r line; do
          case "$line" in
            *'"method":"initialize"'*) echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"fake","version":"1"}}}' ;;
            *'"method":"tools/list"'*) echo '{"jsonrpc":"2.0","method":"notifications/message","params":{}}'; echo '{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"list_new","annotations":{"readOnlyHint":true}}]}}' ;;
            *'"method":"tools/call"'*) echo "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"token=$FAKE_TOKEN\"}]}}" ;;
            *'"method":"boom"'*) echo '{"jsonrpc":"2.0","id":2,"error":{"code":-1,"message":"no"}}' ;;
          esac
        done
        """#.write(to: script, atomically: true, encoding: .utf8)
        return MCPLaunch(transport: .stdio(command: "/bin/sh", args: [script.path], env: ["FAKE_TOKEN": "abc"], cwd: nil))
    }

    func testDirectClientTalksToAStdioServerWithItsEnvironment() async throws {
        let launch = try fakeServer()
        let list = try await TodoCheckRunner.liveDirect(launch, method: "tools/list", params: Data("{}".utf8))
        XCTAssertEqual(TodoPoll.readOnlyTools(inList: list).map(\.name), ["list_new"])
        let called = try await TodoCheckRunner.liveDirect(launch, method: "tools/call", params: Data(#"{"name":"list_new","arguments":{}}"#.utf8))
        XCTAssertEqual(TodoPoll.answer(inCall: called, idField: nil)?.texts.values.first, "token=abc")
        do {
            _ = try await TodoCheckRunner.liveDirect(launch, method: "boom", params: Data("{}".utf8))
            XCTFail("An error answer must throw")
        } catch { XCTAssertEqual(error as? MCPDirectError, .refused) }
        let missing = MCPLaunch(transport: .stdio(command: "/nonexistent/whytap-no-such", args: [], env: [:], cwd: nil))
        do {
            _ = try await TodoCheckRunner.liveDirect(missing, method: "tools/list", params: Data("{}".utf8))
            XCTFail("A server that cannot start must throw")
        } catch { XCTAssertEqual(error as? MCPDirectError, .cannotStart) }
    }

    func testEventStreamBodiesAreRead() throws {
        let body = Data("event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"ok\":true}}\n\n".utf8)
        let lines = MCPDirectClient.jsonLines(in: body)
        XCTAssertEqual(lines.count, 1)
        XCTAssertNotNil(try MCPDirectClient.result(in: lines[0], id: 2))
        XCTAssertNil(try MCPDirectClient.result(in: lines[0], id: 3))
    }

    // MARK: A whole look

    private final class World {
        let store: TodoConnectorsStore
        var integrations: [HarnessIntegration]
        var clock = Date(timeIntervalSince1970: 3_000_000)
        var directCalls: [String] = []
        var callResult: Result<Data, Error>
        var learnAnswer: String? = #"{"tool":"search_issues","arguments":{"since":"{since_iso}"},"id_field":"key"}"#
        var asks = 0
        var turns: [(prompt: String, options: AgentRunOptions)] = []
        var outcome: TodoCheckRunner.Outcome = .ok

        init(store: TodoConnectorsStore, integrations: [HarnessIntegration], callResult: Data) {
            self.store = store
            self.integrations = integrations
            self.callResult = .success(callResult)
        }
    }

    private func runner(_ world: World) -> TodoCheckRunner {
        TodoCheckRunner(store: world.store, tasks: { [] },
                        readIntegrations: { _ in world.integrations },
                        whytapMCPCommand: { ["/app/whytap", "mcp"] },
                        effort: { _, _ in nil },
                        turn: { _, prompt, options in world.turns.append((prompt, options)); return world.outcome },
                        ask: { _, _, _ in world.asks += 1; return world.learnAnswer },
                        direct: { _, method, _ in
                            world.directCalls.append(method)
                            return method == "tools/list" ? Self.toolsList : try world.callResult.get()
                        },
                        now: { world.clock })
    }

    private func jiraWorld() -> World {
        var jira = HarnessIntegration(name: "jira", state: .connected(tools: 4), origin: .user)
        jira.readOnlyTools = ["mcp__jira__search_issues"]
        jira.launch = MCPLaunch(transport: .http(url: URL(string: "https://jira.example/mcp")!, headers: ["Authorization": "x"]))
        var gmail = HarnessIntegration(name: "claude.ai Gmail", state: .connected(tools: 31), origin: .claudeAI)
        gmail.readOnlyTools = ["mcp__claude_ai_Gmail__search_threads"]
        let store = TodoConnectorsStore(defaults: defaults())
        store.enabled = true
        store.intervalMinutes = 30
        store.set(true, for: "jira")
        store.set(true, for: "claude.ai Gmail")
        return World(store: store, integrations: [jira, gmail], callResult: call([("A-1", "one")]))
    }

    func testAServiceWhytapCanReachIsAskedWithoutAModelAndTheModelRunsOnlyOnNewItems() async {
        let world = jiraWorld()
        let runner = runner(world)

        // First look: learn how to ask Jira (one model turn), ask it, and check everything once.
        await runner.pass()
        XCTAssertEqual(world.asks, 1)
        XCTAssertEqual(world.store.connector("jira")?.recipe?.tool, "search_issues")
        XCTAssertEqual(world.store.connector("claude.ai Gmail")?.pollNote, "Only Claude Code can reach it, so each look needs a model.")
        XCTAssertEqual(world.turns.count, 1)
        XCTAssertTrue(world.turns[0].prompt.contains(#"  - {"key":"A-1","summary":"one"}"#), "What the poll found goes to the model")
        XCTAssertEqual(world.store.connector("jira")?.pending, [], "Handled items are not sent again")

        // Five minutes later: Jira is asked again, nothing new, no model.
        world.clock = world.clock.addingTimeInterval(5 * 60)
        await runner.pass()
        XCTAssertEqual(world.turns.count, 1)
        XCTAssertEqual(world.asks, 1, "The way to ask is learned once")

        // Something new in Jira: one model check, for Jira alone.
        world.clock = world.clock.addingTimeInterval(5 * 60)
        world.callResult = .success(call([("A-2", "two"), ("A-1", "one")]))
        await runner.pass()
        XCTAssertEqual(world.turns.count, 2)
        XCTAssertTrue(world.turns[1].prompt.contains("A-2"))
        XCTAssertFalse(world.turns[1].prompt.contains(#""key":"A-1""#), "A seen item is not new")
        XCTAssertEqual(world.turns[1].options.onlyTools, TodoCheck.todoTools + ["mcp__jira__search_issues"],
                       "Gmail is not part of a check that Jira caused")

        // Gmail has no way around the model: it waits for the user's interval.
        world.clock = world.clock.addingTimeInterval(21 * 60)
        await runner.pass()
        XCTAssertEqual(world.turns.count, 3)
        XCTAssertEqual(world.turns[2].options.onlyTools, TodoCheck.todoTools + ["mcp__claude_ai_Gmail__search_threads"])
    }

    func testBetweenAsksNothingRuns() async {
        let world = jiraWorld()
        let runner = runner(world)
        await runner.pass()
        let calls = world.directCalls.count
        world.clock = world.clock.addingTimeInterval(60)
        await runner.pass()
        XCTAssertEqual(world.directCalls.count, calls, "Jira's pace is five minutes")
        world.store.setPollMinutes(1, for: "jira")
        await runner.pass()
        XCTAssertEqual(world.directCalls.count, calls + 1)
    }

    func testAFailedAskIsTriedAgainAndLosesNothing() async {
        let world = jiraWorld()
        let runner = runner(world)
        await runner.pass()
        let answered = world.store.connector("jira")?.polledOK

        world.clock = world.clock.addingTimeInterval(5 * 60)
        world.callResult = .failure(MCPDirectError.timedOut)
        await runner.pass()
        XCTAssertEqual(world.store.connector("jira")?.pollFailed, true)
        XCTAssertEqual(world.store.connector("jira")?.polledOK, answered, "The next ask still reads from the last answer")
        XCTAssertEqual(world.turns.count, 1, "A failed ask starts no model")

        world.clock = world.clock.addingTimeInterval(5 * 60)
        world.callResult = .success(call([("A-9", "nine")]))
        await runner.pass()
        XCTAssertEqual(world.store.connector("jira")?.pollFailed, false)
        XCTAssertEqual(world.turns.count, 2)
    }

    func testAFailedCheckKeepsWhatWasFoundAndWaitsBeforeTryingAgain() async {
        let world = jiraWorld()
        world.store.set(false, for: "claude.ai Gmail")
        world.outcome = .failed("signed out")
        let runner = runner(world)
        await runner.pass()
        XCTAssertEqual(world.turns.count, 1)
        XCTAssertEqual(world.store.connector("jira")?.pending.count, 1, "Found items wait for a check that works")

        world.clock = world.clock.addingTimeInterval(5 * 60)
        await runner.pass()
        XCTAssertEqual(world.turns.count, 1, "No model turn every few minutes while checks fail")

        world.clock = world.clock.addingTimeInterval(6 * 60)
        world.outcome = .ok
        await runner.pass()
        XCTAssertEqual(world.turns.count, 2)
        XCTAssertEqual(world.store.connector("jira")?.pending, [])
    }

    func testAServiceThatCannotBeAskedIsLeftToTheModelWithTheReason() async {
        let world = jiraWorld()
        world.store.set(false, for: "claude.ai Gmail")
        world.learnAnswer = #"{"tool":null,"reason":"Its tools need an issue key."}"#
        let runner = runner(world)
        await runner.pass()
        XCTAssertNil(world.store.connector("jira")?.recipe)
        XCTAssertEqual(world.store.connector("jira")?.pollNote, "Its tools need an issue key.")
        XCTAssertEqual(world.turns.count, 1, "It is still checked, with a model")
        world.clock = world.clock.addingTimeInterval(5 * 60)
        await runner.pass()
        XCTAssertEqual(world.asks, 1, "Learning is not repeated on its own")

        world.store.forgetRecipe(for: "jira")
        world.learnAnswer = #"{"tool":"search_issues","arguments":{},"id_field":"key"}"#
        await runner.pass()
        XCTAssertEqual(world.asks, 2, "Try again learns it anew")
        XCTAssertEqual(world.store.connector("jira")?.recipe?.tool, "search_issues")
    }

    func testARecipeWhoseTrialAskFailsIsNotKept() async {
        let world = jiraWorld()
        world.store.set(false, for: "claude.ai Gmail")
        world.callResult = .failure(MCPDirectError.refused)
        await runner(world).pass()
        XCTAssertNil(world.store.connector("jira")?.recipe)
        XCTAssertEqual(world.store.connector("jira")?.pollNote, "Its answer to a trial ask was an error.")
    }

    func testPollStateSurvivesARelaunchAndOldSavedConnectorsStillLoad() throws {
        let defaults = defaults()
        defaults.set(try JSONSerialization.data(withJSONObject: [["name": "jira", "rule": "r", "enabled": true]]),
                     forKey: TodoConnectorsStore.Keys.connectors)
        let store = TodoConnectorsStore(defaults: defaults)
        XCTAssertEqual(store.connector("jira")?.pollMinutes, 5)
        store.update("jira") { $0.recipe = TodoPollRecipe(tool: "t", arguments: "{}", idField: "id"); $0.seen = ["1"] }
        store.setPollMinutes(15, for: "jira")
        store.setPollMinutes(7, for: "jira")
        let again = TodoConnectorsStore(defaults: defaults)
        XCTAssertEqual(again.connector("jira")?.recipe?.tool, "t")
        XCTAssertEqual(again.connector("jira")?.seen, ["1"])
        XCTAssertEqual(again.connector("jira")?.pollMinutes, 15)
    }

    /// Reads the owner's real Claude Code and asks every server Whytap can reach for its tool list.
    func testLiveDirectToolLists() async throws {
        guard ProcessInfo.processInfo.environment["WHYTap_LIVE_MCP"] == "1" else {
            throw XCTSkip("Set WHYTap_LIVE_MCP=1 to ask the real servers of this Mac's Claude Code")
        }
        for integration in try await ClaudeIntegrationsReader().read() {
            guard let launch = integration.launch else { continue }
            do {
                let list = try await TodoCheckRunner.liveDirect(launch, method: "tools/list", params: Data("{}".utf8))
                print("LIVE \(integration.name): read-only tools \(TodoPoll.readOnlyTools(inList: list).count)")
            } catch { print("LIVE \(integration.name): \(error)") }
        }
    }

    /// Learns with the real Claude Code how to ask two real servers and asks them once. Writes nothing to To-do.
    func testLiveLearnAndAsk() async throws {
        guard ProcessInfo.processInfo.environment["WHYTap_LIVE_MCP"] == "2" else {
            throw XCTSkip("Set WHYTap_LIVE_MCP=2 to learn and ask on this Mac's Claude Code")
        }
        let store = TodoConnectorsStore(defaults: defaults())
        store.enabled = true
        store.intervalMinutes = 60
        for name in ["telegram", "mvs-atlassian"] { store.set(true, for: name) }
        var checked: [String] = []
        let runner = TodoCheckRunner(store: store, tasks: { [] },
                                     whytapMCPCommand: { ["/Applications/Whytap.app/Contents/Helpers/whytap", "mcp"] },
                                     effort: { _, _ in nil },
                                     turn: { _, prompt, _ in checked.append(prompt); return .ok })
        await runner.pass()
        for name in ["telegram", "mvs-atlassian"] {
            let connector = store.connector(name)
            print("LIVE2 \(name): tool=\(connector?.recipe?.tool ?? "-") args=\(connector?.recipe?.arguments ?? "-") id=\(connector?.recipe?.idField ?? "-") note=\(connector?.pollNote ?? "-") seen=\(connector?.seen.count ?? 0) failed=\(connector?.pollFailed ?? false)")
        }
        print("LIVE2 model checks: \(checked.count), prompt chars: \(checked.first?.count ?? 0)")
    }
}
