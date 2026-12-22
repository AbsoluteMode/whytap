import XCTest
@testable import Sidekey

/// The real `codex` CLI reads each fixture `config.toml` in a temporary HOME.
/// Only the fresh-profile test runs a real add, confined to its temporary HOME.
/// Other changing commands use a fake runner. Skipped without Codex.
/// Fixtures include the builder's preservation checks (queue runs 7446, 44301).
// WHY: .project-docs/decisions/2026-11-21-one-whytap-mcp-server.md
final class CodexCLIConfigReadingTests: XCTestCase {
    private var codex: URL!

    override func setUpWithError() throws {
        guard let found = CodexBinaryLocator().locate() else { throw XCTSkip("Codex CLI is not installed") }
        codex = found
    }

    func test_foreign_whytap_servers_are_refused_without_changes() throws {
        let fixtures: [(String, String, CodexMCPEntry)] = [
            ("header comment", "[mcp_servers.whytap] # managed externally\ncommand = \"/usr/bin/true\"\n",
             .stdio(command: "/usr/bin/true", args: [])),
            ("inline table", "[mcp_servers]\nwhytap = { command = \"/usr/bin/true\" }\n",
             .stdio(command: "/usr/bin/true", args: [])),
            ("Unicode escape in the quoted key", "[mcp_servers.\"why\\u0074ap\"]\ncommand = \"/usr/bin/true\"\n",
             .stdio(command: "/usr/bin/true", args: [])),
            ("look-alike helper", "[mcp_servers.whytap]\ncommand = \"/opt/local/bin/whytap-metrics\"\nargs = [\"mcp\"]\n",
             .stdio(command: "/opt/local/bin/whytap-metrics", args: ["mcp"])),
            ("literal key, CRLF", "[mcp_servers.'whytap']\r\ncommand = \"npx\"\r\nargs = [\"-y\", \"other\"]\r\n",
             .stdio(command: "npx", args: ["-y", "other"])),
            ("dotted keys", "mcp_servers.whytap.command = \"npx\"\n", .stdio(command: "npx", args: [])),
            ("URL server", "[mcp_servers.whytap]\nurl = \"https://mcp.example.test/whytap\"\n", .other),
        ]
        for (label, toml, expected) in fixtures {
            let (home, helper) = try sandbox(toml)
            let runner = FakeCommandRunner()
            let connector = CodexCaseConnector(home: home, runner: runner, reader: SystemCaseCommandRunner(), locate: { self.codex })
            // Codex itself read the entry: the refusal is not a failed read.
            XCTAssertEqual(connector.entry("whytap", codex: codex), expected, label)
            XCTAssertThrowsError(try connector.install(helperPath: helper), label) { error in
                XCTAssertEqual(error as? CaseClientConnectorError, .configuredManually, label)
            }
            XCTAssertTrue(runner.calls.isEmpty, "\(label): no changing CLI call")
            XCTAssertEqual(try String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8), toml, label)
        }
    }

    @MainActor
    func test_fresh_home_connects_Case_and_Integrations_sees_the_same_server_without_granting_access() async throws {
        let (home, helper) = try sandbox(nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper)
        let connector = CodexCaseConnector(home: home, locate: { self.codex })
        let setup = CaseClientSetup(helperURL: URL(fileURLWithPath: helper), binDir: home.appendingPathComponent("bin"),
                                    flavorName: "prod", connectors: [.codex: connector], builtInAgentAvailable: { false })
        let access = CodingToolsAccess(store: { HarnessAccessStore(persistence: nil) }, probe: .live(setup: setup))
        let detected = await setup.detectInstalledClients()
        XCTAssertEqual(detected, [.codex])
        await access.refresh()
        XCTAssertEqual(access.presence[.codex], .installed(configured: false))
        for _ in 0..<2 {
            let report = await setup.connect(CaseKnownClient.codex.identity)
            XCTAssertTrue(report.problems.isEmpty, "\(report.problems)")
            await access.refresh()
            XCTAssertEqual(access.presence[.codex], .installed(configured: true))
            XCTAssertTrue(access.subtitle(.codex).hasPrefix("Whytap plugin installed."))
            XCTAssertFalse(access.isConnected(.codex), "Case setup must not grant access to meeting content")
        }
        let text = try String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: "[mcp_servers.whytap]").count, 2)
        XCTAssertEqual(connector.entry("whytap", codex: codex), .stdio(command: helper, args: ["mcp"]))
    }

    func test_absent_and_our_own_entries_are_read_correctly() throws {
        // The fake writer records an add without writing. Real Codex still reports no entry.
        var (home, helper) = try sandbox("model = \"gpt\"\n# [mcp_servers.whytap] removed\n")
        var runner = FakeCommandRunner()
        XCTAssertEqual(CodexCaseConnector(home: home, runner: runner, locate: { self.codex }).entry("whytap", codex: codex), .absent)
        XCTAssertThrowsError(try CodexCaseConnector(home: home, runner: runner, reader: SystemCaseCommandRunner(),
                                                     locate: { self.codex }).install(helperPath: helper)) { error in
            XCTAssertEqual(error as? CaseClientConnectorError, .setupNotVerified)
        }
        XCTAssertEqual(runner.calls.map(\.arguments), [["mcp", "add", "whytap", "--", helper, "mcp"]])

        // The canonical `whytap` with our older multi-line `case` entry: only `case` goes.
        (home, helper) = try sandbox(nil)
        let toml = "[mcp_servers.\"whytap\"] # Whytap\ncommand = \"\(helper)\"\nargs = [\"mcp\"]\n"
            + "[mcp_servers.case]\ncommand = '\(helper)'\nargs = [\n  \"case\",\n  \"mcp\",\n]\n"
        try toml.write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
        runner = FakeCommandRunner()
        try CodexCaseConnector(home: home, runner: runner, reader: SystemCaseCommandRunner(), locate: { self.codex })
            .install(helperPath: helper)
        XCTAssertEqual(runner.calls.map(\.arguments), [["mcp", "remove", "case"]])
    }

    /// Builder reviews (queue runs 66143, 57521), on the real CLI: any
    /// `whytap` that is not exactly `<helper> mcp` stops Connect with no
    /// changing call and keeps a working `case` entry, including a current
    /// entry that is disabled or has an empty tool allowlist.
    func test_real_codex_customized_whytap_is_left_as_is_and_case_kept() throws {
        let extras = [("timeout", "startup_timeout_sec = 45\n"), ("disabled", "enabled = false\n"),
                      ("empty tool allowlist", "enabled_tools = []\n"), ("empty tool blocklist", "disabled_tools = []\n"),
                      ("env", "[mcp_servers.whytap.env]\nTOKEN = \"synthetic-value-4821\"\n")]
        for args in ["[\"mcp\"]", "[\"app\", \"mcp\"]"] {
            for (label, extra) in extras + (args == "[\"mcp\"]" ? [] : [("plain older", "")]) {
                let (home, helper) = try sandbox(nil)
                let toml = "[mcp_servers.case]\ncommand = \"\(helper)\"\nargs = [\"case\", \"mcp\"]\n"
                    + "[mcp_servers.whytap]\ncommand = \"\(helper)\"\nargs = \(args)\n" + extra
                try toml.write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
                let runner = FakeCommandRunner()
                XCTAssertThrowsError(try CodexCaseConnector(home: home, runner: runner, reader: SystemCaseCommandRunner(),
                                                            locate: { self.codex }).install(helperPath: helper), "\(args) \(label)") { error in
                    XCTAssertEqual(error as? CaseClientConnectorError, .configuredManually, "\(args) \(label)")
                }
                XCTAssertEqual(runner.calls, [], "\(args) \(label): case kept, nothing changed")
                XCTAssertEqual(try String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8), toml)
            }
        }
    }

    /// The real CLI: a plain entry (only `env_vars = []` reported) is plain,
    /// so an older plain `case` entry is still removed on Disconnect, while one
    /// with `enabled_tools = []` stays.
    func test_real_codex_disconnect_keeps_an_explicit_empty_filter() throws {
        var (home, helper) = try sandbox(nil)
        try "[mcp_servers.case]\ncommand = \"\(helper)\"\nargs = [\"case\", \"mcp\"]\nenabled_tools = []\n"
            .write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
        var runner = FakeCommandRunner()
        try CodexCaseConnector(home: home, runner: runner, reader: SystemCaseCommandRunner(), locate: { self.codex })
            .uninstall(helperPath: helper)
        XCTAssertEqual(runner.calls, [])

        (home, helper) = try sandbox(nil)
        try "[mcp_servers.case]\ncommand = \"\(helper)\"\nargs = [\"case\", \"mcp\"]\n"
            .write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
        runner = FakeCommandRunner()
        try CodexCaseConnector(home: home, runner: runner, reader: SystemCaseCommandRunner(), locate: { self.codex })
            .uninstall(helperPath: helper)
        XCTAssertEqual(runner.calls.map(\.arguments), [["mcp", "remove", "case"]])
    }

    /// A temporary HOME with `.codex/config.toml` and a stand-in helper file,
    /// so the helper path resolves like a real one.
    private func sandbox(_ toml: String?) throws -> (URL, String) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("codex-read-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let codexDir = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        if let toml { try toml.write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8) }
        let helper = home.appendingPathComponent("Whytap.app/Contents/Helpers/whytap")
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: helper)
        return (home, helper.resolvingSymlinksInPath().path)
    }
}
