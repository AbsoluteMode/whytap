import XCTest
@testable import Sidekey

final class SlackConnectorTransportTests: XCTestCase {
    private let message: MCPValue = .object(["channel": .string("C98765"), "text": .string("A+B & привет\nsecond line")])

    private func transport(token: @escaping @Sendable () async throws -> String = { "test-credential" }) -> SlackConnectorTransport {
        StubURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        addTeardownBlock { StubURLProtocol.reset() }
        return SlackConnectorTransport(token: token, configuration: configuration)
    }

    private func connected() async throws -> MCPClient {
        let client = MCPClient(transport: transport())
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://slack.com/api/auth.test")
            return (200, [:], Data(#"{"ok":true,"user_id":"U123","team_id":"T123"}"#.utf8))
        }
        try await client.connect(timeout: 5)
        return client
    }

    func testDestinationShowsVerifiedSenderAndRecipientWithoutPosting() async throws {
        let slack = transport()
        let client = MCPClient(transport: slack)
        StubURLProtocol.handler = { request in
            switch request.url?.lastPathComponent {
            case "auth.test": return (200, [:], Data(#"{"ok":true,"user_id":"U123","user":"sam","team":"Mobile"}"#.utf8))
            case "conversations.info":
                let direct = String(decoding: StubURLProtocol.capturedBodies.last ?? Data(), as: UTF8.self).contains("D123")
                let body = direct ? #"{"ok":true,"channel":{"id":"D123","user":"U456"}}"#
                                  : #"{"ok":true,"channel":{"id":"C123","name":"support"}}"#
                return (200, [:], Data(body.utf8))
            case "users.info": return (200, [:], Data(#"{"ok":true,"user":{"id":"U456","name":"sally"}}"#.utf8))
            default: XCTFail("Unexpected request"); throw MCPError.notAllowed
            }
        }
        try await client.connect(timeout: 5)
        let channel = try await client.slackDestination("C123", lease: SourceLease())
        let dm = try await client.slackDestination("D123", lease: SourceLease())
        XCTAssertEqual(channel, "#support (C123)\nsam · Mobile")
        XCTAssertEqual(dm, "@sally (D123)\nsam · Mobile")
        do {
            _ = try await client.slackDestination("C999", lease: SourceLease())
            XCTFail("Must reject a mismatched Slack ID")
        } catch { XCTAssertEqual(error as? MCPError, .invalidResponse) }
        await client.close()
    }

    func testInitializationRejectsBotOrExpiredUserToken() async throws {
        let failures: [(String, Int)] = [
            (#"{"ok":true,"user_id":"U123","bot_id":"B123"}"#, 403),
            (#"{"ok":false,"error":"token_expired"}"#, 401)
        ]
        for (body, status) in failures {
            let client = MCPClient(transport: transport())
            StubURLProtocol.handler = { _ in (200, [:], Data(body.utf8)) }
            do {
                try await client.connect(timeout: 5)
                XCTFail("Invalid Slack account connected")
            } catch let error as MCPError { XCTAssertEqual(error, .unauthorized(status: status)) }
            XCTAssertEqual(StubURLProtocol.capturedRequests.count, 1)
            await client.close()
        }
    }

    func testReadCatalogSearchPrivateFieldsAndRedaction() async throws {
        let client = try await connected()
        let (tools, _) = try await client.listTools(timeout: 5)
        XCTAssertEqual(tools.filter { $0.readOnlyHint == true }.map(\.name),
                       ["list_conversations", "get_history", "get_replies", "get_user", "search_messages"])
        XCTAssertEqual(tools.filter { $0.readOnlyHint == false }.map(\.name), ["slack_post_message"])
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://slack.com/api/assistant.search.context")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-credential")
            let body = String(decoding: StubURLProtocol.capturedBodies.last ?? Data(), as: UTF8.self)
            let fields = URLComponents(string: "?" + body)?.queryItems
            XCTAssertTrue(body.contains("%2B"))
            XCTAssertEqual(fields?.first { $0.name == "query" }?.value, "why+tap & in:design")
            XCTAssertEqual(fields?.first { $0.name == "channel_types" }?.value, "public_channel,private_channel,im,mpim")
            return (200, [:], Data("""
            {"ok":true,"results":{"messages":[{"author_user_id":"U123","channel_id":"C98765",
             "content":"use test-credential","message_ts":"120.001","permalink":"https://example.invalid/link",
             "attachments":[{"text":"private-extra"}]}]},"response_metadata":{"next_cursor":"page2"}}
            """.utf8))
        }
        let result = try await client.callListed("search_messages", arguments: .object(["query": .string("why+tap & in:design")]),
                                                 timeout: 5, maxCharacters: 1000)
        XCTAssertFalse(result.isError)
        XCTAssertTrue(result.text.contains("https://example.invalid/link"))
        XCTAssertTrue(result.text.contains("page2"))
        XCTAssertFalse(result.text.contains("private-extra"))
        XCTAssertFalse(result.text.contains("test-credential"))
        await client.close()
    }

    func testListHistoryThreadAndUser() async throws {
        let client = try await connected()
        StubURLProtocol.handler = { request in
            let body: String
            switch request.url?.lastPathComponent {
            case "conversations.list": body = #"{"ok":true,"channels":[{"id":"D123","user":"U123","topic":"hidden"}]}"#
            case "conversations.history", "conversations.replies":
                body = #"{"ok":true,"messages":[{"user":"U123","text":"abc","ts":"12.34","files":["hidden"]}]}"#
            case "users.info": body = #"{"ok":true,"user":{"id":"U123","name":"alice","profile":{"phone":"hidden"}}}"#
            default: XCTFail(); throw MCPError.notAllowed
            }
            return (200, [:], Data(body.utf8))
        }
        let calls: [(String, [String: String])] = [
            ("list_conversations", ["cursor": "abc+def="]), ("get_history", ["channel": "D123"]),
            ("get_replies", ["channel": "D123", "ts": "12.34"]), ("get_user", ["user": "U123"])
        ]
        for (name, args) in calls {
            let result = try await client.callListed(name, arguments: .object(args.mapValues(MCPValue.string)),
                                                     timeout: 5, maxCharacters: 1000)
            XCTAssertTrue(result.text.contains("U123"))
            XCTAssertFalse(result.text.contains("hidden"))
        }
        XCTAssertEqual(StubURLProtocol.capturedRequests.count, 5)
        await client.close()
    }

    func testApprovedPostUsesOnlyValidatedChannelAndText() async throws {
        let client = try await connected()
        let (tools, epoch) = try await client.listTools(timeout: 5)
        let post = try XCTUnwrap(tools.first { $0.name == "slack_post_message" })
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://slack.com/api/chat.postMessage")
            XCTAssertEqual(request.httpMethod, "POST")
            return (200, [:], Data(#"{"ok":true,"channel":"C98765","ts":"123.45","message":{"text":"ignored"}}"#.utf8))
        }
        let result = try await client.callTool(post.name, arguments: message, timeout: 5, maxCharacters: 500,
                                               lease: SourceLease(), epoch: epoch, expectedPin: post.pinHash,
                                               requireSendReceipt: true)
        XCTAssertFalse(result.isError)
        XCTAssertEqual(result.text, #"{"channel":"C98765","ts":"123.45"}"#)
        let body = try MCPValue.decode(XCTUnwrap(StubURLProtocol.capturedBodies.last))
        XCTAssertEqual(body["channel"], message["channel"])
        XCTAssertEqual(body["text"], message["text"])
        XCTAssertEqual(body["mrkdwn"], .bool(false))
        XCTAssertEqual(body["unfurl_media"], .bool(false))
        XCTAssertEqual(body["unfurl_links"], .bool(false))
        XCTAssertEqual(StubURLProtocol.capturedRequests.count, 2)
        await client.close()
    }

    func testBadDestinationExtraArgumentsOrMissingTextCannotSend() async throws {
        let client = try await connected()
        let invalid: [[String: String]] = [
            ["channel":"#secret", "text":"x"], ["channel":"U123", "text":"x"],
            ["channel":"C123\n", "text":"x"], ["channel":"C123", "text":"  "],
            ["channel":"C123", "text":"x", "blocks":"hidden"], ["channel":"C123"]
        ]
        for args in invalid {
            do {
                _ = try await client.callListed("slack_post_message", arguments: .object(args.mapValues(MCPValue.string)),
                                                timeout: 5, maxCharacters: 1000)
                XCTFail("Unsafe post accepted")
            } catch let error as MCPError { XCTAssertEqual(error, .notAllowed) }
        }
        XCTAssertEqual(StubURLProtocol.capturedRequests.count, 1)
        await client.close()
    }

    func testRevokedDuringRefreshAndClosedTransportCannotSend() async throws {
        let lease = SourceLease()
        let transport = transport { lease.revoke(); return "test-credential" }
        try await transport.start { _ in XCTFail() }
        let call = try MCPValue.object(["id": .number(1), "method": .string("tools/call"),
                                        "params": .object(["name": .string("slack_post_message"), "arguments": message])]).encoded()
        do {
            try await transport.send(call, responseID: 1, deadline: Date().addingTimeInterval(5), authorize: { lease.isValid })
            XCTFail()
        } catch let error as MCPError { XCTAssertEqual(error, .notAllowed) }
        await transport.close()
        do {
            try await transport.send(call, responseID: 1, deadline: Date().addingTimeInterval(5))
            XCTFail()
        } catch let error as MCPError { XCTAssertEqual(error, .notConnected) }
        XCTAssertTrue(StubURLProtocol.capturedRequests.isEmpty)
    }

    func testNoSuccessOnErrorMismatchedOrMissingReceiptAndNeverRetry() async throws {
        let client = try await connected()
        let failures: [(Int, String, MCPError)] = [
            (200, #"{"ok":false,"error":"token_revoked"}"#, .unauthorized(status: 401)),
            (200, #"{"ok":false,"error":"private server detail"}"#, .server(code: -32000, message: "Slack declined the request.")),
            (200, #"{"ok":true,"channel":"C98765"}"#, .invalidResponse),
            (200, #"{"ok":true,"channel":"D888","ts":"123.45"}"#, .invalidResponse),
            (307, "redirect", .redirectRefused), (429, "rate limited", .httpStatus(429))
        ]
        for (status, body, expected) in failures {
            StubURLProtocol.handler = { _ in (status, [:], Data(body.utf8)) }
            do {
                _ = try await client.callListed("slack_post_message", arguments: message, timeout: 5, maxCharacters: 1000)
                XCTFail("Failed command counted as successful")
            } catch let error as MCPError { XCTAssertEqual(error, expected) }
        }
        XCTAssertEqual(StubURLProtocol.capturedRequests.count, 1 + failures.count)
        await client.close()
    }
}
