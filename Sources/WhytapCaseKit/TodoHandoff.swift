import Foundation

/// A task owns the model's report. Its optional HTML stays in the same
/// private archive as the text and never becomes a personal Dash snapshot.
public struct TodoHandoff: Codable, Equatable, Sendable {
    public let result: String
    public let check: [String]
    public let skip: [String]
    public let html: String?

    public init(result: String, check: [String] = [], skip: [String] = [], html: String? = nil) {
        self.result = result
        self.check = check
        self.skip = skip
        self.html = html
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        result = try values.decode(String.self, forKey: .result)
        check = try values.decodeIfPresent([String].self, forKey: .check) ?? []
        skip = try values.decodeIfPresent([String].self, forKey: .skip) ?? []
        html = try values.decodeIfPresent(String.self, forKey: .html)
    }

    var isValid: Bool {
        !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && html?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true
    }

    static let invalid = PlannerTodoFile.Failure("invalid_arguments",
        "Provide a handoff with a nonempty result, optional check and skip arrays of strings and optional nonempty HTML. Use null to remove the report.")

    init(argument: AppControlValue) throws {
        guard let fields = argument.object, Set(fields.keys).isSubset(of: ["result", "check", "skip", "html"]),
              let result = fields["result"]?.string,
              fields["html"] == nil || fields["html"]?.string != nil else { throw Self.invalid }
        func strings(_ field: String) throws -> [String] {
            guard let value = fields[field] else { return [] }
            guard let items = value.array else { throw Self.invalid }
            return try items.map {
                guard let text = $0.string else { throw Self.invalid }
                return text
            }
        }
        self.init(result: result, check: try strings("check"), skip: try strings("skip"), html: fields["html"]?.string)
        guard isValid else { throw Self.invalid }
    }

    var value: AppControlValue {
        var fields: [String: AppControlValue] = [
            "result": .string(result),
            "check": .array(check.map(AppControlValue.string)),
            "skip": .array(skip.map(AppControlValue.string))
        ]
        if let html { fields["html"] = .string(html) }
        return .object(fields)
    }
}
