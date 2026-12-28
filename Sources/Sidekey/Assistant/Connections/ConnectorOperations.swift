import Foundation

/// New server tools are unavailable until their effect has been reviewed.
/// WHY: .project-docs/decisions/2026-12-27-personal-connectors.md
extension ConnectorService {
    private var reads: Set<String> {
        switch self {
        case .gmail: return GmailAction.readTools
        case .googleCalendar: return GmailAction.calendarReadTools
        case .slack: return ["list_conversations", "get_history", "get_replies", "get_user", "search_messages"]
        case .linear:
            return ["list_issues", "get_issue", "list_comments", "get_project", "list_projects",
                    "list_teams", "get_team", "list_users", "get_user", "list_issue_statuses", "list_issue_labels",
                    "list_cycles", "list_documents", "get_document", "search_documentation"]
        case .jira:
            return ["getAccessibleAtlassianResources", "atlassianUserInfo", "getJiraIssue", "searchJiraIssuesUsingJql",
                    "getVisibleJiraProjects", "getJiraProjectIssueTypesMetadata", "getJiraIssueTypeMetaWithFields",
                    "lookupJiraAccountId", "getTransitionsForJiraIssue", "getJiraIssueRemoteIssueLinks"]
        case .notion:
            return ["notion-search", "notion-fetch", "notion-get-comments", "notion-get-teams", "notion-get-users",
                    "notion-get-user", "notion-get-self", "notion-query-database-view", "notion-query-data-sources"]
        case .github, .telegram: return []
        }
    }

    func canRead(_ tool: MCPToolInfo) -> Bool {
        reads.contains(tool.name) && tool.destructiveHint != true && tool.readOnlyHint != false
    }

    func actionSignature(_ tool: String) -> String? {
        switch (self, tool) {
        case (.gmail, "send_message"):
            return "send_message(to*: email[], subject*: string, body*: plain text, cc?: email[], bcc?: email[], replyThreadId? OR replyToMessageId?: string)"
        case (.slack, "slack_post_message"):
            return "slack_post_message(channel*: existing C/G/D conversation ID, text*: plain text)"
        case (.linear, "save_issue"), (.linear, "create_issue"):
            return "\(tool)(team*: string, title*: string, description?, project?, assignee?, priority?: 0–4, dueDate?: YYYY-MM-DD). Create only, omit id."
        case (.jira, "createJiraIssue"):
            return "createJiraIssue(cloudId*: string, projectKey*: string, issueTypeName*: string, summary*: string, description?, assignee_account_id?)"
        case (.notion, "notion-create-pages"):
            return #"notion-create-pages(parent*: {"page_id":ID} or {"data_source_id":ID}, pages*: [{"properties":{"title":"…"},"content":"…"}]). One page, use the database title property name in a data source."#
        default: return nil
        }
    }

    func matchesAction(_ tool: MCPToolInfo) -> Bool {
        guard actionSignature(tool.name) != nil, tool.readOnlyHint != true,
              tool.inputSchema["type"]?.string == "object",
              let fields = tool.inputSchema["properties"]?.object else { return false }
        if self == .gmail { return GmailAction.matches(tool) }
        // Linear's save_issue also updates by ID. Only creation fields can
        // reach it, whether or not the combined tool carries a write hint.
        guard tool.destructiveHint != true || (self == .linear && tool.name == "save_issue") else { return false }
        let needed: Set<String>
        switch self {
        case .slack: needed = ["channel", "text"]
        case .linear: needed = ["team", "title"]
        case .jira: needed = ["cloudId", "projectKey", "issueTypeName", "summary"]
        case .notion: needed = ["parent", "pages"]
        default: return false
        }
        guard needed.isSubset(of: fields.keys) else { return false }
        if let required = tool.inputSchema["required"] {
            guard let items = required.array, items.allSatisfy({ needed.contains($0.string ?? "") }) else { return false }
        }
        return true
    }

    func acceptsAction(_ tool: String, arguments: MCPValue) -> Bool {
        guard actionSignature(tool) != nil, let values = arguments.object else { return false }
        func text(_ value: MCPValue?, multiline: Bool = false) -> Bool {
            guard let string = value?.string, !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            let disallowed = multiline ? CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\n\r\t")) : .controlCharacters
            return string.rangeOfCharacter(from: disallowed) == nil
        }
        func strings(required: Set<String>, optional: Set<String>) -> Bool {
            required.isSubset(of: values.keys) && Set(values.keys).isSubset(of: required.union(optional))
                && values.allSatisfy { key, value in
                    if key == "priority" { return (0...4).contains(value.int ?? -1) }
                    return text(value, multiline: key == "description" || key == "text")
                }
        }
        switch self {
        case .gmail: return GmailAction.accepts(tool, arguments: arguments)
        case .slack:
            return strings(required: ["channel", "text"], optional: [])
                && values["channel"]?.string?.wholeMatch(of: #/[CGD][A-Z0-9]{1,31}/#) != nil
                && (values["text"]?.string?.unicodeScalars.count ?? 0) <= 40_000
        case .linear:
            return strings(required: ["team", "title"], optional: ["description", "project", "assignee", "priority", "dueDate"])
        case .jira:
            return strings(required: ["cloudId", "projectKey", "issueTypeName", "summary"],
                           optional: ["description", "assignee_account_id"])
        case .notion:
            guard values.count == 2, let parent = values["parent"]?.object, parent.count == 1,
                  let (field, id) = parent.first, ["page_id", "data_source_id"].contains(field), text(id),
                  let pages = values["pages"]?.array, pages.count == 1, let page = pages.first?.object,
                  Set(page.keys).isSubset(of: ["properties", "content"]),
                  let properties = page["properties"]?.object, properties.count == 1,
                  let (key, title) = properties.first, text(.string(key)),
                  field == "data_source_id" || key == "title",
                  text(title) else { return false }
            return page["content"] == nil || text(page["content"], multiline: true)
        case .telegram, .googleCalendar, .github: return false
        }
    }
}

extension ConnectorService {
    /// A transport success alone doesn't establish that a work item
    /// exists. Do not suggest an automatic retry when evidence is missing.
    func hasCreationReceipt(_ payload: MCPValue) -> Bool {
        guard self == .linear || self == .jira || self == .notion else { return true }
        func success(_ value: MCPValue) -> Bool {
            guard value["error"] == nil, value["errors"] == nil, value["success"]?.bool != false,
                  value["ok"]?.bool != false, value["isError"]?.bool != true else { return false }
            if let status = value["status"] {
                // Linear also returns the workflow status of the new issue.
                if self == .linear, value["identifier"]?.string != nil,
                   let status = status.string?.lowercased() {
                    return !["error", "failure", "failed", "denied", "rejected", "not_created"].contains(status)
                }
                return ["created", "success", "ok", "completed"].contains(status.string?.lowercased() ?? "")
                    || (200...299).contains(status.int ?? 0)
            }
            return true
        }
        func created(_ response: MCPValue) -> Bool {
            guard success(response) else { return false }
            let item = response["pages"]?.array?.first ?? response["issue"] ?? response.array?.first ?? response
            guard success(item) else { return false }
            switch self {
            case .jira, .linear:
                let field = self == .jira ? "key" : "identifier"
                return item[field]?.string?.wholeMatch(of: #/[A-Za-z][A-Za-z0-9_]*-[0-9]+/#) != nil
            case .notion:
                guard let id = item["id"]?.string, UUID(uuidString: id) != nil else { return false }
                return item["object"]?.string == "page" || item["url"]?.string != nil || response["pages"] != nil
            default: return false
            }
        }

        guard success(payload) else { return false }
        if let structured = payload["structuredContent"] { return created(structured) }
        // Only a single, complete machine-readable receipt proves creation.
        // A URL in an error, referenced issue or quoted draft is insufficient.
        guard let content = payload["content"]?.array, content.count == 1,
              let body = content.first?["text"]?.string,
              let response = try? MCPValue.decode(Data(body.utf8)) else { return false }
        return created(response)
    }
}
