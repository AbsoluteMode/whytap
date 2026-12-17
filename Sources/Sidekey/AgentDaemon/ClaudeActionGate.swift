import Foundation

/// Sorts one Claude Code turn's permission requests: reading is answered at
/// once, the rest becomes a card. Claude Code does not say which tools their
/// server marks as reading, so the first unclear integration call is followed
/// by one `mcp_status` request on the same stdin; until it is answered (or
/// times out) such calls wait here.
// WHY: .project-docs/decisions/2026-12-13-agent-accept.md
final class ClaudeActionGate: @unchecked Sendable {
    enum Effect: Equatable {
        case send(String)
        case ask(AgentSSEEvent)
    }

    static let statusRequest = ClaudeIntegrationsReader.request(0)
    static let statusTimeout: TimeInterval = 3

    private typealias Request = (id: String, tool: String, summary: String, inputJSON: String)

    private let workspace: URL
    private let names: AgentNameIndex
    private let lock = NSLock()
    /// Nil until `mcp_status` answered or timed out.
    private var readOnlyTools: Set<String>?
    private var waiting: [Request] = []
    private var calls: [String: (server: String, tool: String)] = [:]

    init(workspace: URL, names: AgentNameIndex) {
        self.workspace = workspace
        self.names = names
    }

    /// Integration answers fill the index of names.
    func observe(_ event: ClaudeStreamEvent) {
        lock.lock()
        defer { lock.unlock() }
        switch event {
        case .toolUse(let id, let name, _):
            calls[id] = AgentActionPolicy.integrationTool(name)
        case .toolResult(let id, let text):
            guard let call = calls.removeValue(forKey: id) else { return }
            names.learn(server: call.server, tool: call.tool, result: ["type": "text", "text": text])
        default:
            break
        }
    }

    func request(id: String, tool: String, summary: String, inputJSON: String) -> [Effect] {
        lock.lock()
        defer { lock.unlock() }
        let request = (id, tool, summary, inputJSON)
        let effect = decide(request)
        guard case .ask = effect, readOnlyTools == nil,
              AgentActionPolicy.integrationTool(tool) != nil else { return [effect] }
        waiting.append(request)
        return waiting.count == 1 ? [.send(Self.statusRequest)] : []
    }

    /// Nil when the line is not the answer to `statusRequest`.
    func receive(controlResponse line: String) -> [Effect]? {
        guard line.contains("control_response"),
              let list = ClaudeIntegrationsReader.parse(controlResponse: line) else { return nil }
        return settle(Set(list.flatMap(\.readOnlyTools)))
    }

    func statusTimedOut() -> [Effect] { settle([]) }

    private func settle(_ tools: Set<String>) -> [Effect] {
        lock.lock()
        defer { lock.unlock() }
        guard readOnlyTools == nil else { return [] }
        readOnlyTools = tools
        let requests = waiting
        waiting = []
        return requests.map(decide)
    }

    private func decide(_ request: Request) -> Effect {
        let input = (try? JSONSerialization.jsonObject(with: Data(request.inputJSON.utf8))) as? [String: Any] ?? [:]
        switch AgentActionPolicy.claude(tool: request.tool, input: input, workspace: workspace,
                                        readOnlyTools: readOnlyTools ?? []) {
        case .allow:
            return .send(ControlProtocol.controlResponse(requestId: request.id, decision: .allow(inputJSON: request.inputJSON)))
        case .refuse(let reason):
            return .send(ControlProtocol.controlResponse(requestId: request.id, decision: .deny(message: reason)))
        case .ask:
            let integration = AgentActionPolicy.integrationTool(request.tool)
            let summary = integration.map { names.target(server: $0.server, tool: $0.tool, input: input) }
                ?? input["description"] as? String ?? ""
            return .ask(.permissionRequest(id: request.id, toolName: request.tool, summary: summary, inputJSON: request.inputJSON))
        }
    }
}
