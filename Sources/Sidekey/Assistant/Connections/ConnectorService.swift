import Foundation

/// Fixed destinations for the built-in Agent connections. An imported client file
/// supplies credentials only, never the destination for a code or a bearer token.
enum ConnectorService: String, Codable, Sendable, CaseIterable, Identifiable {
    case gmail, googleCalendar, slack, telegram, notion, linear, jira, github

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gmail: return "Gmail"
        case .googleCalendar: return "Google Calendar"
        case .slack: return "Slack"
        case .telegram: return "Telegram"
        case .notion: return "Notion"
        case .linear: return "Linear"
        case .jira: return "Jira"
        case .github: return "GitHub"
        }
    }

    var endpoint: URL? {
        switch self {
        // Gmail's send_message requires form elicitation. Calendar uses read tools only.
        case .gmail: return URL(string: "https://gmailmcp.googleapis.com/mcp/v1")
        case .googleCalendar: return URL(string: "https://calendarmcp.googleapis.com/mcp/v1self")
        case .slack: return URL(string: "https://slack.com/api/")
        case .notion: return URL(string: "https://mcp.notion.com/mcp")
        case .linear: return URL(string: "https://mcp.linear.app/mcp")
        case .jira: return URL(string: "https://mcp.atlassian.com/v2/mcp")
        case .github, .telegram: return nil // Existing GitHub preset and user-configured Telegram server.
        }
    }

    var setupURL: URL? {
        switch self {
        case .gmail, .googleCalendar:
            return URL(string: "https://console.cloud.google.com/auth/overview/personal?apis=ws%2Cwsmcp%2Ctasksmcp&clientType=desktop&isAgent=true")
        case .slack: return URL(string: "https://api.slack.com/apps")
        default: return nil
        }
    }

    /// Slack's desktop PKCE flow accepts user scopes only.
    static let slackScopes = [
        "channels:read", "groups:read", "im:read", "mpim:read",
        "channels:history", "groups:history", "im:history", "mpim:history",
        "users:read", "search:read.public", "search:read.private", "search:read.im", "search:read.mpim",
        "chat:write"
    ]

    func configuration(clientID: String? = nil, clientSecret: String? = nil) -> ConnectorOAuthConfig? {
        switch self {
        case .gmail, .googleCalendar:
            let scopes = self == .gmail
                ? ["gmail.readonly", "gmail.send"]
                : ["calendar.calendarlist.readonly", "calendar.events.readonly", "calendar.events.freebusy"]
            return ConnectorOAuthConfig(
                authorizationURL: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
                tokenURL: URL(string: "https://oauth2.googleapis.com/token")!,
                clientID: clientID, clientSecret: clientSecret,
                scopes: scopes.map { "https://www.googleapis.com/auth/" + $0 }, kind: .google)
        case .slack:
            return ConnectorOAuthConfig(
                authorizationURL: URL(string: "https://slack.com/oauth/v2/authorize")!,
                tokenURL: URL(string: "https://slack.com/api/oauth.v2.access")!,
                clientID: clientID, scopes: Self.slackScopes, kind: .slack)
        case .notion, .linear:
            let issuer = self == .notion ? "https://mcp.notion.com" : "https://mcp.linear.app"
            return ConnectorOAuthConfig(
                authorizationURL: URL(string: issuer + "/authorize")!,
                tokenURL: URL(string: issuer + "/token")!,
                registrationURL: URL(string: issuer + "/register")!,
                scopes: self == .notion ? ["default"] : ["read", "write"],
                kind: .standard, resource: endpoint, issuer: URL(string: issuer))
        case .jira:
            // /v2/mcp advertises a separate authorization server from /v1.
            // https://mcp.atlassian.com/.well-known/oauth-protected-resource/v2/mcp
            return ConnectorOAuthConfig(
                authorizationURL: URL(string: "https://auth.atlassian.com/authorize")!,
                tokenURL: URL(string: "https://auth.atlassian.com/oauth/token")!,
                registrationURL: URL(string: "https://auth.atlassian.com/VCeDsk8ZHncYF1g234fKtc4lNipbBhu3/dcr/register")!,
                scopes: ["read:me", "read:account", "offline_access", "read:jira:agent-interface",
                         "search:jira:agent-interface", "write:jira:agent-interface"],
                kind: .standard, resource: endpoint)
        case .github, .telegram:
            return nil
        }
    }

    private struct GoogleClientFile: Decodable {
        struct Installed: Decodable {
            let client_id: String
            let client_secret: String
        }
        let installed: Installed
    }

    private struct InvalidGoogleClient: LocalizedError {
        var errorDescription: String? {
            "Choose the JSON file for a Google Desktop app with a client ID and secret."
        }
    }

    static func googleCredentials(from data: Data) throws -> (clientID: String, clientSecret: String) {
        guard data.count <= 64 * 1024,
              let client = try? JSONDecoder().decode(GoogleClientFile.self, from: data).installed,
              client.client_id.range(of: #"^[A-Za-z0-9_-]+\.apps\.googleusercontent\.com\z"#,
                                     options: .regularExpression) != nil,
              !client.client_secret.isEmpty,
              client.client_secret.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw InvalidGoogleClient()
        }
        return (client.client_id, client.client_secret)
    }
}
