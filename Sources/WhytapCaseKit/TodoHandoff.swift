import Foundation

/// A task owns its document, whether it contains only HTML or also has a
/// structured report. Both forms stay in the private task archive.
public struct TodoHandoff: Codable, Equatable, Sendable {
    public let result: String
    public let check: [String]
    public let skip: [String]
    public let html: String?
    public let author: HandoffAuthor?

    public init(result: String = "", check: [String] = [], skip: [String] = [], html: String? = nil,
                author: HandoffAuthor? = nil) {
        self.result = result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : result
        self.check = check
        self.skip = skip
        self.html = html
        self.author = author
    }

    // Earlier builds reject the entire Planner archive if even one report
    // lacks a nonempty result. Keep the fallback in the archive only.
    // WHY: docs/decisions/2026-12-26-task-dash-links.md
    private enum CodingKeys: String, CodingKey { case result, check, skip, html, generatedResult, author }
    private static let fallback = "Interactive file"

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        let generated = html != nil && result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        try fields.encode(generated ? Self.fallback : result, forKey: .result)
        if generated { try fields.encode(true, forKey: .generatedResult) }
        try fields.encode(check, forKey: .check)
        try fields.encode(skip, forKey: .skip)
        try fields.encodeIfPresent(html, forKey: .html)
        try fields.encodeIfPresent(author, forKey: .author)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let saved = values.contains(.result) ? try values.decode(String.self, forKey: .result) : ""
        let generated = try values.decodeIfPresent(Bool.self, forKey: .generatedResult) == true
        result = generated && saved == Self.fallback ? "" : saved
        check = try values.decodeIfPresent([String].self, forKey: .check) ?? []
        skip = try values.decodeIfPresent([String].self, forKey: .skip) ?? []
        html = try values.decodeIfPresent(String.self, forKey: .html)
        author = values.contains(.author) ? try values.decode(HandoffAuthor.self, forKey: .author) : nil
    }

    var isValid: Bool {
        !(html ?? result).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static let invalid = PlannerTodoFile.Failure("invalid_arguments",
        "Provide nonempty html or a text result. Optional check and skip must be arrays of strings. Use null to remove the report.")

    init(argument: AppControlValue) throws {
        guard let fields = argument.object, Set(fields.keys).isSubset(of: ["result", "check", "skip", "html", "author"]),
              fields["result"] == nil || fields["result"]?.string != nil,
              fields["html"] == nil || fields["html"]?.string != nil else { throw Self.invalid }
        func strings(_ field: String) throws -> [String] {
            guard let value = fields[field] else { return [] }
            guard let items = value.array else { throw Self.invalid }
            return try items.map {
                guard let text = $0.string else { throw Self.invalid }
                return text
            }
        }
        self.init(result: fields["result"]?.string ?? "", check: try strings("check"),
                  skip: try strings("skip"), html: fields["html"]?.string,
                  author: try fields["author"].map(HandoffAuthor.init(argument:)))
        guard isValid else { throw Self.invalid }
    }

    var value: AppControlValue {
        var fields: [String: AppControlValue] = [
            "result": .string(result),
            "check": .array(check.map(AppControlValue.string)),
            "skip": .array(skip.map(AppControlValue.string))
        ]
        if let html { fields["html"] = .string(html) }
        if let author { fields["author"] = author.value }
        return .object(fields)
    }
}
