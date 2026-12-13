import Darwin
import Foundation
import os.log

/// One MCP server the user's Claude Code or Codex already has: a plugin's
/// server, a claude.ai connector, or one the user added. Whytap only lists
/// them and lets the user keep one away from the Agent; it never installs,
/// or signs in. A server's configuration (command, URL, tokens) is read only
/// into `launch`, in memory, for To-do's poll.
// WHY: .project-docs/decisions/2026-11-29-agent-harness-integrations.md
struct HarnessIntegration: Equatable, Identifiable, Sendable {
    enum State: Equatable, Sendable {
        /// The harness connected to it (Claude Code), with its tool count.
        case connected(tools: Int)
        /// Listed and enabled; the harness did not say more (Codex).
        case available
        case needsSignIn
        case failed
        /// Still starting when the check ended.
        case starting
        /// Switched off in the harness itself.
        case offInHarness
    }

    enum Origin: Equatable, Sendable {
        case user
        case plugin(String)
        case claudeAI
        case project
    }

    /// The server's name exactly as the harness reports it.
    let name: String
    var state: State
    var origin: Origin
    /// Whether Whytap can keep it away from one turn. False for a Codex
    /// plugin's server: overriding it breaks Codex's configuration.
    var canSwitchOff = true
    /// Full names of the server's tools that the server itself marks as
    /// read-only (Claude Code reports each tool's annotations). To-do's
    /// unattended check may use these and nothing else of the server.
    // WHY: .project-docs/decisions/2026-11-30-todo-connectors.md
    var readOnlyTools: [String] = []
    /// How the harness starts or reaches the server, when Whytap can do the
    /// same and ask it directly (To-do's poll). In memory only.
    // WHY: .project-docs/decisions/2026-11-30-todo-polling.md
    var launch: MCPLaunch?
    var enabledTools: [String]?
    var disabledTools: [String] = []

    func permitsTool(_ name: String) -> Bool {
        (enabledTools?.contains(name) ?? true) && !disabledTools.contains(name)
    }

    var id: String { name }

    /// What a person reads: "Gmail", not "claude.ai Gmail" or "plugin:design:gmail".
    var title: String {
        switch origin {
        case .claudeAI:
            let prefix = "claude.ai "
            return name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
        case .plugin:
            return name.split(separator: ":").last.map(String.init) ?? name
        case .user, .project:
            return name
        }
    }

    var originLabel: String {
        switch origin {
        case .user: return "Added by you"
        case .plugin(let plugin): return plugin.isEmpty ? "Plugin" : "\(plugin) plugin"
        case .claudeAI: return "claude.ai connector"
        case .project: return "This folder"
        }
    }

    var stateLabel: String {
        switch state {
        case .connected(let tools): return tools == 1 ? "1 tool" : "\(tools) tools"
        case .available: return "Ready"
        case .needsSignIn: return "Needs sign-in"
        case .failed: return "Couldn’t connect"
        case .starting: return "Still starting"
        case .offInHarness: return "Off"
        }
    }

    var isProblem: Bool {
        switch state {
        case .needsSignIn, .failed: return true
        case .connected, .available, .starting, .offInHarness: return false
        }
    }

    /// The prefix of every tool the server gives Claude Code: characters
    /// outside letters, digits, `_` and `-` become `_`
    /// (`plugin:design:google calendar` → `mcp__plugin_design_google_calendar`).
    /// Verified live with Claude Code 2.1.325.
    static func claudeToolPrefix(_ name: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        let scalars = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return "mcp__" + String(scalars)
    }

    /// Whytap's own server is added to every turn and is not a choice.
    static func isWhytap(_ name: String) -> Bool {
        name.caseInsensitiveCompare(AgentHarnessFlags.whytapServerName) == .orderedSame
    }

    /// The name Case -> Connect gave its own entry before Case joined the one
    /// `whytap` server (2026-11-21), and what that server calls itself.
    static let legacyCaseEntryName = "case"
    static let whytapServerInfoNames: Set<String> = ["whytap", "whytap-case"]

    /// Part of Whytap itself, so not an integration to list: the `whytap`
    /// server, and an older separate Case entry. Case key names are already
    /// in the `whytap` server every turn gets. A connected server is known by
    /// the name it gives itself, whatever the entry is called; one that did
    /// not connect, only by the entry's name.
    // WHY: .project-docs/decisions/2026-11-21-one-whytap-mcp-server.md
    static func isPartOfWhytap(entry name: String, serverInfoName: String?) -> Bool {
        if let serverInfoName { return whytapServerInfoNames.contains(serverInfoName) }
        return isWhytap(name) || name.caseInsensitiveCompare(legacyCaseEntryName) == .orderedSame
    }
}

enum HarnessIntegrationsError: Error, Equatable {
    case notInstalled
    case timedOut
    case unreadable
    case workspaceUnavailable
}

/// Asks the user's Claude Code which MCP servers it has: `mcp_status` control
/// requests over the stream-json protocol, repeated until no server is still
/// starting or the deadline passes. No user message is written, so no model
/// request is made. Each entry also carries the server's configuration
/// (command, arguments, environment, URL). It is never logged or stored; it
/// is decoded only into `HarnessIntegration.launch`, kept in memory, so To-do's
/// poll can ask the server itself (the owner allowed this on 2026-11-30).
// WHY: .project-docs/decisions/2026-11-30-todo-polling.md
// WHY: .project-docs/decisions/2026-11-29-agent-harness-integrations.md
struct ClaudeIntegrationsReader: Sendable {
    static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "agent.cli")
    static let requestPrefix = "whytap-mcp-"

    var locate: @Sendable () -> URL? = { ClaudeBinaryLocator().locate() }
    /// The whole check; servers still starting then are reported as such.
    var timeout: TimeInterval = 12
    var run: @Sendable (URL, TimeInterval) throws -> [HarnessIntegration] = {
        try ClaudeIntegrationsReader.defaultRun(binary: $0, timeout: $1)
    }

    func read() async throws -> [HarnessIntegration] {
        guard let binary = locate() else { throw HarnessIntegrationsError.notInstalled }
        let run = self.run
        let timeout = self.timeout
        let list = try await Task.detached(priority: .userInitiated) { try run(binary, timeout) }.value
        os_log("claude integrations: servers=%{public}d", log: Self.log, type: .default, list.count)
        return list
    }

    static func request(_ number: Int) -> String {
        #"{"type":"control_request","request_id":"\#(requestPrefix)\#(number)","request":{"subtype":"mcp_status"}}"#
    }

    /// Decodes one `mcp_status` control_response line. Nil for any other line.
    static func parse(controlResponse line: String) -> [HarnessIntegration]? {
        guard let data = line.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object["type"] as? String == "control_response",
              let response = object["response"] as? [String: Any],
              (response["request_id"] as? String)?.hasPrefix(requestPrefix) == true,
              response["subtype"] as? String == "success",
              let body = response["response"] as? [String: Any],
              let servers = body["mcpServers"] as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        return servers.compactMap { entry -> HarnessIntegration? in
            guard let name = entry["name"] as? String, !name.isEmpty, name.count <= 200,
                  !HarnessIntegration.isPartOfWhytap(
                      entry: name, serverInfoName: (entry["serverInfo"] as? [String: Any])?["name"] as? String),
                  seen.insert(name).inserted else { return nil }
            let state: HarnessIntegration.State
            switch entry["status"] as? String {
            case "connected": state = .connected(tools: (entry["tools"] as? [Any])?.count ?? 0)
            case "needs-auth": state = .needsSignIn
            case "failed": state = .failed
            case "disabled": state = .offInHarness
            default: state = .starting
            }
            var integration = HarnessIntegration(name: name, state: state,
                                                 origin: origin(name: name, scope: entry["scope"] as? String))
            if case .connected = state {
                integration.readOnlyTools = readOnlyTools(of: name, entry["tools"])
                integration.enabledTools = (entry["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
                integration.launch = MCPLaunch.claude(config: entry["config"])
            }
            return integration
        }
    }

    /// The tools a server marks `readOnly`, as Claude Code names them
    /// (`mcp__<server>__<tool>`). A tool with any other mark, with no mark or
    /// with a name that could not sit in a comma-separated flag is left out.
    static func readOnlyTools(of server: String, _ tools: Any?) -> [String] {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        let prefix = HarnessIntegration.claudeToolPrefix(server)
        return ((tools as? [[String: Any]]) ?? []).prefix(500).compactMap { tool -> String? in
            guard let name = tool["name"] as? String, !name.isEmpty, name.count <= 120,
                  name.unicodeScalars.allSatisfy(allowed.contains),
                  let marks = tool["annotations"] as? [String: Any],
                  marks["readOnly"] as? Bool == true, marks["destructive"] as? Bool != true else { return nil }
            return "\(prefix)__\(name)"
        }
    }

    static func origin(name: String, scope: String?) -> HarnessIntegration.Origin {
        if scope == "claudeai" || name.hasPrefix("claude.ai ") { return .claudeAI }
        if name.hasPrefix("plugin:") {
            let parts = name.split(separator: ":")
            return .plugin(parts.count >= 2 ? String(parts[1]) : "")
        }
        if scope == "project" || scope == "local" { return .project }
        return .user
    }

    /// Starts `claude -p` in stream-json mode in the Agent's own folder, like
    /// a turn and the model list do, and stops it as soon as the list is
    /// complete. Fails closed without that folder.
    @Sendable
    static func defaultRun(binary: URL, timeout: TimeInterval,
                           workspace: () throws -> URL = { try AgentDaemonWorkingDirectory.ensure() }) throws -> [HarnessIntegration] {
        guard let folder = try? workspace() else { throw HarnessIntegrationsError.workspaceUnavailable }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        process.environment = ClaudeCodeProvider.childEnvironment()
        process.currentDirectoryURL = folder
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let state = IntegrationsPollState()
        output.fileHandleForReading.readabilityHandler = { state.receive($0.availableData) }
        process.terminationHandler = { _ in state.finish() }
        do { try process.run() } catch { throw HarnessIntegrationsError.notInstalled }

        let deadline = Date().addingTimeInterval(timeout)
        var number = 0
        var answered = false
        while Date() < deadline {
            try? input.fileHandleForWriting.write(contentsOf: Data((request(number) + "\n").utf8))
            number += 1
            let wait = min(max(deadline.timeIntervalSinceNow, 0), 4)
            if state.answered.wait(timeout: .now() + wait) == .timedOut { continue }
            answered = true
            // Complete, or the child is gone: nothing more will change.
            if state.isSettled { break }
            Thread.sleep(forTimeInterval: min(0.8, max(deadline.timeIntervalSinceNow, 0)))
        }
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        guard let list = state.latest else {
            throw answered ? HarnessIntegrationsError.unreadable : HarnessIntegrationsError.timedOut
        }
        return list
    }
}

/// Collects `mcp_status` answers on one serial queue.
private final class IntegrationsPollState: @unchecked Sendable {
    /// Signalled once per answer, and once when the child exits.
    let answered = DispatchSemaphore(value: 0)
    private let queue = DispatchQueue(label: "com.sidekey.claude-integrations")
    private var lines = ProcessLineBuffer()
    private var received = 0
    private var finished = false
    private var list: [HarnessIntegration]?

    var latest: [HarnessIntegration]? { queue.sync { list } }
    /// No server is still starting, or no further answer can arrive.
    var isSettled: Bool {
        queue.sync { finished || (list.map { !$0.contains { $0.state == .starting } } ?? false) }
    }

    func receive(_ chunk: Data) {
        queue.async {
            guard !self.finished else { return }
            guard !chunk.isEmpty else { return self.complete() }
            self.received += chunk.count
            // Hooks can print before the answers; a runaway stream is cut off.
            guard self.received <= 8 * 1024 * 1024 else { return self.complete() }
            for line in self.lines.append(chunk) {
                if let parsed = ClaudeIntegrationsReader.parse(controlResponse: line) {
                    self.list = parsed
                    self.answered.signal()
                }
            }
        }
    }

    func finish() { queue.async { self.complete() } }

    private func complete() {
        guard !finished else { return }
        finished = true
        answered.signal()
    }
}

/// Asks the user's Codex which MCP servers it has (`codex mcp list --json`).
/// Only names, the enabled flag and the sign-in state are decoded.
// WHY: .project-docs/decisions/2026-11-29-agent-harness-integrations.md
struct CodexIntegrationsReader: Sendable {
    var locate: @Sendable () -> URL? = { CodexBinaryLocator().locate() }
    var runOneShot: @Sendable (URL, [String]) -> ProcessResult? = {
        ProcessOneShot.run(binary: $0, args: $1, environment: CodexProvider.childEnvironment(for: $0), timeout: 20)
    }
    /// Servers written in the user's Codex configuration; only those take a
    /// per-turn override.
    var configuredServers: @Sendable () -> Set<String> = { CodexIntegrationsReader.configuredServers() }

    func read() async throws -> [HarnessIntegration] {
        guard let binary = locate() else { throw HarnessIntegrationsError.notInstalled }
        let runOneShot = self.runOneShot
        let result = await Task.detached(priority: .userInitiated) { runOneShot(binary, ["mcp", "list", "--json"]) }.value
        guard let result else { throw HarnessIntegrationsError.timedOut }
        guard result.exitCode == 0, let list = Self.parse(result.stdout, configured: configuredServers()) else {
            throw HarnessIntegrationsError.unreadable
        }
        return list
    }

    static func parse(_ text: String, configured: Set<String>,
                      environment: [String: String] = CodexProvider.childEnvironment()) -> [HarnessIntegration]? {
        guard let data = text.data(using: .utf8),
              let servers = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        return servers.compactMap { entry -> HarnessIntegration? in
            guard let name = entry["name"] as? String, !name.isEmpty, name.count <= 200,
                  !HarnessIntegration.isPartOfWhytap(entry: name, serverInfoName: nil),
                  seen.insert(name).inserted else { return nil }
            let state: HarnessIntegration.State
            if entry["enabled"] as? Bool == false {
                state = .offInHarness
            } else if ["not_logged_in", "notLoggedIn"].contains(entry["auth_status"] as? String ?? "") {
                state = .needsSignIn
            } else {
                state = .available
            }
            let inConfig = configured.contains(name)
            var integration = HarnessIntegration(name: name, state: state, origin: inConfig ? .user : .plugin(""),
                                                 canSwitchOff: inConfig && isOverridable(name))
            if state == .available {
                integration.enabledTools = entry["enabled_tools"] as? [String]
                integration.disabledTools = entry["disabled_tools"] as? [String] ?? []
                integration.launch = MCPLaunch.codex(transport: entry["transport"], environment: environment)
            }
            return integration
        }
    }

    /// A name that is safe as a bare key in a `-c mcp_servers.<name>.enabled` override.
    static func isOverridable(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.allSatisfy {
            (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45
        }
    }

    /// `[mcp_servers.<name>]` tables in the user's Codex configuration. A
    /// server that is not there (a plugin's) must not be overridden: Codex
    /// then sees a server without a transport and refuses to start.
    /// Verified live with codex-cli 0.171.0.
    static func configuredServers(path: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".codex/config.toml")) -> Set<String> {
        guard let text = try? String(contentsOf: path, encoding: .utf8) else { return [] }
        return configuredServers(in: text)
    }

    static func configuredServers(in text: String) -> Set<String> {
        var names = Set<String>()
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("[mcp_servers."), let close = line.firstIndex(of: "]") else { continue }
            var key = String(line[line.index(line.startIndex, offsetBy: "[mcp_servers.".count)..<close])
            if key.hasPrefix("\"") {
                key.removeFirst()
                guard let quote = key.firstIndex(of: "\"") else { continue }
                key = String(key[..<quote])
            } else if let dot = key.firstIndex(of: ".") {
                key = String(key[..<dot])
            }
            if !key.isEmpty { names.insert(key) }
        }
        return names
    }
}
