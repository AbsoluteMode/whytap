import Foundation

/// Command-line flags that apply the user's Agent settings to their own
/// Claude Code or Codex. Pure functions, so every combination is testable
/// without starting a CLI.
///
/// "Allow file edits and commands" never maps to a blanket bypass
/// (`bypassPermissions`, `--dangerously-bypass-approvals-and-sandbox`):
/// - On: the harness stops before an action and asks; `AgentActionPolicy`
///   drops the questions about reading and the rest become a card in the
///   island. Codex asks only through `codex app-server`, so its flags here
///   are configuration for that command.
/// - On with Bypass mode: the harness's own reviewed autonomy. Claude Code
///   `auto` mode decides each action with its classifier; Codex runs in its
///   workspace-write sandbox and its `auto_review` reviewer answers escalation
///   requests. An action neither approves is refused, not asked.
/// - Off: reading, web search and Whytap's own tools only. Claude Code drops
///   its file-writing and command tools and refuses anything not pre-approved;
///   Codex runs read-only with no approvals.
/// Verified live with Claude Code 2.1.325 and codex-cli 0.171.0 (new and
/// resumed turns, and a Claude subagent under Off).
// WHY: .project-docs/decisions/2026-11-27-agent-harness-cli.md
enum AgentHarnessFlags {
    /// The MCP server name the Agent's Whytap tools are reached under. Matches
    /// the name Integrations → Coding tools registers, so a turn replaces that
    /// entry instead of adding a second copy.
    static let whytapServerName = "whytap"

    // Separate from the server installed for external clients. Only interactive
    // Agent turns get this helper. WHY: .project-docs/decisions/2026-10-22-agent-answers-and-screen.md
    static let screenServerName = "whytap_screen"
    static let screenTool = "whytap_capture_screen"
    private static let screenArguments = ["app", "screen-mcp"]

    /// The Agent writes drafts in its cwd. That directory must not also
    /// supply permission rules, hooks or MCP configuration to the child.
    /// Keep user settings and Whytap's explicit per-invocation overrides.
    static let claudeSettings = ["--setting-sources", "user"]

    /// Match the exact path used by Codex. Foundation symlink resolution
    /// shortens /private/var to /var on macOS, creating a different trust key.
    static func workspacePath(_ directory: URL) -> String {
        guard let resolved = realpath(directory.path, nil) else { return directory.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Override trust for this process only. An inline table quotes the
    /// complete path (Codex splits dotted -c keys even inside quotes).
    static func codexWorkspace(_ directory: URL) -> [String] {
        let path = workspacePath(directory)
        return ["-c", #"projects={\#(tomlString(path))={trust_level="untrusted"}}"#]
    }

    /// Claude Code tools that change files or run code. Removed under Off.
    static let claudeWriteTools = ["Bash", "PowerShell", "Monitor", "Edit", "Write", "NotebookEdit"]
    /// Claude Code tools Off still allows without asking.
    static let claudeReadTools = ["Read", "Grep", "Glob", "WebSearch", "WebFetch", "mcp__\(whytapServerName)"]

    /// `disabledIntegrations`: MCP servers of the user's Claude Code that the
    /// user switched off for the Agent (Features → Agent → Integrations).
    /// Their tools are denied for this turn only; Claude Code's own setup is
    /// not changed. Whytap's own server is never denied.
    // WHY: .project-docs/decisions/2026-11-29-agent-harness-integrations.md
    static func claude(allowActions: Bool, disabledIntegrations: [String] = [], includeScreen: Bool = false) -> [String] {
        let denied = disabledIntegrations
            .filter { !HarnessIntegration.isWhytap($0) }
            .map(HarnessIntegration.claudeToolPrefix)
        if allowActions {
            let base = ["--permission-mode", "auto", "--permission-prompts", "none"]
            return denied.isEmpty ? base : base + ["--disallowedTools", denied.joined(separator: ",")]
        }
        let screen = includeScreen ? ["mcp__\(screenServerName)__\(screenTool)"] : []
        return [
            "--permission-mode", "dontAsk",
            "--permission-prompts", "none",
            "--disallowedTools", (claudeWriteTools + denied).joined(separator: ","),
            "--allowedTools", (claudeReadTools + screen).joined(separator: ","),
        ]
    }

    /// Ask mode, the default. `manual` asks about everything that is not
    /// allowed by name here or by the user's own Claude Code rules, and
    /// `stdio` sends each question to Whytap over the control protocol
    /// (`--permission-prompts host` alone refuses instead of asking).
    /// Verified live with Claude Code 2.1.347.
    // WHY: .project-docs/decisions/2026-12-13-agent-accept.md
    static func claudeAsking(disabledIntegrations: [String] = []) -> [String] {
        let denied = disabledIntegrations
            .filter { !HarnessIntegration.isWhytap($0) }
            .map(HarnessIntegration.claudeToolPrefix)
        return ["--permission-mode", "manual", "--permission-prompt-tool", "stdio",
                "--allowedTools", claudeReadTools.filter { !$0.hasPrefix("mcp__") }.joined(separator: ",")]
            + (denied.isEmpty ? [] : ["--disallowedTools", denied.joined(separator: ",")])
    }

    /// Ask mode for `codex app-server`. Codex may write only in the Agent's
    /// own folder and has no network, whatever the user's configuration adds,
    /// so everything else comes as a question. `writes`: a server's tool asks
    /// unless the server marks it as reading. A plugin's server cannot be
    /// overridden and keeps Codex's default, which asks about unmarked tools.
    // WHY: .project-docs/decisions/2026-12-13-agent-accept.md
    static func codexAsking(configured: Set<String>) -> [String] {
        let servers = configured.filter(CodexIntegrationsReader.isOverridable).sorted()
            .map { "mcp_servers.\($0).default_tools_approval_mode=\"writes\"" }
        return ([#"approval_policy="on-request""#, #"approvals_reviewer="user""#, #"sandbox_mode="workspace-write""#,
                 "sandbox_workspace_write.network_access=false", "sandbox_workspace_write.writable_roots=[]",
                 #"apps._default.default_tools_approval_mode="writes""#] + servers)
            .flatMap { ["-c", $0] }
    }

    /// Claude Code tools an unattended run never gets, on top of the write
    /// tools: reading local files and reaching the web would let text found
    /// in a service pull data out, and a subagent is another way to try.
    static let claudeUnattendedDenied = ["Read", "Grep", "Glob", "WebSearch", "WebFetch", "Agent", "Task"]

    /// An unattended run: `dontAsk` refuses everything that is not in
    /// `tools`, and the built-in tools are denied by name as well.
    // WHY: .project-docs/decisions/2026-11-30-todo-connectors.md
    static func claude(onlyTools tools: [String]) -> [String] {
        [
            "--permission-mode", "dontAsk",
            "--permission-prompts", "none",
            "--disallowedTools", (claudeWriteTools + claudeUnattendedDenied).joined(separator: ","),
            "--allowedTools", tools.joined(separator: ","),
        ]
    }

    /// The same choice for Codex: `-c mcp_servers.<name>.enabled=false` for
    /// this turn. Only for a server written in the user's Codex configuration
    /// (`configured`): overriding a plugin's server leaves Codex with a server
    /// that has no transport, and it refuses to start.
    // WHY: .project-docs/decisions/2026-11-29-agent-harness-integrations.md
    static func codexDisabledIntegrations(_ names: [String], configured: Set<String>) -> [String] {
        names.filter { configured.contains($0) && CodexIntegrationsReader.isOverridable($0) && !HarnessIntegration.isWhytap($0) }
            .sorted()
            .flatMap { ["-c", "mcp_servers.\($0).enabled=false"] }
    }

    /// Per-invocation settings only: the user's personal Codex memory stays out
    /// of Whytap's conversations and is not filled from them.
    // WHY: .project-docs/decisions/2026-12-15-interactive-harness.md
    static let codexMemory = ["-c", "memories.use_memories=false", "-c", "memories.generate_memories=false"]

    /// Whytap's To-do tools, the only ones of its server an unattended run gets.
    static let todoToolNames = ["whytap_todo_list", "whytap_todo_add", "whytap_todo_update", "whytap_todo_log"]
    /// Codex features an unattended run goes without: plugins and apps bring
    /// servers Whytap cannot limit, the rest are ways to act or reach out.
    static let codexUnattendedOff = ["features.plugins", "features.apps", "features.shell_tool", "features.unified_exec",
                                     "features.browser_use", "features.computer_use", "features.image_generation",
                                     "agents.enabled"]

    /// An unattended Codex run that can only read. A chosen server's tools
    /// that it does not mark read-only "need approval" and approvals are off,
    /// so Codex refuses them itself; every other configured server is off for
    /// the turn; of Whytap's own server only the To-do tools exist, and its
    /// three writing ones are approved by name. No shell, web, plugins, apps
    /// or subagents. Verified live with codex-cli 0.171.0.
    // WHY: .project-docs/decisions/2026-11-30-todo-connectors.md
    static func codex(readOnly run: CodexReadOnlyRun) -> [String] {
        var args = codex(allowActions: false)
        args += codexUnattendedOff.flatMap { ["-c", "\($0)=false"] }
        args += ["-c", #"web_search="disabled""#]
        let safe = { (name: String) in CodexIntegrationsReader.isOverridable(name) && !HarnessIntegration.isWhytap(name) }
        for name in run.off.filter(safe).sorted() {
            args += ["-c", "mcp_servers.\(name).enabled=false"]
        }
        for name in run.chosen.filter(safe).sorted() {
            args += ["-c", "mcp_servers.\(name).default_tools_approval_mode=\"writes\""]
        }
        let server = "mcp_servers.\(whytapServerName)"
        args += ["-c", "\(server).enabled_tools=[\(todoToolNames.map(tomlString).joined(separator: ","))]",
                 "-c", "\(server).default_tools_approval_mode=\"writes\""]
        for tool in todoToolNames.dropFirst() {
            args += ["-c", "\(server).tools.\(tool).approval_mode=\"approve\""]
        }
        return args
    }

    /// `-c` overrides: valid on both `codex exec` and `codex exec resume`
    /// (`resume` takes no `-s`/`--approve-for-me`), so every turn carries the
    /// current policy, including a resumed one.
    static func codex(allowActions: Bool) -> [String] {
        if allowActions {
            return ["-c", #"sandbox_mode="workspace-write""#,
                    "-c", #"approval_policy="on-request""#,
                    "-c", #"approvals_reviewer="auto_review""#]
        }
        return ["-c", #"sandbox_mode="read-only""#,
                "-c", #"approval_policy="never""#]
    }

    /// `--mcp-config` for Claude Code: the running app's own helper under the
    /// Coding tools name. The user's other MCP servers still load.
    static func claudeMCPConfig(command: [String], includeScreen: Bool) -> [String] {
        guard let executable = command.first else { return [] }
        func server(_ args: [String]) -> [String: Any] {
            ["type": "stdio", "command": executable, "args": args]
        }
        var servers = [whytapServerName: server(Array(command.dropFirst()))]
        if includeScreen { servers[screenServerName] = server(screenArguments) }
        guard let data = try? JSONSerialization.data(withJSONObject: ["mcpServers": servers],
                                                     options: [.sortedKeys, .withoutEscapingSlashes]),
              let json = String(data: data, encoding: .utf8) else { return [] }
        return ["--mcp-config", json]
    }

    /// The same server for Codex as `-c` TOML overrides.
    static func codexMCPConfig(command: [String], includeScreen: Bool) -> [String] {
        guard let executable = command.first else { return [] }
        let args = command.dropFirst().map(tomlString).joined(separator: ",")
        var flags = ["-c", "mcp_servers.\(whytapServerName).command=\(tomlString(executable))",
                     "-c", "mcp_servers.\(whytapServerName).args=[\(args)]"]
        if includeScreen {
            let server = "mcp_servers.\(screenServerName)"
            let screenArgs = screenArguments.map(tomlString).joined(separator: ",")
            flags += ["-c", "\(server).command=\(tomlString(executable))",
                      "-c", "\(server).args=[\(screenArgs)]"]
        }
        return flags
    }

    /// A TOML basic string.
    static func tomlString(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    /// The running app's helper started as `whytap mcp`, or nil outside a
    /// packaged app (tests, `swift run`).
    static var bundledWhytapMCPCommand: [String]? {
        CaseBuiltInAgentAccess.bundledHelperURL.map { [$0.path, "mcp"] }
    }
}
