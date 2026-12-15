import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// Features → Agent: the harness's integrations and the Agent's choice among
/// them, the per-turn flags that apply it, and Codex's speeds.
/// WHY: .project-docs/decisions/2026-11-29-agent-harness-integrations.md
@MainActor
final class HarnessIntegrationsTests: XCTestCase {
    private func stores() -> (AgentProviderStore, AgentSettingsStore, UserDefaults) {
        let suite = "HarnessIntegrationsTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let store = AgentProviderStore(defaults: defaults)
        let settings = AgentSettingsStore(defaults: defaults, codexConfig: .init(), whytapMCPCommand: { nil })
        return (store, settings, defaults)
    }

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

    // MARK: The user's steps

    private func model(_ store: AgentProviderStore, _ settings: AgentSettingsStore,
                       read: @escaping (CLIProviderID) async throws -> [HarnessIntegration]) -> HarnessIntegrationsModel {
        HarnessIntegrationsModel(store: store, settings: settings, read: read)
    }

    func testSwitchingOneOffReachesTheNextTurnAndIsKeptPerHarness() async {
        let (store, settings, defaults) = stores()
        store.markConnected(.claude)
        let gmail = HarnessIntegration(name: "claude.ai Gmail", state: .connected(tools: 31), origin: .claudeAI)
        let telegram = HarnessIntegration(name: "telegram", state: .connected(tools: 6), origin: .user)
        let model = model(store, settings) { _ in [telegram, gmail] }
        await model.load()
        XCTAssertEqual(model.integrations.map(\.title), ["Gmail", "telegram"])
        XCTAssertEqual(model.summary, "2 on", "everything the harness has is on until the user says otherwise")
        XCTAssertEqual(settings.options(for: .claude).disabledIntegrations, [])

        model.set(false, for: gmail)
        XCTAssertFalse(model.isOn(gmail))
        XCTAssertTrue(model.isOn(telegram))
        XCTAssertEqual(model.summary, "1 on · 1 off for the Agent")
        XCTAssertEqual(settings.options(for: .claude).disabledIntegrations, ["claude.ai Gmail"])
        XCTAssertEqual(settings.options(for: .codex).disabledIntegrations, [], "Codex's servers are another list")
        XCTAssertEqual(defaults.stringArray(forKey: "agent.claude.disabledIntegrations"), ["claude.ai Gmail"])

        // A new launch reads the same choice.
        let relaunched = AgentSettingsStore(defaults: defaults, codexConfig: .init(), whytapMCPCommand: { nil })
        XCTAssertEqual(relaunched.options(for: .claude).disabledIntegrations, ["claude.ai Gmail"])

        model.set(true, for: gmail)
        XCTAssertEqual(settings.options(for: .claude).disabledIntegrations, [])
    }

    func testAServerTheHarnessHasOffOrCannotOverrideHasNoWorkingSwitch() async {
        let (store, settings, _) = stores()
        store.markConnected(.codex)
        let plugin = HarnessIntegration(name: "session-recall", state: .available, origin: .plugin(""), canSwitchOff: false)
        let off = HarnessIntegration(name: "computer-use", state: .offInHarness, origin: .user)
        let model = model(store, settings) { _ in [off, plugin] }
        await model.load()
        XCTAssertTrue(model.isOn(plugin))
        XCTAssertFalse(model.canSwitch(plugin))
        model.set(false, for: plugin)
        XCTAssertEqual(settings.codexDisabledIntegrations, [], "nothing is stored that a turn could not apply")
        XCTAssertFalse(model.isOn(off))
        XCTAssertFalse(model.canSwitch(off))
        XCTAssertEqual(model.summary, "1 on", "a server off in Codex itself is not counted")
        XCTAssertEqual(model.working, [plugin])
        XCTAssertEqual(model.notWorking, [off])
    }

    func testChangingTheHarnessReadsItsOwnListAndAFailureSaysWhy() async {
        let (store, settings, _) = stores()
        var reads: [CLIProviderID] = []
        let model = model(store, settings) { id in
            reads.append(id)
            if id == .codex { throw HarnessIntegrationsError.timedOut }
            return [HarnessIntegration(name: "telegram", state: .connected(tools: 1), origin: .user)]
        }
        await model.load()
        XCTAssertEqual(reads, [], "no harness chosen: nothing is started")
        XCTAssertEqual(model.summary, "Choose a harness first")

        store.markConnected(.claude)
        await model.load()
        await model.load()
        XCTAssertEqual(reads, [.claude], "opening the screen again does not start Claude Code again")
        await model.load(force: true)
        XCTAssertEqual(reads, [.claude, .claude], "Refresh does")

        store.markConnected(.codex)
        await model.load()
        XCTAssertEqual(reads.last, .codex)
        XCTAssertEqual(model.integrations, [])
        XCTAssertEqual(model.error, "Codex didn’t answer in time. Try again.")
        await model.load()
        XCTAssertEqual(reads.count, 4, "a failed read is tried again when the screen opens")
    }

    func testOnlyWorkingServersAreShownAndTheClosedLineNeedsNoRead() async {
        let (store, settings, _) = stores()
        store.markConnected(.claude)
        let gmail = HarnessIntegration(name: "claude.ai Gmail", state: .connected(tools: 31), origin: .claudeAI)
        let starting = HarnessIntegration(name: "playwright", state: .starting, origin: .user)
        let empty = HarnessIntegration(name: "plugin:design:gmail", state: .failed, origin: .plugin("design"))
        let signedOut = HarnessIntegration(name: "claude.ai Notion", state: .needsSignIn, origin: .claudeAI)
        var reads = 0
        let model = model(store, settings) { _ in reads += 1; return [empty, signedOut, starting, gmail] }

        // Closed and never read: the line is known without starting the harness.
        XCTAssertEqual(model.summary, "Everything Claude Code has")
        settings.claudeDisabledIntegrations = ["claude.ai Gmail"]
        XCTAssertEqual(model.summary, "1 off for the Agent")
        XCTAssertEqual(reads, 0)

        await model.load()
        XCTAssertEqual(model.working.map(\.title), ["Gmail", "playwright"], "a plugin's server without an address and a signed-out one stay behind Show")
        XCTAssertEqual(model.notWorking.map(\.title), ["Notion", "gmail"])
        XCTAssertEqual(model.summary, "1 on · 1 off for the Agent")
        XCTAssertEqual(AgentIntegrationsSection.notWorkingLine(2, harness: .claude), "2 more aren’t working in Claude Code")
        XCTAssertEqual(AgentIntegrationsSection.notWorkingLine(1, harness: .codex), "1 more isn’t working in Codex")
    }

    func testTheFootnoteSaysWhenTheAgentUsesNone() {
        XCTAssertFalse(AgentIntegrationsSection.footnote(.claude, allowActions: true).contains("uses none"))
        XCTAssertTrue(AgentIntegrationsSection.footnote(.claude, allowActions: false)
            .hasSuffix("While “Allow file edits and commands” is off, the Agent uses none of them."))
        XCTAssertTrue(AgentIntegrationsSection.footnote(.codex, allowActions: true).hasPrefix("These are the integrations Codex already has."))
    }

    // MARK: Codex speed

    private func harness(_ store: AgentProviderStore, _ settings: AgentSettingsStore,
                         tiers: [CodexModelOption.ServiceTier]) -> HarnessSettingsModel {
        HarnessSettingsModel(store: store, settings: settings, probe: { _ in .connected(sessionID: nil) },
                             refreshClaude: { _ in },
                             refreshCodex: { settings in
                                 settings.updateCodexCatalog([CodexModelOption(
                                     model: "gpt-6.2-sol", displayName: "GPT-6.2 Sol",
                                     supportedReasoningEfforts: [.init(reasoningEffort: "low")],
                                     defaultReasoningEffort: "low", serviceTiers: tiers, isDefault: true)])
                             })
    }

    func testEverySpeedCodexListsCanBeChosenAndReachesTheTurn() async {
        let (store, settings, _) = stores()
        let model = harness(store, settings, tiers: [
            .init(id: "priority", name: "Fast", description: "2x speed, increased usage"),
            .init(id: "ultrafast", name: "Ultrafast", description: "The fastest available responses."),
        ])
        await model.choose(.codex)
        XCTAssertEqual(model.speedTiers.map(\.id), ["priority", "ultrafast"])
        XCTAssertEqual(model.speed, "default")
        XCTAssertNil(model.speedTier)

        model.setSpeed("ultrafast")
        XCTAssertEqual(settings.options(for: .codex).serviceTier, "ultrafast")
        XCTAssertEqual(CodexProvider.cliServiceTier("ultrafast"), "ultrafast")
        XCTAssertEqual(model.summaryParts.last, "Ultrafast")
        XCTAssertEqual(model.speedTier?.description, "The fastest available responses.")

        model.setSpeed("priority")
        XCTAssertEqual(CodexProvider.cliServiceTier(settings.options(for: .codex).serviceTier ?? ""), "fast")
        XCTAssertEqual(model.summaryParts.last, "Fast")

        model.setSpeed("warp")
        XCTAssertEqual(model.speed, "priority", "a speed the model does not list is not stored")

        model.setSpeed(HarnessSettingsModel.standardSpeed)
        XCTAssertEqual(settings.options(for: .codex).serviceTier, "default")
        XCTAssertEqual(model.summaryParts.last, "Low", "Standard adds no word to the summary")
    }

    // MARK: Prompt

    func testTheOwnIntegrationPromptNamesTheChosenHarnessAndKeepsSecretsOut() {
        let claude = CodingAgentPrompt.integration(harness: .claude)
        XCTAssertTrue(claude.contains("claude mcp add --scope user"))
        XCTAssertFalse(claude.contains("codex mcp add"))
        let codex = CodingAgentPrompt.integration(harness: .codex)
        XCTAssertTrue(codex.contains("codex mcp add"))
        XCTAssertTrue(codex.contains("on my own Codex"))
        for prompt in [claude, codex, CodingAgentPrompt.integration(harness: nil)] {
            XCTAssertTrue(prompt.contains("never put them in the code, in command-line arguments"))
            XCTAssertTrue(prompt.contains("Ask me before installing packages, signing in anywhere or sending anything."))
        }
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

    // MARK: Picture (opt-in)

    func test_render_agent_screen() async throws {
        guard let output = ProcessInfo.processInfo.environment["EXODIA_AGENT_SCREEN_RENDER_DIR"] else {
            throw XCTSkip("set EXODIA_AGENT_SCREEN_RENDER_DIR to write the pictures")
        }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for state in ["choose", "claude", "codex"] {
            let (store, settings, _) = stores()
            let harness = harness(store, settings, tiers: [
                .init(id: "priority", name: "Fast", description: "2x speed, increased usage"),
                .init(id: "ultrafast", name: "Ultrafast", description: "The fastest available responses for latency-sensitive work."),
            ])
            if state == "claude" { await harness.choose(.claude) }
            if state == "codex" { await harness.choose(.codex); harness.setSpeed("ultrafast") }
            let list: [HarnessIntegration] = state == "codex"
                ? [.init(name: "skills-library", state: .available, origin: .user),
                   .init(name: "session-recall", state: .available, origin: .plugin(""), canSwitchOff: false),
                   .init(name: "computer-use", state: .offInHarness, origin: .user)]
                : [.init(name: "claude.ai Gmail", state: .connected(tools: 31), origin: .claudeAI),
                   .init(name: "claude.ai Slack", state: .connected(tools: 19), origin: .claudeAI),
                   .init(name: "telegram", state: .connected(tools: 6), origin: .user),
                   .init(name: "plugin:session-recall:session-recall", state: .connected(tools: 5), origin: .plugin("session-recall")),
                   .init(name: "claude.ai Notion", state: .needsSignIn, origin: .claudeAI),
                   .init(name: "plugin:data:snowflake", state: .failed, origin: .plugin("data"))]
            let integrations = HarnessIntegrationsModel(store: store, settings: settings) { _ in list }
            await integrations.load()
            if state == "claude" { integrations.set(false, for: list[1]) }
            for (dark, open) in [(false, false), (true, true)] {
                let view = AgentFeatureSettings(settings: settings, harness: harness, integrations: integrations, copyText: { _ in },
                                                integrationsExpanded: open)
                    .padding(24)
                    .frame(width: 640)
                    .background(MacSettingsTheme.bgContent)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: view)
                let size = NSSize(width: 640, height: 900)
                host.frame = NSRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                                      styleMask: .borderless, backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: directory.appendingPathComponent("agent-\(state)-\(dark ? "dark" : "light").png"))
                window.contentView = nil
            }
        }
    }
}
