import XCTest
@testable import Sidekey

/// Coding tool integrations used by To-do.
/// WHY: .project-docs/decisions/2026-11-29-agent-harness-integrations.md
@MainActor
final class HarnessIntegrationsTests: XCTestCase {
    private func response(_ servers: String, id: String = "whytap-mcp-0") -> String {
        #"{"type":"control_response","response":{"subtype":"success","request_id":"\#(id)","response":{"mcpServers":[\#(servers)]}}}"#
    }

    // MARK: Claude Code's answer

    func testClaudeAnswerGivesNamesStatesAndOriginsAndNeverTheConfiguration() throws {
        let line = response("""
        {"name":"plugin:design:google calendar","status":"failed","error":"boom","config":{"command":"x","env":{"TOKEN":"secret-value"}},"scope":"dynamic"},
        {"name":"claude.ai Gmail","status":"connected","tools":[{"name":"a"},{"name":"b"}],"scope":"claudeai"},
        {"name":"telegram","status":"connected","tools":[{"name":"send"}],"scope":"user","config":{"args":["--token","secret-value"]}},
        {"name":"plugin:context7:context7","status":"needs-auth","scope":"dynamic"},
        {"name":"playwright","status":"pending","scope":"user"},
        {"name":"folder-tool","status":"disabled","scope":"project"},
        {"name":"whytap","status":"connected","tools":[],"scope":"user"},
        {"name":"telegram","status":"failed","scope":"user"},
        {"status":"connected"}
        """.replacingOccurrences(of: "\n", with: ""))
        let list = try XCTUnwrap(ClaudeIntegrationsReader.parse(controlResponse: line))
        XCTAssertEqual(list.map(\.name), ["plugin:design:google calendar", "claude.ai Gmail", "telegram",
                                          "plugin:context7:context7", "playwright", "folder-tool"],
                       "Whytap's own server, a repeated name and a nameless entry are left out")
        XCTAssertEqual(list.map(\.state), [.failed, .connected(tools: 2), .connected(tools: 1), .needsSignIn, .starting, .offInHarness])
        XCTAssertEqual(list.map(\.origin), [.plugin("design"), .claudeAI, .user, .plugin("context7"), .user, .project])
        XCTAssertEqual(list.map(\.title), ["google calendar", "Gmail", "telegram", "context7", "playwright", "folder-tool"])
        XCTAssertFalse(String(describing: list).contains("secret-value"), "a server's configuration is never decoded")
    }

    func testCaseAndWhytapAreWhytapItselfAndNotListed() throws {
        let line = response("""
        {"name":"case","status":"connected","serverInfo":{"name":"whytap-case","version":"1.0"},"tools":[{"name":"case_list_keys"}],"scope":"user"},
        {"name":"my-vault","status":"connected","serverInfo":{"name":"whytap-case","version":"1.0"},"tools":[],"scope":"user"},
        {"name":"whytap","status":"connected","serverInfo":{"name":"whytap","version":"0.1.0"},"tools":[],"scope":"user"},
        {"name":"case","status":"failed","scope":"project"},
        {"name":"legal-case","status":"connected","serverInfo":{"name":"case","version":"2"},"tools":[],"scope":"user"},
        {"name":"telegram","status":"connected","serverInfo":{"name":"telegram","version":"1"},"tools":[],"scope":"user"}
        """.replacingOccurrences(of: "\n", with: ""))
        XCTAssertEqual(try XCTUnwrap(ClaudeIntegrationsReader.parse(controlResponse: line)).map(\.name), ["legal-case", "telegram"],
                       "Whytap's Case server is known by the name it gives itself, under any entry name")
        // A connected server that only shares the entry name is someone else's.
        XCTAssertFalse(HarnessIntegration.isPartOfWhytap(entry: "case", serverInfoName: "court-records"))
        XCTAssertTrue(HarnessIntegration.isPartOfWhytap(entry: "Case", serverInfoName: nil))
        let codex = try XCTUnwrap(CodexIntegrationsReader.parse(#"[{"name":"case","enabled":true},{"name":"datagrip","enabled":true}]"#,
                                                                configured: ["case", "datagrip"]))
        XCTAssertEqual(codex.map(\.name), ["datagrip"])
    }

    func testOnlyAnMCPStatusAnswerIsRead() {
        XCTAssertNil(ClaudeIntegrationsReader.parse(controlResponse: response("", id: "whytap-models")))
        XCTAssertNil(ClaudeIntegrationsReader.parse(controlResponse: #"{"type":"system","subtype":"hook_started"}"#))
        XCTAssertNil(ClaudeIntegrationsReader.parse(controlResponse: "not json"))
        XCTAssertEqual(ClaudeIntegrationsReader.parse(controlResponse: response("")), [])
        XCTAssertTrue(ClaudeIntegrationsReader.request(3).contains(#""request_id":"whytap-mcp-3""#))
        XCTAssertTrue(ClaudeIntegrationsReader.request(3).contains(#""subtype":"mcp_status""#))
    }

    func testClaudeToolPrefixMatchesClaudeCodesOwnNaming() {
        XCTAssertEqual(HarnessIntegration.claudeToolPrefix("telegram"), "mcp__telegram")
        XCTAssertEqual(HarnessIntegration.claudeToolPrefix("plugin:session-recall:session-recall"),
                       "mcp__plugin_session-recall_session-recall")
        XCTAssertEqual(HarnessIntegration.claudeToolPrefix("claude.ai Google Calendar"), "mcp__claude_ai_Google_Calendar")
        XCTAssertEqual(HarnessIntegration.claudeToolPrefix("почта"), "mcp_______")
    }

    // MARK: Codex's answer

    func testCodexListMarksPluginServersAsNotSwitchable() throws {
        let text = """
        [{"name":"skills-library","enabled":true,"transport":{"type":"streamable_http","url":"https://secret.example"},"auth_status":"unsupported"},
         {"name":"session-recall","enabled":true,"auth_status":"unsupported"},
         {"name":"computer-use","enabled":false,"auth_status":"unsupported"},
         {"name":"datagrip","enabled":true,"auth_status":"not_logged_in"},
         {"name":"whytap","enabled":true}]
        """
        let list = try XCTUnwrap(CodexIntegrationsReader.parse(text, configured: ["skills-library", "computer-use", "datagrip", "whytap"]))
        XCTAssertEqual(list.map(\.name), ["skills-library", "session-recall", "computer-use", "datagrip"])
        XCTAssertEqual(list.map(\.state), [.available, .available, .offInHarness, .needsSignIn])
        XCTAssertEqual(list.map(\.canSwitchOff), [true, false, true, true],
                       "a plugin's server has no table in config.toml and takes no override")
        XCTAssertFalse(String(describing: list).contains("secret.example"))
        XCTAssertNil(CodexIntegrationsReader.parse("Error: failed", configured: []))
    }

    func testCodexConfiguredServersReadsTableNamesOnly() {
        let text = """
        model = "gpt-6"
        [mcp_servers.skills-library]
        url = "https://example"
        [mcp_servers.node_repl.env]
        KEY = "v"
        [mcp_servers."odd name"]
        command = "x"
        [mcp_servers.whytap]
        [other.mcp_servers.fake]
        """
        XCTAssertEqual(CodexIntegrationsReader.configuredServers(in: text), ["skills-library", "node_repl", "odd name", "whytap"])
        XCTAssertTrue(CodexIntegrationsReader.isOverridable("mcp-atlassian_service2"))
        XCTAssertFalse(CodexIntegrationsReader.isOverridable("odd name"))
        XCTAssertFalse(CodexIntegrationsReader.isOverridable("a.b"))
        XCTAssertFalse(CodexIntegrationsReader.isOverridable(""))
    }

    // MARK: The flags a turn gets

    func testClaudeTurnDeniesOnlyTheSwitchedOffServers() {
        XCTAssertEqual(AgentHarnessFlags.claude(allowActions: true, disabledIntegrations: []),
                       ["--permission-mode", "auto", "--permission-prompts", "none"],
                       "nothing switched off: the flags are the ones from before")
        XCTAssertEqual(AgentHarnessFlags.claude(allowActions: true, disabledIntegrations: ["telegram", "claude.ai Gmail", "whytap"]),
                       ["--permission-mode", "auto", "--permission-prompts", "none",
                        "--disallowedTools", "mcp__telegram,mcp__claude_ai_Gmail"],
                       "Whytap's own server is never denied")
        let off = AgentHarnessFlags.claude(allowActions: false, disabledIntegrations: ["telegram"])
        XCTAssertEqual(off[off.firstIndex(of: "--disallowedTools")! + 1], "Bash,PowerShell,Monitor,Edit,Write,NotebookEdit,mcp__telegram")
        XCTAssertEqual(off[off.firstIndex(of: "--allowedTools")! + 1], "Read,Grep,Glob,WebSearch,WebFetch,mcp__whytap")
    }

    func testCodexTurnOverridesOnlyServersFromItsConfiguration() {
        XCTAssertEqual(AgentHarnessFlags.codexDisabledIntegrations(["skills-library", "session-recall", "odd name", "whytap", "datagrip"],
                                                                   configured: ["skills-library", "odd name", "whytap", "datagrip"]),
                       ["-c", "mcp_servers.datagrip.enabled=false", "-c", "mcp_servers.skills-library.enabled=false"],
                       "a plugin's server, an unsafe name and Whytap's own server get no override")
        XCTAssertEqual(AgentHarnessFlags.codexDisabledIntegrations([], configured: ["a"]), [])
    }

    func testTodoCanStillListServicesWithoutAnAgentConnection() async throws {
        let offline = try await HarnessIntegrationsModel.liveRead(.native)
        XCTAssertTrue(offline.isEmpty)
        let services = HarnessIntegrationsModel.sorted([
            .init(name: "offline", state: .failed, origin: .user),
            .init(name: "working", state: .connected(tools: 1), origin: .user)
        ])
        XCTAssertEqual(services.map(\.name), ["working", "offline"])
        XCTAssertEqual(HarnessIntegrationsModel.message(HarnessIntegrationsError.notInstalled, harness: .codex),
                       "Codex isn’t on this Mac.")
    }

    // MARK: The user's real CLIs (opt-in)

    /// Starts the Claude Code and Codex on this Mac, as Settings does. Prints
    /// names and states only.
    func test_live_readers() async throws {
        guard ProcessInfo.processInfo.environment["EXODIA_LIVE_HARNESS"] == "1" else {
            throw XCTSkip("set EXODIA_LIVE_HARNESS=1 to ask the installed Claude Code and Codex")
        }
        let claude = try await ClaudeIntegrationsReader().read()
        print("LIVE claude:", claude.count, claude.map { "\($0.title)=\($0.stateLabel)" }.joined(separator: "; "))
        XCTAssertFalse(claude.isEmpty)
        XCTAssertFalse(claude.contains { HarnessIntegration.isWhytap($0.name) })
        let codex = try await CodexIntegrationsReader().read()
        print("LIVE codex:", codex.count, codex.map { "\($0.title)=\($0.stateLabel)/\($0.canSwitchOff)" }.joined(separator: "; "))
        XCTAssertFalse(codex.isEmpty)
    }
}
