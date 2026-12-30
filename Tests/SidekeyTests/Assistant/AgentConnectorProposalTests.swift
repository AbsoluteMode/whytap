import Foundation
import WhytapCaseKit
import XCTest
@testable import Sidekey

@MainActor
final class AgentConnectorProposalTests: XCTestCase {
    private func fixture() throws -> (SourcesController, URL, URL) {
        let fake = try FakeMCPServer.install()
        let keys = InMemoryTokenStore.Box()
        let controller = SourcesController(
            directory: fake.directory.appendingPathComponent("registry"),
            keys: ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: keys) }), classifier: nil,
            environment: .init(resolve: { $0 == fake.script.path ? $0 : nil },
                               base: { ["PATH": "/usr/bin:/bin", "FAKE_LOG": fake.log.path] }))
        addTeardownBlock { @MainActor in
            await controller.stopAll()
            try? FileManager.default.removeItem(at: fake.directory)
        }
        return (controller, fake.script, fake.log)
    }

    func testCodingToolProposalUntilNativeReadAndRevocation() async throws {
        let (controller, script, log) = try fixture()
        let app = AppControlController(connectors: controller)
        let request = AppControlRequest("connector_propose", arguments: [
            "name": .string("Team Jira"), "command": .string(script.path),
            "secretEnv": .array([.string("SECRET_TOKEN")])
        ])
        for _ in 0..<2 {
            let response = await app.handle(request)
            XCTAssertEqual(response.data.object?["status"], .string("pending_review"))
        }
        XCTAssertEqual(controller.proposals.count, 1)
        let proposal = try XCTUnwrap(controller.proposals.first)
        XCTAssertTrue(proposal.preview.contains(script.path))
        XCTAssertTrue(proposal.preview.contains("SECRET_TOKEN"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: controller.fileURL.path))
        XCTAssertNil(controller.agentCatalog())
        XCTAssertEqual(controller.liveClientCount, 0)
        let list = AppControlRequest("connectors_list")
        let pending = await app.handle(list)
        XCTAssertEqual(pending.data.object?["connectors"]?.array?.first?.object?["status"], .string("pending_review"))
        let accepted = await controller.acceptProposal(proposal.id)
        let id = try XCTUnwrap(accepted)
        XCTAssertTrue(controller.proposals.isEmpty)
        XCTAssertEqual(controller.record(id)?.access, .readOnly)
        XCTAssertEqual(controller.statuses[id]?.code, "needs_value")
        XCTAssertNil(controller.agentCatalog())
        XCTAssertEqual(controller.liveClientCount, 0)
        XCTAssertTrue(FakeMCPServer.calls(log).isEmpty)
        let secret = "test-value-for-connector"
        await controller.setSecret(secret, name: "SECRET_TOKEN", id: id)
        XCTAssertEqual(controller.statuses[id]?.code, "ready")
        XCTAssertEqual(FakeMCPServer.calls(log), ["get_me {}"])
        let catalog = try XCTUnwrap(controller.agentCatalog())
        XCTAssertEqual(catalog.tools.map(\.tool), ["search_issues", "get_me"])
        let tool = try XCTUnwrap(catalog.tools.first { $0.tool == "search_issues" })
        let result = try await catalog.call(tool, .object(["query": .string("retry")]))
        XCTAssertTrue(result.text.contains("#42"))
        XCTAssertFalse(result.text.contains(secret))
        let status = await app.handle(list)
        XCTAssertEqual(status.data.object?["connectors"]?.array?.first?.object?["status"], .string("ready"))
        let json = String(decoding: try JSONEncoder().encode(status), as: UTF8.self)
        for privateText in [secret, "SECRET_TOKEN", "server.pl", "retry", "#42"] {
            XCTAssertFalse(json.contains(privateText))
        }
        XCTAssertFalse(try String(contentsOf: controller.fileURL, encoding: .utf8).contains(secret))
        await controller.setAccess(.off, id: id)
        XCTAssertEqual(controller.record(id)?.access, .off)
        XCTAssertNil(controller.agentCatalog())
        do {
            _ = try await catalog.call(tool, .object([:]))
            XCTFail("An old catalog cannot keep a disabled connector alive")
        } catch { XCTAssertEqual(error as? MCPError, .notAllowed) }
    }

    func testMalformedOrCredentialBearingProposalsAreNotEchoedOrRetained() throws {
        let (controller, _, _) = try fixture()
        let secret = "example-sensitive-value"
        let bad: [[String: AppControlValue]] = [
            ["command": .string("run"), "args": .array([.string("--api-key"), .string(secret)])],
            ["command": .string("run"), "env": .object(["TOKEN": .string(secret)])],
            ["command": .string("run"), "args": .array([.string("postgres://u:\(secret)@db/orders")])],
            ["command": .string("run"), "secretEnv": .array([.string("TOKEN=" + secret)])],
            ["command": .string("run"), "secretEnv": .array([.string("A"), .string("A")])],
            ["command": .string("run"), "args": .array([.string("hidden\nargument")])],
            ["command": .string("run"), "folder": .string("/tmp")],
            ["url": .string("https://example.invalid/?access_token=" + secret)],
            ["url": .string("https://example.invalid"), "secretHeaders": .array([.string("Auth"), .string("auth")])],
            ["url": .string("http://127.0.0.1/mcp"), "secretHeaders": .array([.string("Authorization")])],
            ["folder": .string("relative")],
            ["folder": .string("/test/\u{202e}foo")]
        ]
        for var arguments in bad {
            arguments["name"] = .string("Example")
            let result = controller.handleConnectorRequest(.init("connector_propose", arguments: arguments))
            XCTAssertFalse(result.ok)
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(result), as: UTF8.self).contains(secret))
        }
        XCTAssertTrue(controller.proposals.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: controller.fileURL.path))
    }

    func testHTTPDeclineAndFolderReviewAreIndependent() async throws {
        let (controller, script, _) = try fixture()
        let http = AppControlRequest("connector_propose", arguments: [
            "name": .string("Messages"), "url": .string("https://example.invalid/mcp"),
            "secretHeaders": .array([.string("Authorization")])
        ])
        XCTAssertTrue(controller.handleConnectorRequest(http).ok)
        let pending = try XCTUnwrap(controller.proposals.first)
        XCTAssertTrue(pending.preview.contains("Authorization"))
        controller.dismissProposal(pending.id)
        let stale = await controller.acceptProposal(pending.id)
        XCTAssertNil(stale)
        XCTAssertTrue(controller.sources.isEmpty)
        let root = script.deletingLastPathComponent().appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("ABC-42 Fix retry".utf8).write(to: root.appendingPathComponent("README.md"))
        let local = AppControlRequest("connector_propose", arguments: [
            "name": .string("Repository"), "folder": .string(root.path)
        ])
        XCTAssertTrue(controller.handleConnectorRequest(local).ok)
        XCTAssertNil(controller.agentCatalog())
        let proposal = try XCTUnwrap(controller.proposals.first)
        let accepted = await controller.acceptProposal(proposal.id)
        let id = try XCTUnwrap(accepted)
        XCTAssertEqual(controller.record(id)?.access, .readOnly)
        let catalog = try XCTUnwrap(controller.agentCatalog())
        let search = try XCTUnwrap(catalog.tools.first { $0.tool == "search" })
        let answer = try await catalog.call(search, .object(["query": .string("retry")]))
        XCTAssertTrue(answer.text.contains("ABC-42"))
    }
}
