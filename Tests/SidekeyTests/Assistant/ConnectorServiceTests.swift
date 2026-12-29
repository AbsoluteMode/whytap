import Foundation
import XCTest
@testable import Sidekey

final class ConnectorServiceTests: XCTestCase {
    func testOnlyBrowserConnectionsHaveAServiceEndpointAndConfiguration() throws {
        let services = ConnectorService.allCases
        XCTAssertEqual(Set(services.map(\.id)).count, 8)
        for service in services {
            XCTAssertEqual(try JSONDecoder().decode(ConnectorService.self,
                                                   from: JSONEncoder().encode(service)), service)
            if service == .telegram || service == .github {
                XCTAssertNil(service.endpoint)
                XCTAssertNil(service.configuration())
                continue
            }
            let endpoint = try XCTUnwrap(service.endpoint)
            XCTAssertEqual(endpoint.scheme, "https")
            XCTAssertNil(SourceCredentialPolicy.problem(.http(url: endpoint.absoluteString), sendsSecrets: true))
            let config = try XCTUnwrap(service.configuration())
            try config.validate()
            XCTAssertFalse(config.scopes.isEmpty)
        }
    }

    func testGoogleDesktopFileCannotOverrideAnyDestination() throws {
        let data = Data(#"""
        {"installed":{"client_id":"123-sample.apps.googleusercontent.com","client_secret":"example-id",
                      "auth_uri":"https://invalid.example","token_uri":"https://invalid.example/token",
                      "redirect_uris":["https://invalid.example/callback"]}}
        """#.utf8)
        let client = try ConnectorService.googleCredentials(from: data)
        XCTAssertEqual(client.clientID, "123-sample.apps.googleusercontent.com")
        XCTAssertEqual(client.clientSecret, "example-id")
        let gmail = ConnectorService.gmail
        let config = try XCTUnwrap(gmail.configuration(clientID: client.clientID, clientSecret: client.clientSecret))
        XCTAssertEqual(config.clientID, client.clientID)
        XCTAssertEqual(config.clientSecret, client.clientSecret)
        XCTAssertEqual(config.authorizationURL.absoluteString, "https://accounts.google.com/o/oauth2/v2/auth")
        XCTAssertEqual(config.tokenURL.absoluteString, "https://oauth2.googleapis.com/token")
        XCTAssertNil(config.registrationURL)
        XCTAssertEqual(gmail.endpoint?.absoluteString, "https://gmailmcp.googleapis.com/mcp/v1")
        XCTAssertEqual(config.scopes, ["https://www.googleapis.com/auth/gmail.readonly",
                                       "https://www.googleapis.com/auth/gmail.send"])
        let calendar = try XCTUnwrap(ConnectorService.googleCalendar.configuration())
        XCTAssertEqual(ConnectorService.googleCalendar.endpoint?.absoluteString, "https://calendarmcp.googleapis.com/mcp/v1self")
        XCTAssertEqual(Set(calendar.scopes), ["https://www.googleapis.com/auth/calendar.calendarlist.readonly",
                                              "https://www.googleapis.com/auth/calendar.events.readonly",
                                              "https://www.googleapis.com/auth/calendar.events.freebusy"])
        let setup = try XCTUnwrap(URLComponents(string: XCTUnwrap(gmail.setupURL).absoluteString))
        XCTAssertEqual(setup.host, "console.cloud.google.com")
        XCTAssertTrue(setup.queryItems?.contains(URLQueryItem(name: "clientType", value: "desktop")) == true)
        XCTAssertTrue(setup.queryItems?.contains(URLQueryItem(name: "isAgent", value: "true")) == true)
    }

    func testInvalidGoogleClientsFailWithoutEchoingInput() {
        for json in [
            #"{"web":{"client_id":"123.apps.googleusercontent.com","client_secret":"private"}}"#,
            #"{"installed":{"client_id":"123.apps.googleusercontent.com"}}"#,
            #"{"installed":{"client_id":"123.apps.googleusercontent.com.evil","client_secret":"private"}}"#,
            #"{"installed":{"client_id":"123.apps.googleusercontent.com","client_secret":"private\n"}}"#,
            #"{"installed":{"client_id":"123.apps.googleusercontent.com","client_secret":""}}"#,
            "private", String(repeating: "x", count: 65_537)
        ] {
            XCTAssertThrowsError(try ConnectorService.googleCredentials(from: Data(json.utf8))) { error in
                XCTAssertFalse(error.localizedDescription.contains("private"))
                XCTAssertTrue(error.localizedDescription.contains("Desktop"))
            }
        }
    }

    func testSlackUserScopesAndPublicClient() throws {
        let config = try XCTUnwrap(ConnectorService.slack.configuration(clientID: "123.456", clientSecret: "ignored"))
        XCTAssertEqual(config.authorizationURL.absoluteString, "https://slack.com/oauth/v2/authorize")
        XCTAssertEqual(config.tokenURL.absoluteString, "https://slack.com/api/oauth.v2.access")
        XCTAssertEqual(config.clientID, "123.456")
        XCTAssertNil(config.clientSecret)
        XCTAssertNil(config.registrationURL)
        XCTAssertEqual(config.scopes, ConnectorService.slackScopes)
        XCTAssertEqual(config.scopes.filter { $0.contains(":write") }, ["chat:write"])
        XCTAssertTrue(config.scopes.contains("search:read.public"))
        XCTAssertFalse(config.scopes.contains("search:read"))
    }

    func testHostedMCPServersPinResourceIssuerAndRegistration() throws {
        for service in [ConnectorService.linear, .notion, .jira] {
            let config = try XCTUnwrap(service.configuration(clientID: "ignored", clientSecret: "ignored"))
            XCTAssertNil(config.clientID)
            XCTAssertNil(config.clientSecret)
            XCTAssertEqual(config.resource, service.endpoint)
            let registration = try XCTUnwrap(config.registrationURL)
            if service == .jira {
                XCTAssertEqual(config.resource?.absoluteString, "https://mcp.atlassian.com/v2/mcp")
                XCTAssertEqual(registration.host, "auth.atlassian.com")
                XCTAssertTrue(registration.path.hasSuffix("/dcr/register"))
                XCTAssertEqual(config.authorizationURL.absoluteString, "https://auth.atlassian.com/authorize")
                XCTAssertEqual(config.tokenURL.absoluteString, "https://auth.atlassian.com/oauth/token")
                XCTAssertNil(config.issuer)
                XCTAssertEqual(Set(config.scopes), ["read:me", "read:account", "offline_access",
                                                    "read:jira:agent-interface", "search:jira:agent-interface",
                                                    "write:jira:agent-interface"])
            } else {
                let base = service == .linear ? "https://mcp.linear.app" : "https://mcp.notion.com"
                XCTAssertEqual(config.resource?.absoluteString, base + "/mcp")
                XCTAssertEqual(config.issuer?.absoluteString, base)
                XCTAssertEqual(config.authorizationURL.absoluteString, base + "/authorize")
                XCTAssertEqual(config.tokenURL.absoluteString, base + "/token")
                XCTAssertEqual(registration.absoluteString, base + "/register")
                XCTAssertEqual(config.scopes, service == .linear ? ["read", "write"] : ["default"])
            }
        }
    }
}
