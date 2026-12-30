import Foundation
import WhytapCaseKit
import XCTest
@testable import Sidekey

/// Runs the six messaging operations against a local fixture. No account,
/// network, real messages or downloads are involved.
@MainActor
final class AgentConnectorAccessTests: XCTestCase {
    private let message: MCPValue = .object(["chat": .string("@fixture"), "text": .string("Hello")])
    private let file: MCPValue = .object(["chat": .string("@fixture"), "path": .string("/tmp/demo.txt"),
                                         "caption": .string("Here")])
    private let media: MCPValue = .object(["chat": .string("@fixture"), "message_id": .number(5)])

    private func fixture() async throws -> (SourcesController, String, URL, URL) {
        let fake = try FakeMCPServer.install()
        let mode = fake.directory.appendingPathComponent("mode")
        let controller = SourcesController(directory: fake.directory, classifier: nil,
                                           environment: .init(resolve: { $0 == fake.script.path ? $0 : nil },
                                                              base: { ["PATH": "/usr/bin:/bin"] }))
        addTeardownBlock { @MainActor in
            await controller.stopAll()
            try? FileManager.default.removeItem(at: fake.directory)
        }
        let draft = SourceDraft(name: "Telegram", kind: .imported,
                                transport: .stdio(command: fake.script.path, arguments: [], directory: nil),
                                environment: [.init(name: "FAKE_MODE", secret: false, value: "telegram"),
                                              .init(name: "FAKE_MODE_FILE", secret: false, value: mode.path),
                                              .init(name: "FAKE_LOG", secret: false, value: fake.log.path)])
        let added = await controller.add(draft)
        let id = try XCTUnwrap(added)
        XCTAssertEqual(controller.record(id)?.access, .readOnly)
        XCTAssertEqual(controller.statuses[id]?.code, "ready")
        return (controller, id, fake.log, mode)
    }

    func testConnectorModePersistsAndTheReadRouteCannotSend() async throws {
        let (controller, id, log, _) = try await fixture()
        let read = try XCTUnwrap(controller.agentCatalog())
        XCTAssertEqual(read.tools.map(\.tool), ["list_chats", "read_messages", "search_messages"])
        XCTAssertTrue(read.sends.isEmpty)
        await controller.setAccess(.askBeforeSending, id: id)
        let live = try XCTUnwrap(controller.agentCatalog())
        XCTAssertEqual(live.tools.map(\.tool), ["list_chats", "read_messages", "search_messages", "download_media"])
        XCTAssertEqual(live.sends.map(\.tool.tool), ["send_message", "send_file"])
        XCTAssertEqual(FakeMCPServer.calls(log), ["list_chats {}"])
        let status = controller.handleConnectorRequest(.init("connectors_list"))
        XCTAssertEqual(status.data.object?["connectors"]?.array?.first?.object?["access"]?.string, "ask_before_sending")
        let saved = SourcesController(directory: controller.fileURL.deletingLastPathComponent(), classifier: nil)
        saved.loadIfNeeded()
        XCTAssertEqual(saved.record(id)?.access, .askBeforeSending)
        XCTAssertEqual(saved.liveClientCount, 0)
        _ = try await live.call(try XCTUnwrap(live.tools.last), media)
        for (name, args) in [("send_message", message), ("send_file", file),
                             ("download_media", .object(["chat": .string("x"), "path": .string("/tmp")]))] {
            do {
                _ = try await controller.callRead(sourceID: id, tool: name, arguments: args)
                XCTFail("Unapproved action \(name)")
            } catch let error as MCPError { XCTAssertEqual(error, .notAllowed) }
        }
        let send = try XCTUnwrap(live.send)
        _ = try await send(live.sends[0], message)
        _ = try await send(live.sends[1], file)
        XCTAssertEqual(FakeMCPServer.calls(log).map { $0.split(separator: " ").first.map(String.init) ?? "" },
                       ["list_chats", "download_media", "send_message", "send_file"])
        await controller.setAccess(.readOnly, id: id)
        XCTAssertTrue(controller.agentCatalog()?.sends.isEmpty == true)
        do {
            _ = try await live.call(try XCTUnwrap(live.tools.last), media)
            XCTFail("The old download capability was revoked")
        } catch let error as MCPError { XCTAssertEqual(error, .notAllowed) }
        await controller.setAccess(.askBeforeSending, id: id)
        do {
            _ = try await send(live.sends[0], message)
            XCTFail("An old pending send cannot survive a change of access")
        } catch let error as MCPError { XCTAssertEqual(error, .notAllowed) }
        await controller.setAccess(.off, id: id)
        XCTAssertNil(controller.agentCatalog())
        XCTAssertEqual(FakeMCPServer.calls(log).count, 4)
    }

    func testOldConnectedTelegramHasReadsWithoutReapprovalAndOffStaysOff() async throws {
        let (controller, id, log, _) = try await fixture()
        var record = try XCTUnwrap(controller.record(id))
        for tool in record.readTools { record.decisions[tool.name]?.needsReview = true }
        record.decisions["send_message"]?.toolClass = .read
        record.decisions["send_message"]?.origin = .user
        var off = record
        off.id = "disabled"
        off.enabled = false
        let legacy = try JSONEncoder().encode([record, off])
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("askBeforeSending"))
        try legacy.write(to: controller.fileURL)
        let restored = SourcesController(directory: controller.fileURL.deletingLastPathComponent(), classifier: nil)
        let catalog = try XCTUnwrap(restored.agentCatalog())
        XCTAssertEqual(restored.record(id)?.access, .readOnly)
        XCTAssertEqual(restored.record(off.id)?.access, .off)
        XCTAssertEqual(catalog.tools.map(\.tool), ["list_chats", "read_messages", "search_messages"])
        XCTAssertTrue(catalog.sends.isEmpty)
        XCTAssertEqual(restored.liveClientCount, 0)
        XCTAssertEqual(FakeMCPServer.calls(log), ["list_chats {}"])
    }

    func testMalformedSendResultIsNotAReceiptAndNeverReplays() async throws {
        let (controller, id, log, mode) = try await fixture()
        await controller.setAccess(.askBeforeSending, id: id)
        let catalog = try XCTUnwrap(controller.agentCatalog())
        let send = try XCTUnwrap(catalog.send)
        let item = try XCTUnwrap(catalog.sends.first { $0.tool.tool == "send_file" })
        for reply in ["telegram_missing_receipt", "telegram_bad_flag"] {
            FakeMCPServer.setMode(reply, file: mode)
            do {
                _ = try await send(item, file)
                XCTFail("Malformed receipt counted as a send")
            } catch let error as MCPError { XCTAssertEqual(error, .invalidResponse) }
        }
        XCTAssertEqual(FakeMCPServer.calls(log).filter { $0.hasPrefix("send_file ") }.count, 2)
    }

    func testNewSchemaAndUnexpectedArgumentsInvalidateSend() async throws {
        let (controller, id, log, mode) = try await fixture()
        await controller.setAccess(.askBeforeSending, id: id)
        await controller.stop(id)
        let catalog = try XCTUnwrap(controller.agentCatalog())
        let send = try XCTUnwrap(catalog.send)
        let item = try XCTUnwrap(catalog.sends.first)
        var hidden = try XCTUnwrap(message.object)
        hidden["forward_to"] = .string("@another")
        do {
            _ = try await send(item, .object(hidden))
            XCTFail("No hidden arguments")
        } catch let error as MCPError { XCTAssertEqual(error, .notAllowed) }
        FakeMCPServer.setMode("telegram_changed", file: mode)
        do {
            _ = try await send(item, message)
            XCTFail("Changed payload contract needs a new request")
        } catch let error as MCPError { XCTAssertEqual(error, .notAllowed) }
        XCTAssertEqual(FakeMCPServer.calls(log), ["list_chats {}"])
    }

    func testUnsupportedServerCannotAcquireMessagingAccessByName() {
        var record = SourceRecord(id: "example", name: "Telegram", kind: .custom,
                                  transport: .http(url: "https://example.invalid"))
        record.tools = [MCPToolInfo(name: "send_message", description: "", readOnlyHint: true)]
        record.access = .askBeforeSending
        XCTAssertEqual(record.access, .readOnly)
        XCTAssertFalse(record.supportsSending)
        XCTAssertTrue(record.sendTools.isEmpty)
        XCTAssertFalse(ConnectorAction.file.accepts(.object(["chat": .string("A"), "path": .string("relative")])))
        XCTAssertFalse(ConnectorAction.message.accepts(.object(["chat": .string("A\nB"), "text": .string("x")])))
        XCTAssertFalse(ConnectorAction.message.accepts(.object(["chat": .string("A"), "text": .string("x"),
                                                               "reply_to": .number(5.5)])))
    }
}
