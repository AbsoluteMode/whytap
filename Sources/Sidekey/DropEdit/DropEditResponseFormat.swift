import Foundation

/// Custom servers can enforce an object schema on Edit's one repair request.
/// Keep the ordinary tuple contract for the local validator and servers that
/// ignore response_format. The transport never retries an unsupported schema.
struct DropEditResponseFormat: Encodable {
    private static let actions = ["edit", "append", "both", "none", "wait"]
    private let type = "json_schema"
    private let json_schema = Contract()

    init?(endpoint: OpenAICompatibleLLMEndpoint) {
        guard DropEditRepair.active, endpoint.textAPI == .chatCompletions, !endpoint.sendsOpenRouterHeaders,
              let context = AIUsageTaskScope.context, context.feature == .dropEdit,
              case .server? = context.account else { return nil }
    }

    private struct Contract: Encodable {
        let name = "drop_edit"
        let strict = true
        let schema = Schema()
    }

    private struct Schema: Encodable {
        let type = "object"
        let properties = Properties()
        let required = ["action", "edits", "addition"]
        let additionalProperties = false
    }

    private struct Properties: Encodable {
        let action = ["enum": DropEditResponseFormat.actions]
        let edits = Edits()
        let addition = ["type": "string"]
    }

    private struct Edits: Encodable {
        let type = "array"
        let items = Pair()

        struct Pair: Encodable {
            let type = "array"
            let items = ["type": "string"]
            let minItems = 2
            let maxItems = 2
        }
    }

    func tuple(from content: String) -> String {
        guard content.utf8.count <= 256_000, content.first(where: { !$0.isWhitespace }) == "{",
              let object = try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any],
              object.count == 3, let action = object["action"] as? String, Self.actions.contains(action),
              let edits = object["edits"] as? [[String]], edits.allSatisfy({ $0.count == 2 }),
              let addition = object["addition"] as? String, Self.hasThreeKeys(content),
              let data = try? JSONSerialization.data(withJSONObject: [action, edits, addition] as [Any],
                                                     options: .withoutEscapingSlashes) else { return content }
        return String(decoding: data, as: UTF8.self)
    }

    /// Foundation collapses duplicate keys, including Unicode-escaped aliases.
    /// With these three known fields and no nested objects, every extra colon
    /// outside a JSON string is an additional key in the original reply.
    private static func hasThreeKeys(_ text: String) -> Bool {
        var count = 0
        var quoted = false
        var escaped = false
        for byte in text.utf8 {
            if escaped { escaped = false }
            else if byte == UInt8(ascii: "\"") { quoted.toggle() }
            else if quoted && byte == UInt8(ascii: "\\") { escaped = true }
            else if !quoted && byte == UInt8(ascii: ":") { count += 1 }
        }
        return count == 3
    }
}
