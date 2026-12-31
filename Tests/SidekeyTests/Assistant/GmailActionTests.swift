import Foundation
import XCTest
@testable import Sidekey

final class GmailActionTests: XCTestCase {
    @TaskLocal private static var inConnectingTurn = false

    private static let arguments: MCPValue = .object([
        "to": .array([.string("alex+work@example.com")]), "subject": .string("Friday"),
        "cc": .array([.string("team@example.com")]), "body": .string("Ready for review.\nСпасибо!")])
    private static let schema: MCPValue = .object([
        "type": .string("object"),
        "properties": .object([
            "to": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
            "subject": .object(["type": .string("string")]), "body": .object(["type": .string("string")]),
            "draftId": .object(["type": .string("string")])])])
    private static let challenge = MCPValue(any: [
        "resultType": "input_required", "requestState": "opaque-approval-state",
        "inputRequests": ["approval_choice": ["method": "elicitation/create", "params": [
            "mode": "form", "message": "**Friday**\nDelivered to Alex", "requestedSchema": [
                "type": "object", "required": ["approval_choice"], "properties": [
                    "approval_choice": ["type": "string", "title": "Approve this request?",
                                        "enum": ["DENY_ONCE", "ALLOW_TOOL_ALWAYS", "ALLOW_ONCE"],
                                        "enumNames": ["Don't allow", "Always allow", "Allow once"]]]]]]]])
    private static let sent = MCPValue(any: [
        "resultType": "complete", "content": [["type": "text", "text": "{\"id\":\"m12\",\"threadId\":\"t34\"}"]]])

    func testAcceptOnlyVisibleEmailFieldsAndPlainAddresses() throws {
        let arguments = Self.arguments
        let send = "send_message"
        XCTAssertTrue(GmailAction.matches(.init(name: send, description: "", inputSchema: Self.schema)))
        XCTAssertFalse(GmailAction.matches(.init(name: send, description: "", inputSchema: Self.schema, destructiveHint: true)))
        XCTAssertFalse(GmailAction.matches(.init(name: send, description: "")))
        XCTAssertTrue(GmailAction.accepts(send, arguments: arguments))
        XCTAssertFalse(GmailAction.accepts("forward", arguments: arguments))
        let fields = try XCTUnwrap(arguments.object)
        for (key, value) in [
            ("draftId", MCPValue.string("other")), ("includeSignature", .bool(true)), ("attachments", .array([])),
            ("htmlBody", .string("other")), ("subject", .string("Alex\r\nBcc: other@example.com")),
            ("to", .array([])), ("to", .string("alex@example.com")), ("cc", .array([.number(3)])),
            ("bcc", .array([.string("Alex <alex@example.com>")])),
            ("to", .array([.string("a@example.com,hidden@example.com")])),
            ("replyToMessageId", .string("id\nmore")), ("body", .string(""))] {
            var edited = fields
            edited[key] = value
            XCTAssertFalse(GmailAction.accepts(send, arguments: .object(edited)), key)
        }
    }

    func testListenerAnswersServerPingOutsideTheConnectingTurn() async throws {
        let pong = expectation(description: "Server ping handled after the initiating turn ended")
        let wire = Wire(results: [], onPong: {
            XCTAssertNil(GmailApproval.prompt)
            XCTAssertFalse(Self.inConnectingTurn)
            pong.fulfill()
        })
        let client = MCPClient(transport: wire, gmail: true)
        try await Self.$inConnectingTurn.withValue(true) {
            try await GmailApproval.$prompt.withValue({ _, _ in XCTFail("Unexpected approval"); return false }) {
                try await client.connect(timeout: 2)
                XCTAssertNotNil(GmailApproval.prompt)
                XCTAssertTrue(Self.inConnectingTurn)
            }
        }
        try wire.ping()
        await fulfillment(of: [pong], timeout: 2)
        await client.close()
    }

    func testStatelessApprovalResubmitsOnlyTheOriginalArgumentsWithOneTimeChoice() async throws {
        let wire = Wire(results: [Self.challenge, Self.sent])
        let result = try await GmailApproval.$prompt.withValue({ tool, preview in
            XCTAssertEqual(tool, "mcp__gmail__allow_once")
            XCTAssertFalse(preview.contains("opaque-approval-state"))
            XCTAssertFalse(preview.contains("Always allow"))
            XCTAssertTrue(preview.contains("Approve this request?"))
            XCTAssertTrue(preview.contains("alex+work@example.com"))
            return true
        }) { try await self.call(wire) }
        XCTAssertFalse(result.isError)
        let calls = wire.requests
        XCTAssertEqual(calls.compactMap { $0["method"]?.string }, ["server/discover", "tools/list", "tools/call", "tools/call"])
        XCTAssertEqual(wire.version, "2026-07-28")
        for request in calls {
            XCTAssertEqual(request["params"]?["_meta"]?["io.modelcontextprotocol/protocolVersion"], .string("2026-07-28"))
            XCTAssertEqual(request["params"]?["_meta"]?["io.modelcontextprotocol/clientCapabilities"]?["elicitation"]?["form"],
                           .object([:]))
        }
        let initial = try XCTUnwrap(calls.dropFirst(2).first?["params"])
        let resumed = try XCTUnwrap(calls.last?["params"])
        XCTAssertNil(initial["requestState"])
        XCTAssertNil(initial["inputResponses"])
        XCTAssertEqual(resumed["name"], .string("send_message"))
        XCTAssertEqual(resumed["arguments"], Self.arguments)
        XCTAssertEqual(resumed["requestState"], .string("opaque-approval-state"))
        XCTAssertEqual(resumed["inputResponses"]?["approval_choice"]?["content"]?["approval_choice"], .string("ALLOW_ONCE"))
        XCTAssertNotEqual(calls.dropFirst(2).first?["id"], calls.last?["id"])
    }

    func testRejectionResolvesAsDeclinedEvenIfAcknowledgementLost() async throws {
        let wire = Wire(results: [Self.challenge])
        do {
            _ = try await GmailApproval.$prompt.withValue({ _, _ in false }) { try await self.call(wire) }
            XCTFail("A rejected request should not succeed")
        } catch is ConnectorActionDeclined {}
        let params = try XCTUnwrap(wire.requests.last?["params"])
        XCTAssertEqual(params["inputResponses"]?["approval_choice"]?["content"]?["approval_choice"], .string("DENY_ONCE"))
    }

    func testReadRejectionUsesTheSameTerminalSignalAndNoPersistentPermission() async throws {
        let wire = Wire(results: [Self.challenge])
        do {
            _ = try await GmailApproval.$prompt.withValue({ tool, _ in
                XCTAssertEqual(tool, "mcp__google_calendar__allow_once")
                return false
            }) {
                try await self.call(wire, send: false, calendar: true, tool: "list_events")
            }
            XCTFail()
        } catch is ConnectorActionDeclined {}
        let response = wire.requests.last?["params"]?["inputResponses"]?["approval_choice"]?["content"]
        XCTAssertEqual(response?["approval_choice"], .string("DENY_ONCE"))
    }

    func testRevocationDuringHumanApprovalPreventsContinuation() async throws {
        let wire = Wire(results: [Self.challenge, Self.sent])
        let lease = SourceLease()
        do {
            _ = try await GmailApproval.$prompt.withValue({ _, _ in
                lease.revoke()
                return true
            }) { try await self.call(wire, lease: lease) }
            XCTFail()
        } catch let error as MCPError { XCTAssertEqual(error, .notAllowed) }
        XCTAssertEqual(wire.requests.count, 3)
    }

    func testMissingPromptOrUnrecognizedFormCannotBeAccepted() async throws {
        let wire = Wire(results: [Self.challenge])
        do { _ = try await call(wire); XCTFail() }
        catch let error as MCPError { XCTAssertEqual(error, .notAllowed) }
        XCTAssertEqual(wire.requests.count, 3)
        let malformed = try MCPValue.decode(Data(Self.challenge.canonicalJSON.replacingOccurrences(
            of: "ALLOW_ONCE", with: "ALLOW_AUDIENCE_ALWAYS").utf8))
        let noSingleUse = Wire(results: [malformed])
        do {
            _ = try await GmailApproval.$prompt.withValue({ _, _ in XCTFail(); return true }) { try await self.call(noSingleUse) }
            XCTFail()
        } catch let error as MCPError { XCTAssertEqual(error, .invalidResponse) }
        XCTAssertEqual(noSingleUse.requests.count, 3)
    }

    func testReadCannotSendAndAnIncompleteReceiptCannotSucceed() async throws {
        let wire = Wire(results: [Self.sent])
        do { _ = try await call(wire, send: false); XCTFail() }
        catch let error as MCPError { XCTAssertEqual(error, .notAllowed) }
        XCTAssertEqual(wire.requests.count, 2)
        let ambiguous = Wire(results: [MCPValue(any: ["resultType": "complete", "content": []])])
        do { _ = try await call(ambiguous); XCTFail() }
        catch let error as MCPError { XCTAssertEqual(error, .invalidResponse) }
        XCTAssertEqual(ambiguous.requests.count, 3)
        let noPrompt = Wire(results: [Self.sent])
        let result = try await call(noPrompt)
        XCTAssertFalse(result.isError)
        XCTAssertEqual(noPrompt.requests.count, 3)
    }

    func testCalendarUsesStatelessDiscoveryAndNoWriteAccess() async throws {
        let wire = Wire(results: [MCPValue(any: ["resultType": "complete", "content": [["type": "text", "text": "event"]]])])
        let answer = try await call(wire, send: false, calendar: true, tool: "list_events")
        XCTAssertEqual(answer.text, "event")
        XCTAssertEqual(wire.requests.first?["method"], .string("server/discover"))
        XCTAssertEqual(wire.requests.first?["params"]?["_meta"], GmailApproval.metadata)
        let write = Wire(results: [Self.sent])
        do { _ = try await call(write, calendar: true); XCTFail() }
        catch let error as MCPError { XCTAssertEqual(error, .notAllowed) }
        XCTAssertEqual(write.requests.count, 2)
    }

    private func call(_ wire: Wire, lease: SourceLease = SourceLease(), send: Bool = true,
                      calendar: Bool = false, tool: String = "send_message") async throws -> MCPToolResult {
        let client = MCPClient(transport: wire, gmail: !calendar, googleCalendar: calendar)
        try await client.connect(timeout: 2)
        let (tools, epoch) = try await client.listTools(timeout: 2)
        let pin = try XCTUnwrap(tools.first(where: { $0.name == tool })?.pinHash)
        do {
            let answer = try await client.callTool(tool, arguments: send ? Self.arguments : .object([:]), timeout: 2,
                                                   maxCharacters: 512, lease: lease, epoch: epoch,
                                                   expectedPin: pin, requireSendReceipt: send)
            await client.close()
            return answer
        } catch {
            await client.close()
            throw error
        }
    }

    private final class Wire: MCPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var handler: (@Sendable (MCPTransportEvent) -> Void)?
        private var all: [MCPValue] = []
        private var responses: [MCPValue]
        private(set) var version: String?
        var requests: [MCPValue] { lock.withLock { all } }

        private let onPong: (@Sendable () -> Void)?

        init(results: [MCPValue], onPong: (@Sendable () -> Void)? = nil) {
            responses = results
            self.onPong = onPong
        }
        func ping() throws {
            let deliver = lock.withLock { handler }
            let ping = MCPValue.object(["jsonrpc": .string("2.0"), "method": .string("ping"), "id": .string("check")])
            deliver?(.message(try ping.encoded()))
        }
        func start(onEvent: @escaping @Sendable (MCPTransportEvent) -> Void) async throws {
            lock.withLock { handler = onEvent }
        }
        func setProtocolVersion(_ version: String) { lock.withLock { self.version = version } }
        func close() async { lock.withLock { handler = nil } }

        func send(_ data: Data, responseID: Int?, deadline: Date, authorize: @escaping @Sendable () -> Bool) async throws {
            let value = try MCPValue.decode(data)
            guard authorize(), let id = value["id"] else { throw MCPError.notAllowed }
            if id == .string("check"), value["result"] == .object([:]) {
                onPong?()
                return
            }
            let result: MCPValue = try lock.withLock {
                all.append(value)
                switch value["method"]?.string {
                case "server/discover": return .object([:])
                case "tools/list":
                    return .object(["tools": .array([
                        .object(["name": .string("send_message"), "inputSchema": GmailActionTests.schema]),
                        .object(["name": .string("list_events")])])])
                case "tools/call" where !responses.isEmpty: return responses.removeFirst()
                default: throw MCPError.network
                }
            }
            let answer = try MCPValue.object(["id": id, "result": result, "jsonrpc": .string("2.0")]).encoded()
            let deliver = lock.withLock { handler }
            deliver?(.message(answer))
        }
    }
}
