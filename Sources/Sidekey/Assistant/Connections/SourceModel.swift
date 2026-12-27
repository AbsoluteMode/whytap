import Foundation

/// What a tool may be used for. Assigned in app code; the model never decides
/// on its own whether it may call something.
/// WHY: .project-docs/decisions/2026-11-26-agent-sources.md
enum SourceToolClass: String, Codable, CaseIterable, Sendable {
    /// Only retrieves information. The Agent may call it when you ask.
    case read
    /// Changes something on this Mac (Whytap To-do). Reserved for built-ins.
    case localWrite
    /// Creates, changes, sends or triggers something outside this Mac.
    case outward
    /// Deletes or irreversibly changes data.
    case destructive

    var label: String {
        switch self {
        case .read: return "Read"
        case .localWrite: return "Local change"
        case .outward: return "Changes things"
        case .destructive: return "Destructive"
        }
    }
}

/// Where a tool's class came from. Older manifests can contain manual overrides.
enum SourceClassOrigin: String, Codable, Sendable {
    case preset, serverHint, model, nameRule, unknown, user
}

struct SourceToolDecision: Codable, Equatable, Sendable {
    var toolClass: SourceToolClass
    var origin: SourceClassOrigin
    /// `MCPToolInfo.pinHash` when the class was approved.
    var pinHash: String
    /// Kept for older Whytap builds. Current access belongs to the connector.
    var needsReview = false
}

/// A value the server needs: an environment variable, a header or a
/// command-line argument. Secret values live only in Keychain.
struct SourceValue: Codable, Equatable, Sendable {
    var name: String
    var secret: Bool
    /// Plain (non-secret) values only.
    var value: String?
}

enum SourceTransport: Codable, Equatable, Sendable {
    /// Arguments never hold a secret (`SourceCredentialPolicy`); `directory`
    /// is the working folder the other app used (a project), else home.
    case stdio(command: String, arguments: [String], directory: String?)
    case http(url: String)
    /// A folder on this Mac, searched by Whytap itself (no MCP).
    case folder(path: String)
}

enum SourceKind: String, Codable, Sendable {
    case github, jira, imported, custom, folder
}

// WHY: .project-docs/decisions/2026-12-23-agent-connectors.md
enum SourceAccess: String, Codable, CaseIterable, Sendable {
    case off
    case readOnly = "read_only"
    case askBeforeSending = "ask_before_sending"
}

/// Only these explicit message contracts can extend a read-only connector.
/// Never infer sending rights from a server's display name or a model decision.
enum ConnectorAction: String, Sendable {
    case message = "send_message"
    case file = "send_file"
    case download = "download_media"

    init?(name: String) { self.init(rawValue: name) }

    private var required: Set<String> {
        switch self {
        case .message: return ["chat", "text"]
        case .file: return ["chat", "path"]
        case .download: return ["chat", "message_id"]
        }
    }

    private var allowed: Set<String> {
        switch self {
        case .message: return required.union(["reply_to"])
        case .file: return required.union(["caption"])
        case .download: return required
        }
    }

    func matches(_ tool: MCPToolInfo) -> Bool {
        guard tool.name == rawValue, tool.destructiveHint != true,
              tool.inputSchema["type"]?.string == "object",
              let properties = tool.inputSchema["properties"]?.object,
              Set(properties.keys).isSubset(of: allowed),
              let mandatory = tool.inputSchema["required"]?.array,
              Set(mandatory.compactMap(\.string)) == required else { return false }
        return required.allSatisfy {
            properties[$0]?["type"]?.string == ($0 == "message_id" ? "integer" : "string")
        }
    }

    /// Every supplied field must be part of the operation the user sees.
    func accepts(_ value: MCPValue) -> Bool {
        guard let fields = value.object, Set(fields.keys).isSubset(of: allowed),
              let chat = fields["chat"]?.string, !chat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !chat.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        switch self {
        case .message:
            guard let text = fields["text"]?.string, !text.isEmpty else { return false }
            return fields["reply_to"] == nil || fields["reply_to"] == .null || (fields["reply_to"]?.int ?? 0) > 0
        case .file:
            guard let path = fields["path"]?.string, path.hasPrefix("/"),
                  !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
            return fields["caption"] == nil || fields["caption"] == .null || fields["caption"]?.string != nil
        case .download: return (fields["message_id"]?.int ?? 0) > 0
        }
    }
}

/// A call that proves the source answers. Arguments are a JSON object.
struct SourceProofCall: Codable, Equatable, Sendable {
    var tool: String
    var arguments: MCPValue
}

/// One connected source. Secret values are not here: only their names.
struct SourceRecord: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var kind: SourceKind
    var importedFrom: String?
    var transport: SourceTransport
    var environment: [SourceValue] = []
    var headers: [SourceValue] = []
    var enabled = true
    /// Older enabled connectors already have the user's Connect decision.
    /// They get reading only. Sending always requires an explicit selection.
    private(set) var askBeforeSending: Bool?
    var tools: [MCPToolInfo] = []
    var decisions: [String: SourceToolDecision] = [:]
    var proof: SourceProofCall?
    /// The tools list was never fetched successfully.
    var neverConnected = true
    /// A folder source's selected folder: its real path and identity.
    var folder: FolderIdentity?
    var addedAt = Date()
    /// Only browser-authorized presets set this field. An imported
    /// server cannot opt into a service's permissions by using its name.
    var service: ConnectorService?

    /// Keychain account for one of this source's secret values.
    static func keychainAccount(source id: String, name: String) -> String { "integration.\(id).\(name)" }

    var secretNames: [String] {
        environment.filter(\.secret).map(\.name) + headers.filter(\.secret).map { "header." + $0.name }
    }

    var supportsSending: Bool {
        if let service { return tools.contains(where: service.matchesAction) }
        return (kind == .custom || kind == .imported) && tools.contains {
            ConnectorAction.message.matches($0) || ConnectorAction.file.matches($0)
        }
    }

    var access: SourceAccess {
        get {
            guard enabled else { return .off }
            return askBeforeSending == true && supportsSending ? .askBeforeSending : .readOnly
        }
        set {
            enabled = newValue != .off
            askBeforeSending = newValue == .askBeforeSending && supportsSending ? true : nil
        }
    }

    /// A legacy manual classification cannot move a send or download into
    /// the automatic read path. Proof calls use only this list.
    var readTools: [MCPToolInfo] {
        guard enabled else { return [] }
        return tools.filter { tool in
            if let service {
                return service.canRead(tool) && decisions[tool.name]?.toolClass == .read
                    && decisions[tool.name]?.pinHash == tool.pinHash
            }
            guard ConnectorAction(name: tool.name) == nil,
                  let decision = decisions[tool.name], decision.toolClass == .read,
                  decision.pinHash == tool.pinHash else { return false }
            return SourceToolClassifier.classify(tool, preset: nil, model: .read).0 == .read
        }
    }

    var downloadTools: [MCPToolInfo] {
        guard service == nil, access == .askBeforeSending else { return [] }
        return tools.filter { ConnectorAction.download.matches($0) }
    }

    var sendTools: [MCPToolInfo] {
        guard access == .askBeforeSending else { return [] }
        if let service { return tools.filter(service.matchesAction) }
        return tools.filter { ConnectorAction.message.matches($0) || ConnectorAction.file.matches($0) }
    }

    var queryTools: [MCPToolInfo] { readTools + downloadTools }

    var summary: String { SourceCredentialPolicy.display(transport) }
}

/// What Settings shows for a source right now.
enum SourceStatus: Equatable, Sendable {
    case off
    case notChecked
    case connecting
    case connected(String)
    case ready(String)
    case warning(String)
    case failed(String)
    case needsValue([String])

    /// Only these stable codes cross the broker. The local text can include
    /// diagnostic details, names from a proof call or missing key names.
    var code: String {
        switch self {
        case .off: return "off"
        case .notChecked: return "not_checked"
        case .connecting: return "checking"
        case .connected: return "connected"
        case .ready: return "ready"
        case .warning: return "no_read_access"
        case .failed: return "failed"
        case .needsValue: return "needs_value"
        }
    }

    var text: String {
        switch self {
        case .off: return "Off"
        case .notChecked: return "Checks on first use"
        case .connecting: return "Connecting…"
        case .connected(let text), .ready(let text), .warning(let text), .failed(let text): return text
        case .needsValue(let names): return "Needs a value for " + names.joined(separator: ", ")
        }
    }
}
