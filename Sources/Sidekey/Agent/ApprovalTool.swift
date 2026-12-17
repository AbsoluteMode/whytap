import Foundation

/// Resolve identity from the registered server and tool, never from a
/// recipient, URL, title or other untrusted argument.
struct ApprovalTool: Equatable {
    let service: String
    let action: String
    let symbol: String
    let asset: String?
    let isMessage: Bool

    private static let names = [
        "google calendar": "Google Calendar", "google drive": "Google Drive",
        "google contacts": "Google Contacts", "chatgpt space": "ChatGPT Space",
        "git hub": "GitHub", "github": "GitHub", "gmail": "Gmail", "telegram": "Telegram",
        "atlassian": "Atlassian", "jira": "Jira", "confluence": "Confluence",
        "linear": "Linear", "notion": "Notion", "slack": "Slack", "sites": "Sites",
        "whytap": "Whytap", "outlook": "Outlook", "tldraw": "tldraw", "post room": "Post Room"
    ]
    private static let actions: Set<String> = [
        "add", "append", "archive", "assign", "change", "comment", "create", "delete", "deploy",
        "edit", "forward", "grant", "invite", "merge", "move", "post", "publish", "remove",
        "rename", "replace", "reply", "revoke", "run", "save", "send", "set", "share", "update", "upload"
    ]

    init?(name: String) {
        guard let (server, tool) = AgentActionPolicy.integrationTool(name) else { return nil }
        var host = server
        for prefix in ["claude_ai_", "claude.ai ", "plugin_", "plugin:"] where host.hasPrefix(prefix) {
            host.removeFirst(prefix.count)
        }
        var provider = SourceToolClassifier.words(host.replacingOccurrences(of: ":", with: "_"))
        var words = SourceToolClassifier.words(tool)
        if server == "codex_apps" {
            // The namespace is shared by many apps. Prefer a registered
            // multi-word namespace. Keep all words if the split is unknown.
            let prefix = Self.names.keys.map { $0.components(separatedBy: " ") }
                .filter { words.starts(with: $0) && words.count > $0.count }
                .max { $0.count < $1.count }
            let count = prefix?.count ?? words.firstIndex(where: Self.actions.contains) ?? 0
            provider = Array(words.prefix(count))
            words.removeFirst(count)
        } else if server.hasPrefix("plugin"), provider.count.isMultiple(of: 2),
                  provider.prefix(provider.count / 2).elementsEqual(provider.suffix(provider.count / 2)) {
            provider = Array(provider.prefix(provider.count / 2))
        }
        let key = provider.joined(separator: " ")
        if !provider.isEmpty, words.count > provider.count, words.starts(with: provider) {
            words.removeFirst(provider.count)
        }
        if key == "atlassian" {
            let operations = [
                "createjiraissue": "create jira issue", "editjiraissue": "edit jira issue",
                "transitionjiraissue": "transition jira issue", "addoreditjiraissuecomment": "add or edit jira comment",
                "createconfluencecontent": "create confluence content", "updateconfluencecontent": "update confluence content",
                "executedestructive": "execute destructive action", "executewrite": "execute write"
            ]
            if let expanded = operations[words.joined()] { words = expanded.components(separatedBy: " ") }
        }
        var brand = Self.names[key] ?? PermissionPrompt.sentence(key)
        if key == "atlassian", words.contains("jira") || words.contains("confluence") {
            brand = words.contains("jira") ? "Jira" : "Confluence"
            words.removeAll { $0 == brand.lowercased() }
        }
        if key.isEmpty && server != "codex_apps" { brand = server }
        service = brand
        action = words.isEmpty ? tool : PermissionPrompt.sentence(words.joined(separator: " "))
        let assetName = brand.lowercased()
        asset = UsefulLinkIconAsset.knownProviders.contains(assetName) && brand != "Gmail" ? assetName : nil
        let tokens = Set(words)
        isMessage = !tokens.isDisjoint(with: ["send", "forward", "reply", "post", "publish", "message", "comment"])
        if brand == "Telegram" { symbol = "paperplane.fill" }
        else if brand == "Gmail" { symbol = "envelope.fill" }
        else if !tokens.isDisjoint(with: ["delete", "destroy", "destructive", "purge", "trash"]) { symbol = "trash.fill" }
        else if !tokens.isDisjoint(with: ["share", "invite", "access", "grant", "revoke", "unshare"]) { symbol = "person.2.fill" }
        else if !tokens.isDisjoint(with: ["deploy", "publish", "upload"]) { symbol = "arrow.up.circle.fill" }
        else if isMessage { symbol = "bubble.left.fill" }
        else if brand == "Google Calendar" || tokens.contains("event") { symbol = "calendar" }
        else if !tokens.isDisjoint(with: ["task", "issue", "ticket"]) { symbol = "checklist" }
        else if !tokens.isDisjoint(with: ["document", "file", "page"]) { symbol = "doc.fill" }
        else if !tokens.isDisjoint(with: ["edit", "update", "patch", "write"]) { symbol = "pencil" }
        else { symbol = "puzzlepiece.extension.fill" }
    }

    var heading: String { service.isEmpty ? action : service + " · " + action }
}
