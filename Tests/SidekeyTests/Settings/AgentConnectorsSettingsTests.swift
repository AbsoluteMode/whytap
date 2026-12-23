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
                     "Never put secrets", "Settings → Features → Agent → Connectors"] {
            XCTAssertTrue(pasted.contains(word), word)
        }
        copier.cancel()
        XCTAssertFalse(copier.copied)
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
        for dark in [false, true] {
            try render(AgentSourcesSection(controller: controller), name: "missing", width: 420, dark: dark)
            try render(SourceDetailSheet(controller: controller, id: id, close: {}),
                       name: "details", width: 560, dark: dark)
        }
        XCTAssertFalse(controller.hasSecret("SUPPORT_TOKEN", id: id))
        XCTAssertNil(controller.agentCatalog())
    }

    private func render<V: View>(_ view: V, name: String, width: CGFloat, dark: Bool) throws {
        let root = view.frame(width: width).padding(10).background(MacSettingsTheme.bgContent)
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        XCTAssertEqual(size.width, width + 20, accuracy: 1)
        XCTAssertGreaterThan(size.height, 100)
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
