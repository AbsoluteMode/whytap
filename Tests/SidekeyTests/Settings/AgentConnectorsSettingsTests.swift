import AppKit
import SwiftUI
import WhytapCaseKit
import XCTest
@testable import Sidekey

@MainActor
final class AgentConnectorsSettingsTests: XCTestCase {
    func testPromptForBothCodingClientsExplainsHandoffAndKeepsCredentialsLocal() {
        var pasted = ""
        let copier = PromptCopier { pasted = $0 }
        copier.copy(AgentSourcesSection.setupPrompt)
        XCTAssertTrue(copier.copied)
        for word in ["whytap_connectors_list", "whytap_connector_propose",
                     "app propose-connector -", "secretEnv", "secretHeaders", "readOnlyHint",
                     "Never put secrets", "Settings → Integrations → Connectors",
                     "send_message", "send_file", "download_media", "Ask before sending"] {
            XCTAssertTrue(pasted.contains(word), word)
        }
        copier.cancel()
        XCTAssertFalse(copier.copied)
    }

    func testConnectorAccessChoicesMatchCapabilities() {
        let simple = SourceRow.accessOptions(supportsSending: false)
        XCTAssertEqual(simple.map(\.value), [.off, .readOnly])
        let messaging = SourceRow.accessOptions(supportsSending: true)
        XCTAssertEqual(messaging.map(\.value), [.off, .readOnly, .askBeforeSending])
        XCTAssertEqual(messaging.map(\.label), ["Off", "Read only", "Ask before sending"])
        XCTAssertTrue(SourceRow.sendingNote(bypassMode: false).contains("approve each"))
        let direct = SourceRow.accessOptions(supportsSending: true, bypassMode: true)
        XCTAssertEqual(direct.map(\.value), messaging.map(\.value))
        XCTAssertEqual(direct.map(\.label), ["Off", "Read only", "Read and send"])
        XCTAssertEqual(SourceRow.accessOptions(supportsSending: false, bypassMode: true).map(\.value), simple.map(\.value))
        XCTAssertTrue(SourceRow.sendingNote(bypassMode: true).contains("without confirmation"))
    }

    func testWorkspaceShowsCheckAgainOnlyBeforeFirstSuccessfulDiscovery() throws {
        let controller = SourcesController(enabled: false)
        for service in [ConnectorService.gmail, .googleCalendar] {
            var record = SourceRecord(id: service.rawValue, name: service.title, kind: .custom,
                                      transport: .http(url: try XCTUnwrap(service.endpoint).absoluteString), service: service)
            let row = SourceRow(controller: controller, record: record, status: .notChecked)
            XCTAssertEqual(row.statusText, "Setup incomplete")
            XCTAssertTrue(row.showsCheckAgain)
            XCTAssertTrue(row.canCheck)
            XCTAssertFalse(SourceRow(controller: controller, record: record, status: .connecting).canCheck)
            XCTAssertFalse(SourceRow(controller: controller, record: record, status: .needsValue(["login"])).canCheck)
            var off = record
            off.access = .off
            let disabled = SourceRow(controller: controller, record: off, status: .off)
            XCTAssertFalse(disabled.showsCheckAgain)
            XCTAssertFalse(disabled.canCheck)
            XCTAssertTrue(SourceRow(controller: controller, record: record, status: .failed("Offline")).showsCheckAgain)
            XCTAssertFalse(SourceRow(controller: controller, record: record, status: .needsValue(["login"])).showsCheckAgain)
            for dark in [false, true] {
                try render(MacCard { row }, name: "retry-" + service.rawValue, width: 420, dark: dark, minimumHeight: 50)
                try render(MacCard {
                    SourceRow(controller: controller, record: record, status: .connecting)
                    MacRowSeparator()
                    SourceRow(controller: controller, record: record, status: .failed("The service is unavailable. Try again when it comes back online."))
                }, name: "retry-states-" + service.rawValue, width: 420, dark: dark)
            }
            record.neverConnected = false
            XCTAssertFalse(SourceRow(controller: controller, record: record, status: .notChecked).showsCheckAgain)
            XCTAssertEqual(SourceRow(controller: controller, record: record, status: .notChecked).statusText,
                           SourceStatus.notChecked.text)
        }
    }

    func testReviewExplainsTheSpecificKindOfAccess() {
        let local = AgentConnectorReviewSheet.warning(for: .stdio(command: "fixture", arguments: [], directory: nil))
        let remote = AgentConnectorReviewSheet.warning(for: .http(url: "https://example.com/mcp"))
        let folder = AgentConnectorReviewSheet.warning(for: .folder(path: "/fixture"))
        XCTAssertTrue(local.contains("account’s permissions"))
        XCTAssertTrue(remote.contains("credentials"))
        XCTAssertTrue(folder.contains("model’s provider"))
    }

    func testPendingReviewAndLocalCredentialEntryInBothAppearances() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let box = InMemoryTokenStore.Box()
        let keys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) })
        let controller = SourcesController(enabled: true, directory: directory, keys: keys, classifier: nil,
                                           environment: .init(resolve: { _ in
                                               XCTFail("No command may launch during review or without a value")
                                               return nil
                                           }, base: { [:] }))
        addTeardownBlock { @MainActor in
            await controller.stopAll()
            try? FileManager.default.removeItem(at: directory)
        }
        controller.loadIfNeeded()
        let response = controller.handleConnectorRequest(AppControlRequest("connector_propose", arguments: [
            "name": .string("Telegram · Support"),
            "command": .string("/usr/bin/fixture"),
            "args": .array([.string("--chat"), .string("Support")]),
            "secretEnv": .array([.string("SUPPORT_TOKEN")])
        ]))
        XCTAssertTrue(response.ok)
        let proposal = try XCTUnwrap(controller.proposals.first)
        for word in ["/usr/bin/fixture", "--chat", "Support", "SUPPORT_TOKEN"] {
            XCTAssertTrue(proposal.preview.contains(word), word)
        }
        for dark in [false, true] {
            try render(AgentSourcesSection(controller: controller), name: "pending", width: 420, dark: dark)
            try render(AgentConnectorReviewSheet(controller: controller, proposal: proposal, close: {}),
                       name: "review", width: 560, dark: dark)
        }
        XCTAssertTrue(controller.sources.isEmpty)
        XCTAssertNil(controller.agentCatalog())
        let newID = await controller.acceptProposal(proposal.id)
        let id = try XCTUnwrap(newID)
        XCTAssertTrue(controller.proposals.isEmpty)
        XCTAssertEqual(controller.statuses[id], .needsValue(["SUPPORT_TOKEN"]))
        XCTAssertEqual(controller.record(id)?.access, .readOnly)
        for dark in [false, true] {
            try render(AgentSourcesSection(controller: controller), name: "missing", width: 420, dark: dark)
        }
        await controller.setAccess(.off, id: id)
        XCTAssertEqual(controller.record(id)?.access, .off)
        for dark in [false, true] {
            try render(AgentSourcesSection(controller: controller), name: "off", width: 420, dark: dark)
        }
        XCTAssertFalse(controller.hasSecret("SUPPORT_TOKEN", id: id))
        XCTAssertNil(controller.agentCatalog())

        // A registered messaging server. Draw the row with its discovered
        // capabilities without running a connector or granting real access.
        var telegram = try XCTUnwrap(controller.record(id))
        telegram.tools = [
            MCPToolInfo(name: "list_chats", description: "List chats", readOnlyHint: true),
            MCPToolInfo(name: "send_message", description: "Send a message", inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "chat": .object(["type": .string("string")]),
                    "text": .object(["type": .string("string")])
                ]),
                "required": .array([.string("chat"), .string("text")])
            ]), readOnlyHint: false)
        ]
        telegram.environment = []
        telegram.neverConnected = false
        telegram.access = .askBeforeSending
        XCTAssertTrue(telegram.supportsSending)
        XCTAssertEqual(SourceRow(controller: controller, record: telegram, status: .notChecked).symbol, "paperplane")
        var generic = telegram
        generic.name = "Telegram"
        generic.tools = []
        XCTAssertEqual(SourceRow(controller: controller, record: generic, status: .notChecked).symbol, "server.rack")
        XCTAssertEqual(telegram.access, .askBeforeSending)
        try JSONEncoder().encode([telegram]).write(to: directory.appendingPathComponent("sources.json"))
        let restored = SourcesController(enabled: true, directory: directory, keys: keys, classifier: nil,
                                         environment: .init(resolve: { _ in
                                             XCTFail("Rendering the list must not run a server")
                                             return nil
                                         }, base: { [:] }))
        restored.loadIfNeeded()
        XCTAssertEqual(restored.record(id)?.access, .askBeforeSending)
        for dark in [false, true] {
            try render(AgentSourcesSection(controller: restored), name: "connected", width: 420, dark: dark)
            try render(AgentSourcesSection(controller: restored, bypassMode: true), name: "bypass", width: 420, dark: dark)
            XCTAssertEqual(restored.record(id)?.access, .askBeforeSending)
            try render(AgentSourcesSection(controller: restored, allowActions: false),
                       name: "disabled-actions", width: 420, dark: dark)
            try render(MacCard {
                SourceRow(controller: controller, record: telegram, status: .ready("Connected"))
            }, name: "sending", width: 420, dark: dark, minimumHeight: 64)
        }
    }

    func testOneExitPerConnectorPageAndDirectBrowserRoutes() {
        XCTAssertEqual(ConnectorPage.catalog.navigationLabel, "Cancel")
        XCTAssertNil(ConnectorPage.catalog.parent)
        XCTAssertTrue(ConnectorPage.catalog.usesBrowser)
        XCTAssertFalse(ConnectorPage.telegramServer.usesBrowser)
        XCTAssertFalse(ConnectorPage.custom.usesBrowser)
        XCTAssertTrue(ConnectorPage.jiraToken.usesBrowser)
        XCTAssertTrue(ConnectorPage.githubToken.usesBrowser)
        XCTAssertEqual(ConnectorService.allCases.filter(\.connectsDirectly), [.gmail, .googleCalendar, .notion, .linear])
        for service in ConnectorService.allCases {
            XCTAssertEqual(ConnectorPage.service(service).usesBrowser, service != .telegram)
            XCTAssertEqual(ConnectorPage.service(service).navigationLabel, "Back")
            XCTAssertEqual(ConnectorPage.service(service).parent, .catalog)
        }
        for page in [ConnectorPage.custom, .telegramServer, .jiraToken] {
            XCTAssertEqual(page.navigationLabel, "Back")
        }
        XCTAssertEqual(ConnectorPage.telegramServer.parent, .service(.telegram))
        XCTAssertEqual(ConnectorPage.jiraToken.parent, .service(.jira))
        XCTAssertEqual(ConnectorPage.githubToken.parent, .service(.github))
        XCTAssertEqual(ConnectorPage.custom.parent, .catalog)
    }

    func testServicePickerAndPersonalSignInFormsInBothAppearances() throws {
        // Disabled also prevents launching local tools or reading user configs.
        let controller = SourcesController(enabled: false, classifier: nil)
        for dark in [false, true] {
            let fixtures: [(String, ConnectorPage)] = [
                ("catalog", .catalog),
                ("telegram", .service(.telegram)),
                ("telegram-manual", .telegramServer),
                ("telegram-remote", .telegramServer),
                ("github", .service(.github)),
                ("github-token", .githubToken),
                ("github-no-cli", .service(.github)),
                ("jira", .service(.jira)),
                ("jira-token", .jiraToken),
                ("slack", .service(.slack)),
                ("notion-label", .service(.notion)),
                ("linear-label", .service(.linear)),
                ("custom", .custom)
            ]
            for (name, page) in fixtures {
                let sheet = AddSourceSheet(controller: controller, page: page,
                                           ghAvailable: name != "github-no-cli", remote: name == "telegram-remote") {
                    XCTFail("A preview must never dismiss itself")
                }
                try render(sheet, name: "sheet-" + name, width: 600, dark: dark)
            }
            try render(ConnectorServicePicker { _ in XCTFail("Selecting a service requires a click") },
                       name: "services", width: 560, dark: dark)
            try render(ConnectorServicePicker(connecting: .gmail) { _ in XCTFail("Busy") }.disabled(true),
                       name: "services-pending", width: 560, dark: dark)
            for service in ConnectorService.allCases where service.endpoint != nil {
                if service.usesGoogleClient {
                    try render(GoogleClientAccessory(service: service), name: "accessory-\(service.rawValue)",
                               width: 400, dark: dark, minimumHeight: 60)
                    continue
                }
                let form = ConnectorServiceLogin(service: service, pending: .constant(nil)) { _, _ in
                    XCTFail("A setup preview must never start sign-in")
                } close: {
                    XCTFail("A setup preview must never dismiss itself")
                }
                try render(form, name: "setup-\(service.rawValue)", width: 560, dark: dark, minimumHeight: 60)
            }
        }
    }

    func testSlackManifestMatchesTheUserOnlyOAuthRequest() throws {
        let value = try JSONSerialization.jsonObject(with: Data(ConnectorServiceLogin.slackManifest.utf8))
        let manifest = try XCTUnwrap(value as? [String: Any])
        let display = try XCTUnwrap(manifest["display_information"] as? [String: String])
        XCTAssertTrue(display["long_description"]?.contains("unless Bypass mode is on") == true)
        let oauth = try XCTUnwrap(manifest["oauth_config"] as? [String: Any])
        XCTAssertEqual(oauth["redirect_urls"] as? [String], [ConnectorOAuth.slackRedirectURI])
        XCTAssertEqual(oauth["pkce_enabled"] as? Bool, true)
        let scopes = try XCTUnwrap(oauth["scopes"] as? [String: [String]])
        XCTAssertEqual(scopes, ["user": ConnectorService.slackScopes])
        XCTAssertEqual(Set(oauth.keys), ["redirect_urls", "pkce_enabled", "scopes"])
    }

    func testSlackClientIDRejectsAccidentalCredentialPasteBeforeOpeningABrowser() {
        XCTAssertTrue(ConnectorServiceLogin.acceptsSlackClientID("1234567890123.1234567890123"))
        for text in ["", "xoxp-not-a-user-token", "Bearer fake", "client id", String(repeating: "a", count: 32)] {
            XCTAssertFalse(ConnectorServiceLogin.acceptsSlackClientID(text))
        }
    }

    func testGoogleConnectUsesTheSelectedClientImmediatelyAndCancelNeverSignsIn() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let client = #"{"installed":{"client_id":"fixture.apps.googleusercontent.com","client_secret":"fixture"}}"#
        try Data(client.utf8).write(to: file)
        XCTAssertEqual(ConnectorService.allCases.filter(\.usesGoogleClient), [.gmail, .googleCalendar])
        for service in [ConnectorService.gmail, .googleCalendar] {
            var attempts = 0
            let signedIn = try await GoogleConnectorLogin.connect(service, choose: { requested in
                XCTAssertEqual(requested, service)
                return file
            }) { id, secret in
                XCTAssertEqual(id, "fixture.apps.googleusercontent.com")
                XCTAssertEqual(secret, "fixture")
                attempts += 1
            }
            XCTAssertTrue(signedIn)
            XCTAssertEqual(attempts, 1)
            let cancelled = try await GoogleConnectorLogin.connect(service, choose: { _ in nil }) { _, _ in
                XCTFail("Cancelling the picker must not reuse a previous client")
            }
            XCTAssertFalse(cancelled)
        }
        try Data("{}".utf8).write(to: file)
        do {
            _ = try await GoogleConnectorLogin.connect(.gmail, choose: { _ in file }) { _, _ in
                XCTFail("An invalid client must not start browser sign-in")
            }
            XCTFail("The picker must report invalid JSON")
        } catch is ConnectorService.InvalidGoogleClient {}
    }

    func testGooglePickerLimitsInputAndRejectsOtherClientTypes() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let client = #"{"installed":{"client_id":"fixture.apps.googleusercontent.com","client_secret":"fixture"}}"#
        try Data(client.utf8).write(to: file)
        XCTAssertEqual(try GoogleConnectorLogin.googleClient(at: file).clientID, "fixture.apps.googleusercontent.com")
        try Data(client.replacingOccurrences(of: "installed", with: "web").utf8).write(to: file)
        XCTAssertThrowsError(try GoogleConnectorLogin.googleClient(at: file))
        try (Data(client.utf8) + Data(repeating: 32, count: 64 * 1024)).write(to: file)
        XCTAssertThrowsError(try GoogleConnectorLogin.googleClient(at: file))
        XCTAssertThrowsError(try GoogleConnectorLogin.googleClient(at: file.deletingLastPathComponent()))
    }

    private func render<V: View>(_ view: V, name: String, width: CGFloat, dark: Bool, minimumHeight: CGFloat = 100) throws {
        let root = view.frame(width: width).padding(10).background(MacSettingsTheme.bgContent)
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // The scroll view reports its measured height after the first layout.
        // Render the settled sheet instead of the provisional frame.
        for _ in 0..<3 {
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
        }
        let size = host.fittingSize
        XCTAssertEqual(size.width, width + 20, accuracy: 1)
        XCTAssertGreaterThan(size.height, minimumHeight)
        XCTAssertLessThan(size.height, 720)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let output = ProcessInfo.processInfo.environment["WHYTAP_CONNECTORS_RENDER_DIR"] {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: directory.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }
}
