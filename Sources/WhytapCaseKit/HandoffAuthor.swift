import Foundation

/// A session or private inbox that receives feedback for this file version.
public struct HandoffAuthor: Codable, Equatable, Sendable {
    public enum Provider: String, Codable, Sendable { case codex, claude, inbox }

    public let provider: Provider
    public let sessionID: UUID
    public let name: String?

    public init(provider: Provider, sessionID: UUID, name: String? = nil) {
        self.provider = provider
        self.sessionID = sessionID
        self.name = name
    }

    // The archive and the helper accept the same closed address shape.
    // A keyed Codable container alone would silently ignore extra fields.
    public init(from decoder: Decoder) throws {
        try self.init(argument: AppControlValue(from: decoder))
    }

    public func encode(to encoder: Encoder) throws {
        try validateName()
        try value.encode(to: encoder)
    }

    init(argument: AppControlValue) throws {
        guard let fields = argument.object, Set(fields.keys).isSubset(of: ["provider", "sessionID", "name"]),
              let kind = fields["provider"]?.string, let provider = Provider(rawValue: kind),
              let raw = fields["sessionID"]?.string, raw.utf8.count == 36,
              let sessionID = UUID(uuidString: raw), raw.uppercased() == sessionID.uuidString,
              fields["name"] == nil || fields["name"]?.string != nil else {
            throw PlannerTodoFile.Failure("invalid_arguments",
                "Use provider (codex, claude or inbox) and sessionID (UUID) in handoff.author. Only inbox accepts an optional name.")
        }
        self.init(provider: provider, sessionID: sessionID, name: fields["name"]?.string)
        try validateName()
    }

    private func validateName() throws {
        guard let name else { return }
        // JSON Schema measures length in Unicode scalars. Control characters
        // include Unicode format controls such as bidi overrides and isolates.
        guard provider == .inbox, name.unicodeScalars.count <= 50,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              name.range(of: #"(?i)\b[a-z][a-z0-9+.-]*:\S|//\S|\b(?:[\p{L}\p{N}-]+\.)+[\p{L}]{2,}\b"#,
                         options: .regularExpression) == nil else {
            throw PlannerTodoFile.Failure("invalid_arguments",
                "Only inbox accepts a name. Use 1–50 characters on one line without control characters or URLs.")
        }
    }

    var value: AppControlValue {
        var fields: [String: AppControlValue] = ["provider": .string(provider.rawValue), "sessionID": .string(sessionID.uuidString)]
        if let name { fields["name"] = .string(name) }
        return .object(fields)
    }
}
