/// To-do reads the services of its own chosen coding tool.
/// Its connection is independent of Whytap Agent.
// WHY: .project-docs/decisions/2026-11-30-todo-connectors.md
@MainActor
enum HarnessIntegrationsModel {
    static func name(_ id: CLIProviderID) -> String {
        switch id {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .opencode: return "OpenCode"
        case .native: return "Whytap Agent"
        }
    }

    static func liveRead(_ id: CLIProviderID) async throws -> [HarnessIntegration] {
        switch id {
        case .claude: return try await ClaudeIntegrationsReader().read()
        case .codex: return try await CodexIntegrationsReader().read()
        case .opencode, .native: return []
        }
    }

    /// Working servers first, then the ones that need attention, by name.
    static func sorted(_ list: [HarnessIntegration]) -> [HarnessIntegration] {
        list.sorted {
            let a = rank($0.state), b = rank($1.state)
            return a != b ? a < b : $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    private static func rank(_ state: HarnessIntegration.State) -> Int {
        switch state {
        case .connected, .available: return 0
        case .starting: return 1
        case .needsSignIn: return 2
        case .failed: return 3
        case .offInHarness: return 4
        }
    }

    static func message(_ error: Error, harness: CLIProviderID) -> String {
        let name = Self.name(harness)
        switch error as? HarnessIntegrationsError {
        case .notInstalled: return "\(name) isn’t on this Mac."
        case .timedOut: return "\(name) didn’t answer in time. Try again."
        case .workspaceUnavailable: return "Couldn’t prepare the Agent’s folder. Check its permissions."
        case .unreadable, nil: return "Couldn’t read \(name)’s integrations. Try again."
        }
    }
}
