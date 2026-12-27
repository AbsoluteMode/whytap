import Foundation

// WHY: .project-docs/decisions/2026-12-23-agent-connectors.md
// Name lookup is local to this send and its pinned connector. Neither chat
// listings nor their previews are appended to the model conversation.
extension NativeAgentSources.Send {
    struct Destination {
        let arguments: MCPValue
        let preview: String
        var summary = ""
    }

    @MainActor func destination(in catalog: AgentSourceCatalog) async throws -> Destination {
        let original = Destination(arguments: arguments, preview: preview)
        guard target.service == nil, var fields = arguments.object,
              let raw = fields["chat"]?.string else { return original }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // A handle or explicit ID is already an address. Do not turn it
        // into a name search. Some connectors only expose the sending tool.
        guard !name.hasPrefix("@"), Int64(name) == nil,
              let lookup = catalog.tools.first(where: {
                  $0.sourceID == target.tool.sourceID && $0.tool == "list_chats"
              }) else { return original }
        let words = Self.words(name)
        guard let part = words.max(by: { $0.count < $1.count }) else { throw AgentActionIssue.chatMissing }
        let result: MCPToolResult
        do {
            result = try await catalog.call(lookup, .object(["query": .string(String(part)), "limit": .number(50)]))
        } catch {
            try Task.checkCancellation()
            throw AgentActionIssue.chatUnavailable
        }
        try Task.checkCancellation()
        let rows = try Self.chats(result)
        guard rows.count < 50 else { throw AgentActionIssue.chatAmbiguous }
        let matches = rows.filter { item in
            guard let title = item["name"]?.string else { return false }
            return Self.words(title) == words
        }
        guard let row = matches.first, let title = row["name"]?.string else { throw AgentActionIssue.chatMissing }
        guard matches.count == 1 else { throw AgentActionIssue.chatAmbiguous }
        guard let id = row["id"]?.int ?? row["id"]?.string.flatMap(Int.init),
              id != 0, (-9_007_199_254_740_991...9_007_199_254_740_991).contains(id),
              title.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw AgentActionIssue.chatUnavailable
        }
        // Show and send the same ID. Never carry over tool-supplied text,
        // filenames, reply targets or any other arguments from the listing.
        fields["chat"] = .string(String(id))
        let args = MCPValue.object(fields)
        fields["connector"] = .string(target.tool.sourceName)
        return Destination(arguments: args, preview: MCPValue.object(fields).canonicalJSON,
                           summary: title + "\nID " + String(id))
    }

    private static func words(_ text: String) -> [Substring] {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
            .split { $0.isWhitespace || "-‐‑–—".contains($0) }
    }

    private static func chats(_ result: MCPToolResult) throws -> [MCPValue] {
        guard !result.isError, !result.shortened else { throw AgentActionIssue.chatUnavailable }
        let rows: [MCPValue]
        if let root = try? MCPValue.decode(Data(result.text.utf8)) {
            if let array = root.array ?? root["result"]?.array { rows = array }
            else { rows = [root] }
        } else {
            // FastMCP returns a separate, possibly pretty-printed JSON
            // document per chat. Only the newline between objects is a
            // separator. A newline inside a JSON string is always escaped.
            let joined = result.text.replacingOccurrences(of: #"\}[ \t\r]*\n\s*\{"#, with: "},{", options: .regularExpression)
            guard let array = (try? MCPValue.decode(Data("[\(joined)]".utf8)))?.array else {
                throw AgentActionIssue.chatUnavailable
            }
            rows = array
        }
        guard rows.allSatisfy({ $0["name"]?.string != nil && $0["id"] != nil }) else {
            throw AgentActionIssue.chatUnavailable
        }
        return rows
    }
}
