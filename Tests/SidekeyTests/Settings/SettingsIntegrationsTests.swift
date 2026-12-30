import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class SettingsIntegrationsTests: XCTestCase {
    func testSearchFindsEachServiceAndSeparatesPluginAndBackupPermissions() throws {
        let selection = SettingsWindowSelection()
        XCTAssertEqual(SettingsPage.results("agent").first, .feature(.agent))
        XCTAssertEqual(SettingsPage.results("интеграции").first, .tab(.integrations))
        for name in ConnectorService.allCases.map(\.title) + ["connectors", "agent connectors", "custom MCP", "телеграм"] {
            let matches = SettingsPage.results(name)
            XCTAssertTrue(matches.contains(.integration(.connectors)), name)
            if name != "GitHub" { XCTAssertEqual(matches.first, .integration(.connectors), name) }
            XCTAssertFalse(matches.contains(.feature(.agent)), name)
        }
        for (word, expected) in [("plugins", IntegrationSection.plugins), ("Кодекс", .plugins),
                                 ("Claude Code", .plugins), ("Coding tools", .plugins), ("Whycode", .plugins), ("плагины", .plugins),
                                 ("Apple Calendar", .calendars), ("Outlook", .calendars),
                                 ("To Do services", .todo), ("task connectors", .todo), ("GitHub backup", .backup)] {
            selection.query = word
            let result = try XCTUnwrap(SettingsPage.results(word).first, word)
            selection.visit(result)
            XCTAssertEqual(selection.page, .integration(expected), word)
            XCTAssertTrue(selection.query.isEmpty)
            XCTAssertNil(selection.backLink)
        }
        XCTAssertEqual(SettingsPage.results("integrations").first, .tab(.integrations))
        XCTAssertEqual(SettingsPage.results("connected apps").first, .tab(.integrations))
    }

    func testLinksAndBackKeepTheSourceAndResetOnFreshSidebarEntry() throws {
        XCTAssertEqual(IntegrationSection.available, [.connectors, .plugins, .calendars, .todo, .backup])
        for (source, group) in [(SettingsPage.feature(.agent), IntegrationSection.connectors),
                                (.feature(.todo), .todo), (.feature(.caseVault), .plugins),
                                (.feature(.calendar), .calendars), (.tab(.backup), .backup)] {
            let selection = SettingsWindowSelection()
            selection.visit(source)
            selection.follow(.integration(group))
            XCTAssertEqual(selection.selectedTab.sidebarHome, .integrations)
            XCTAssertEqual(selection.integrationSection, group)
            XCTAssertEqual(selection.backLink?.title, source.title)
            selection.integrationSection = .plugins
            selection.goBack()
            XCTAssertEqual(selection.page, source)
        }
        let selection = SettingsWindowSelection()
        selection.visit(.integration(.plugins))
        selection.follow(.feature(.caseVault))
        XCTAssertEqual(selection.parentTitle, "Plugins")
        selection.returnToParent()
        XCTAssertEqual(selection.page, .integration(.plugins))
        selection.select(.integrations)
        XCTAssertEqual(selection.integrationSection, .connectors)
        XCTAssertNil(selection.backLink)
        let url = try XCTUnwrap(URL(string: "whytap://settings/integrations"))
        XCTAssertEqual(WhytapLink.request(for: url), .show(.settings(.tab(.integrations))))
    }

    func testTaskSetupMatchesTheSelectedClientAndExplainsHowToRevealRefresh() {
        for (client, command) in [(CLIProviderID.claude, "claude mcp add"), (.codex, "codex mcp add")] {
            let prompt = CodingAgentPrompt.todoConnector(harness: client)
            XCTAssertTrue(prompt.contains(command))
            XCTAssertFalse(prompt.contains(client == .codex ? "claude mcp add" : "codex mcp add"))
            XCTAssertTrue(prompt.contains("Settings → Integrations → To Do"))
            XCTAssertTrue(prompt.contains(TodoConnectorsSection.switchTitle))
        }
    }

    func testLateTaskServiceRepliesCannotCrossClientsOrOverwriteANewerRead() async throws {
        let fixture = try await FeaturesFixture(.freshInstall)
        defer { fixture.cleanUp() }
        let store = fixture.environment.todoConnectors.store
        let started = expectation(description: "First Claude read")
        var pending: CheckedContinuation<[HarnessIntegration], Never>?
        var first = true
        let model = TodoConnectorsModel(store: store, runner: TodoCheckRunner(store: store),
                                        settings: fixture.environment.agentSettings) { client in
            if first {
                first = false
                return await withCheckedContinuation { pending = $0; started.fulfill() }
            }
            return [HarnessIntegration(name: client == .codex ? "codex" : "latest", state: .available, origin: .user)]
        }
        let slow = Task { await model.load() }
        await fulfillment(of: [started], timeout: 2)
        store.harness = .codex
        await model.load()
        XCTAssertEqual(model.integrations.map(\.name), ["codex"])
        store.harness = .claude
        XCTAssertFalse(model.loaded)
        XCTAssertTrue(model.integrations.isEmpty)
        await model.load()
        pending?.resume(returning: [])
        await slow.value
        XCTAssertEqual(model.integrations.map(\.name), ["latest"])
        XCTAssertFalse(model.loading)
    }

    func testOnlyTheRequestedGroupLoadsAndRenderingPreservesAccess() async throws {
        let fixture = try await FeaturesFixture(.freshInstall)
        defer { fixture.cleanUp() }
        let sources = try XCTUnwrap(fixture.environment.agentSources)
        let saved = SourceRecord(id: "sample", name: "Telegram", kind: .custom, importedFrom: "Codex",
                                 transport: .stdio(command: "fixture", arguments: [], directory: nil), enabled: false)
        let data = try JSONEncoder().encode([saved])
        try FileManager.default.createDirectory(at: sources.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: sources.fileURL)
        let tools = CodingToolsAccess.fixed()
        let directory = FeaturesFixture.renderDirectory
        for group in [IntegrationSection.calendars, .todo, .backup, .connectors, .plugins] {
            let selection = SettingsWindowSelection()
            selection.visit(.integration(group))
            for dark in [false, true] {
                let size = NSSize(width: 1040, height: 660)
                let name = "settings-\(group.rawValue)-\(dark ? "dark" : "light").png"
                let bitmap = try FeaturesFixture.render(fixture.shell(selection: selection, codingTools: tools),
                                                       size: size, dark: dark, to: directory?.appendingPathComponent(name))
                XCTAssertEqual(bitmap.size.width, size.width)
                let minimum = try FeaturesFixture.render(fixture.shell(selection: selection, codingTools: tools),
                                                         size: NSSize(width: 960, height: 560), dark: dark,
                                                         to: directory?.appendingPathComponent("minimum-" + name))
                XCTAssertEqual(minimum.size.width, 960)
            }
            XCTAssertEqual(sources.hasLoadedManifest, group == .connectors || group == .plugins)
            if group != .plugins { XCTAssertEqual(tools.presence[.codex], .checking) }
            XCTAssertFalse(fixture.environment.todoConnectors.loaded)
        }
        XCTAssertEqual(tools.presence[.codex], .notInstalled)
        XCTAssertEqual(sources.sources.first?.access, .off)
        XCTAssertEqual(try Data(contentsOf: sources.fileURL), data)
        XCTAssertTrue(fixture.clipboard.texts.isEmpty)
        XCTAssertTrue(tools.store?.grants.isEmpty == true)
    }
}
