import Foundation
import WhytapCaseKit

/// A coding client can prepare a connection, never approve or test it.
/// The review sheet and the subsequent registration use the very same draft.
/// WHY: .project-docs/decisions/2026-12-23-agent-connectors.md
struct AgentConnectorProposal: Identifiable {
    let id = UUID().uuidString
    let draft: SourceDraft
    var name: String { draft.name }

    func matches(_ other: Self) -> Bool {
        name == other.name && draft.transport == other.draft.transport
            && draft.environment == other.draft.environment && draft.headers == other.draft.headers
    }

    var preview: String {
        var lines: [String]
        switch SourceCredentialPolicy.redacted(draft.transport) {
        case .stdio(let command, let arguments, _):
            // Quote each argument separately, including spaces and escapes.
            lines = ["Command: \(command.debugDescription)"]
            lines += arguments.enumerated().map { "Argument \($0.offset + 1): \($0.element.debugDescription)" }
        case .http(let url): lines = ["Address: \(url)"]
        case .folder(let path): lines = ["Folder: \(path)"]
        }
        if !draft.environment.isEmpty { lines.append("Environment: " + draft.environment.map(\.name).joined(separator: ", ")) }
        if !draft.headers.isEmpty { lines.append("Headers: " + draft.headers.map(\.name).joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }

    /// Validate without resolving a command, reading a folder, contacting a
    /// service or looking up keys. Reject control and bidirectional overrides
    /// so the review shows the actual operation, including its arguments.
    init?(_ request: AppControlRequest) {
        let fields = request.arguments
        guard request.operation == "connector_propose", request.connectorArgumentError == nil,
              let name = fields["name"]?.string, name.count <= 100, Self.safeText(name) else { return nil }
        func strings(_ key: String) -> [String] {
            fields[key]?.array?.compactMap(\.string) ?? []
        }
        func secrets(_ names: [String], headers: Bool) -> [SourceValue]? {
            var seen = Set<String>()
            for name in names {
                guard name.count <= 128, !name.isEmpty,
                      name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || (headers && $0 == "-")) }),
                      !SourceCredentialPolicy.isSecretLooking(name),
                      seen.insert(headers ? name.lowercased() : name).inserted else { return nil }
            }
            return names.map { SourceValue(name: $0, secret: true, value: nil) }
        }
        let candidate: SourceDraft
        if let command = fields["command"]?.string {
            let args = strings("args")
            guard Self.safeText(command), command.hasPrefix("/") || !command.contains("/"),
                  args.allSatisfy(Self.safeText),
                  let env = secrets(strings("secretEnv"), headers: false) else { return nil }
            candidate = SourceDraft(name: name, kind: .custom,
                                    transport: .stdio(command: command, arguments: args, directory: nil),
                                    environment: env)
        } else if let url = fields["url"]?.string {
            guard Self.safeText(url), let headers = secrets(strings("secretHeaders"), headers: true) else { return nil }
            candidate = SourceDraft(name: name, kind: .custom, transport: .http(url: url), headers: headers)
        } else if let path = fields["folder"]?.string, path.hasPrefix("/"), Self.safeText(path) {
            candidate = SourceDraft(name: name, kind: .folder, transport: .folder(path: path))
        } else { return nil }
        guard candidate.credentialProblem == nil else { return nil }
        draft = candidate
    }

    private static func safeText(_ value: String) -> Bool {
        SourceCredentialPolicy.isPlainValueAcceptable(value)
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            && !SourceCredentialPolicy.isSecretLooking(value)
    }
}

extension SourcesController {
    /// Keep diagnostic detail (including paths, arguments, URLs, credentials
    /// and server responses) in Settings. The plugin gets status codes only.
    func handleConnectorRequest(_ request: AppControlRequest) -> AppControlResponse {
        guard isEnabled else { return .failure("unavailable", "Agent connectors are unavailable.") }
        if let failure = request.connectorArgumentError { return failure }
        switch request.operation {
        case "connector_propose":
            guard let proposal = AgentConnectorProposal(request) else {
                return .failure("invalid_arguments", "Use a plain name, an executable or absolute path, an MCP address or an absolute folder. Pass only secret names. Enter values in Whytap.")
            }
            // A CLI client may retry after a timeout. No existing connection
            // or previously submitted request is revealed by this response.
            guard proposals.count < 16 || proposals.contains(where: { $0.matches(proposal) }) else {
                return .failure("busy", "Review pending connectors in Settings → Features → Agent → Connectors first.")
            }
            enqueueProposal(proposal)
            return .success(.object([
                "status": .string("pending_review"),
                "next": .string("Review in Settings → Features → Agent → Connectors before quitting Whytap. Enter any required values there. Connect grants read access. Nothing has connected yet.")
            ]))
        case "connectors_list":
            loadIfNeeded()
            guard hasLoadedManifest else { return .failure("unavailable", "Couldn’t load the connector list.") }
            let registered: [AppControlValue] = sources.map { record in
                .object(["name": .string(record.name), "enabled": .bool(record.enabled),
                         "status": .string(statuses[record.id]?.code ?? "not_checked"),
                         "access": .string(record.access.rawValue),
                         "approvedReadTools": .int(record.readTools.count)])
            }
            let pending: [AppControlValue] = proposals.map {
                .object(["name": .string($0.name), "status": .string("pending_review")])
            }
            return .success(.object(["connectors": .array(registered + pending)]))
        default:
            return .failure("unknown_operation", "Unknown connector operation.")
        }
    }
}
