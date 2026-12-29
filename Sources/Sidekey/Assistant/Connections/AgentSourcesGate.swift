import Foundation

/// The native Agent, Settings and the coding plugin share a single connector
/// catalog. An empty catalog exposes no source tools and starts no servers.
/// WHY: .project-docs/decisions/2026-12-23-agent-connectors.md
enum AgentSourcesGate {
    static let isEnabled = true
}
