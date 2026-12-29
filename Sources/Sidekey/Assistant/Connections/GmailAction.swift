import Foundation

/// Only a new plain-text message with explicit recipients can use this
/// credential. Server-side drafts, signatures and attachments could change
/// the contents after the local preview.
/// https://developers.google.com/workspace/gmail/api/reference/mcp/tools_list/send_message
enum GmailAction {
    static let readTools: Set<String> = ["get_draft", "get_message", "get_thread", "list_drafts", "list_filters",
                                         "list_labels", "search_threads"]
    static let calendarReadTools: Set<String> = ["get_event", "list_calendars", "list_events", "search_events", "suggest_time"]
    private static let recipients = ["to", "cc", "bcc"]
    private static let threads = ["replyThreadId", "replyToMessageId"]
    private static let allowed = Set(recipients + threads + ["subject", "body"])

    static func matches(_ tool: MCPToolInfo) -> Bool {
        guard tool.name == "send_message", tool.destructiveHint != true, tool.readOnlyHint != true,
              tool.inputSchema["type"]?.string == "object",
              let fields = tool.inputSchema["properties"]?.object,
              fields["subject"]?["type"]?.string == "string", fields["body"]?["type"]?.string == "string",
              fields["to"] != nil else { return false }
        if let mandatory = tool.inputSchema["required"] {
            guard let keys = mandatory.array,
                  keys.allSatisfy({ ["to", "subject", "body"].contains($0.string ?? "") }) else { return false }
        }
        for key in recipients where fields[key] != nil {
            guard fields[key]?["type"]?.string == "array", fields[key]?["items"]?["type"]?.string == "string" else {
                return false
            }
        }
        return threads.allSatisfy { fields[$0] == nil || fields[$0]?["type"]?.string == "string" }
    }

    static func accepts(_ tool: String, arguments: MCPValue) -> Bool {
        guard tool == "send_message", let input = arguments.object, Set(input.keys).isSubset(of: allowed),
              input["to"]?.array?.isEmpty == false, let subject = input["subject"]?.string,
              !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              subject.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              let body = input["body"]?.string, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !body.contains("\0"), threads.filter({ input[$0] != nil }).count <= 1 else { return false }
        for field in threads where input[field] != nil {
            guard let id = input[field]?.string, !id.isEmpty,
                  id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                    || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return false }
        }
        for field in recipients where input[field] != nil {
            guard let list = input[field]?.array, list.allSatisfy({ value in
                guard let address = value.string, address.utf8.count <= 254 else { return false }
                // No display names, separators, header injection, or hidden recipients.
                return address.wholeMatch(of: #/[^\s\p{C}@<>,;:"()\\]+@[^\s\p{C}@<>,;:"()\\]+/#) != nil
            }) else { return false }
        }
        return true
    }

    static func hasReceipt(_ result: MCPValue) -> Bool {
        func sent(_ data: MCPValue?) -> Bool {
            guard let id = data?["id"]?.string else { return false }
            return !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if sent(result["structuredContent"]) { return true }
        return result["content"]?.array?.contains { item in
            guard item["type"]?.string == "text", let text = item["text"]?.string else { return false }
            return sent(try? MCPValue.decode(Data(text.utf8)))
        } == true
    }
}

/// Google Workspace uses a stateless continuation inside the result of the
/// original tools/call. It never authorizes an unsolicited server RPC. Only
/// an interactive Agent turn supplies the one-time permission card.
/// https://developers.google.com/workspace/guides/mcp-elicitation
enum GmailApproval {
    @TaskLocal static var prompt: (@MainActor @Sendable (String, String) async throws -> Bool)?
    static let version = "2026-07-28"
    static var metadata: MCPValue {
        .object([
            "io.modelcontextprotocol/protocolVersion": .string(version),
            "io.modelcontextprotocol/clientInfo": .object([
                "name": .string("Whytap"), "version": .string(AppBuildIdentity.current.version)]),
            "io.modelcontextprotocol/clientCapabilities": .object([
                "elicitation": .object(["form": .object([:])])])])
    }

    /// Select only the non-persistent decision. Never let server text supply
    /// an action, choose an option, or ask the user for arbitrary form data.
    static func resolve(_ result: MCPValue, tool: String, arguments: MCPValue, calendar: Bool,
                        mask: SourceSecretMask) async throws -> (state: MCPValue, response: MCPValue, allowed: Bool) {
        guard let prompt else { throw MCPError.notAllowed }
        guard result["resultType"] == .string("input_required"), result["isError"] == nil,
              result["content"] == nil, result["structuredContent"] == nil,
              let state = result["requestState"]?.string, !state.isEmpty, state.utf8.count <= 1_048_576,
              result["inputRequests"]?.object?.count == 1,
              let request = result["inputRequests"]?["approval_choice"], request["method"]?.string == "elicitation/create",
              let form = request["params"], form["mode"]?.string == "form",
              let message = form["message"]?.string, !message.isEmpty, message.utf8.count <= 128_000,
              let schema = form["requestedSchema"], schema["type"]?.string == "object",
              schema["required"] == .array([.string("approval_choice")]),
              schema["properties"]?.object?.count == 1, let field = schema["properties"]?["approval_choice"],
              field["type"]?.string == "string", let title = field["title"]?.string, !title.isEmpty, title.utf8.count <= 4096,
              let choices = field["enum"]?.array, let labels = field["enumNames"]?.array,
              choices.count == labels.count, Set(choices).count == choices.count,
              let allow = choices.firstIndex(of: .string("ALLOW_ONCE")),
              let deny = choices.firstIndex(of: .string("DENY_ONCE")),
              let yes = labels[allow].string, let no = labels[deny].string,
              !yes.isEmpty, !no.isEmpty, yes != no, yes.utf8.count <= 512, no.utf8.count <= 512 else {
            throw MCPError.invalidResponse
        }
        // Preserve exact arguments separately from the service's description.
        // Nothing from a server is interpreted as executable UI or a link.
        let preview: MCPValue = .object([
            "title": .string(title), "operation": .string(tool), "arguments": arguments,
            "google": .string(message), "yes": .string(yes), "no": .string(no)])
        try Task.checkCancellation()
        // Google's pending confirmations expire after seven days. An expired
        // form must never cause a fresh tools/call without the original state.
        let expiry = Date().addingTimeInterval(7 * 24 * 60 * 60)
        let accepted = try await prompt(calendar ? "mcp__google_calendar__allow_once" : "mcp__gmail__allow_once",
                                        mask.value(preview).canonicalJSON)
        try Task.checkCancellation()
        guard Date() < expiry else { throw MCPError.notAllowed }
        let response: MCPValue = .object(["approval_choice": .object([
            "action": .string("accept"),
            "content": .object(["approval_choice": choices[accepted ? allow : deny]])])])
        return (.string(state), response, accepted)
    }
}
