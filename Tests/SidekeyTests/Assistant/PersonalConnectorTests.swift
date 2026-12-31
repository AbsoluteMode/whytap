import XCTest
@testable import Sidekey

@MainActor
final class PersonalConnectorTests: XCTestCase {
    private let box = InMemoryTokenStore.Box()
    private var keys: ProviderKeyStore { ProviderKeyStore(makeStore: { [box] in InMemoryTokenStore(account: $0, box: box) }) }

    private func fixture() -> SourcesController {
        StubURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let controller = SourcesController(enabled: true, directory: dir, keys: keys, classifier: nil, session: session)
        controller.signIn = { _, _ in
            ConnectorOAuthToken(accessToken: "example-access", refreshToken: "example-refresh", expiresAt: nil,
                                clientID: "example-client", clientSecret: "example-secret")
        }
        addTeardownBlock { @MainActor in
            await controller.stopAll()
            session.invalidateAndCancel()
            StubURLProtocol.reset()
            try? FileManager.default.removeItem(at: dir)
        }
        return controller
    }

    private func finishCheck(_ controller: SourcesController) async throws -> SourceRecord {
        let id = try XCTUnwrap(controller.sources.first?.id)
        for _ in 0..<300 where controller.statuses[id] == .connecting {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let source = try XCTUnwrap(controller.record(id))
        XCTAssertFalse(source.neverConnected, "\(String(describing: controller.statuses[id]))")
        return source
    }

    private func serve(_ tools: [[String: Any]], text: String = "example-access") {
        StubURLProtocol.handler = { _ in
            let data = try XCTUnwrap(StubURLProtocol.capturedBodies.last)
            let rpc = try MCPValue.decode(data)
            guard let id = rpc["id"]?.int else { return (202, [:], Data()) }
            let result: [String: Any]
            switch rpc["method"]?.string {
            case "initialize": result = ["protocolVersion": "2025-06-18", "capabilities": [:]]
            case "server/discover":
                let meta = rpc["params"]?["_meta"]
                guard meta?["io.modelcontextprotocol/protocolVersion"] == .string("2026-07-28"),
                      meta?["io.modelcontextprotocol/clientCapabilities"]?["elicitation"]?["form"] == .object([:]) else {
                    let error: [String: Any] = ["code": -32602, "message": "Missing Workspace client metadata"]
                    return (200, ["Content-Type": "application/json"],
                            try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "error": error]))
                }
                result = ["capabilities": [:]]
            case "tools/list": result = ["tools": tools]
            default: result = ["resultType": "complete", "content": [["type": "text", "text": text]]]
            }
            return (200, ["Content-Type": "application/json"],
                    try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result]))
        }
    }

    func testBrowserIsBoundToOneLoginAndNeverRetriedOrSavedAfterFailure() async throws {
        let controller = fixture()
        let selected = ConnectorBrowser(applicationURL: URL(fileURLWithPath: "/Applications/Fixture.app"))
        var attempts: [ConnectorBrowser] = []
        controller.signIn = { _, browser in
            attempts.append(browser)
            throw ConnectorOAuthError.browser
        }
        do {
            try await controller.connectService(.gmail, clientID: "desktop", clientSecret: "fixture", browser: selected)
            XCTFail("A failed launch must leave the connector unconfigured")
        } catch ConnectorOAuthError.browser {}
        XCTAssertEqual(attempts, [selected])
        do {
            try await controller.connectService(.linear)
            XCTFail("A second login must not reuse the failed browser selection")
        } catch ConnectorOAuthError.browser {}
        XCTAssertEqual(attempts, [selected, .system])
        XCTAssertTrue(controller.sources.isEmpty)
    }

    func testAccessNeverFallsThroughToReadsAndRevokesOldApprovals() async throws {
        let controller = fixture()
        serve([["name": "list_issues", "description": "Search example-refresh"],
               ["name": "unknown", "annotations": ["readOnlyHint": true]],
               ["name": "delete_issue", "annotations": ["readOnlyHint": true]],
               ["name": "save_issue", "inputSchema": ["type": "object",
                   "properties": ["team": ["type": "string"], "title": ["type": "string"], "id": ["type": "string"]]]]])
        try await controller.connectService(.linear, label: "Work")
        let record = try await finishCheck(controller)
        XCTAssertEqual(record.access, .readOnly)
        XCTAssertEqual(record.readTools.map(\.name), ["list_issues"])
        XCTAssertTrue(record.sendTools.isEmpty)
        XCTAssertEqual(StubURLProtocol.capturedRequests.count, 3, "No proof read during setup")
        let manifest = try String(contentsOf: controller.fileURL, encoding: .utf8)
        for secret in ["example-access", "example-refresh", "example-client", "example-secret"] {
            XCTAssertFalse(manifest.contains(secret))
        }
        let result = try await controller.callRead(sourceID: record.id, tool: "list_issues", arguments: .object([:]))
        XCTAssertFalse(result.text.contains("example-access"))
        let args: MCPValue = .object(["team": .string("demo"), "title": .string("Example")])
        await controller.setAccess(.askBeforeSending, id: record.id)
        let catalog = try XCTUnwrap(controller.agentCatalog())
        let item = try XCTUnwrap(catalog.sends.first)
        XCTAssertEqual(item.service, .linear)
        XCTAssertEqual(item.tool.sourceName, "Linear · Work")
        let send = try XCTUnwrap(catalog.send)
        let count = StubURLProtocol.capturedRequests.count
        do {
            _ = try await controller.callRead(sourceID: record.id, tool: "save_issue", arguments: args)
            XCTFail("A write must not enter through a read")
        } catch { XCTAssertEqual(error as? MCPError, .notAllowed) }
        do {
            _ = try await send(item, .object(["id": .string("existing"), "team": .string("A"), "title": .string("new")]))
            XCTFail("Updating an existing issue is outside this action")
        } catch { XCTAssertEqual(error as? MCPError, .notAllowed) }
        XCTAssertEqual(StubURLProtocol.capturedRequests.count, count)
        serve([], text: #"{"id":"example-id","identifier":"TEST-1"}"#)
        _ = try await send(item, args)
        XCTAssertEqual(StubURLProtocol.capturedRequests.count, count + 1)
        XCTAssertEqual(try MCPValue.decode(XCTUnwrap(StubURLProtocol.capturedBodies.last))["params"]?["arguments"], args)
        XCTAssertTrue(StubURLProtocol.capturedRequests.allSatisfy {
            $0.url == ConnectorService.linear.endpoint && $0.value(forHTTPHeaderField: "Authorization") == "Bearer example-access"
        })
        await controller.setAccess(.readOnly, id: record.id)
        await controller.setAccess(.askBeforeSending, id: record.id)
        do { _ = try await send(item, args); XCTFail("Old grants expire") }
        catch { XCTAssertEqual(error as? MCPError, .notAllowed) }
        XCTAssertEqual(StubURLProtocol.capturedRequests.count, count + 1)
        await controller.remove(record.id)
        XCTAssertTrue(box.with { $0.isEmpty })
        XCTAssertNil(controller.agentCatalog())
    }

    func testCheckAgainRestoresGmailToolsFromSavedSignInWithoutReadingMail() async throws {
        let controller = fixture()
        // Previous builds saved OAuth before the first server/discover was rejected.
        let endpoint = try XCTUnwrap(ConnectorService.gmail.endpoint)
        let saved = SourceRecord(id: "gmail", name: "Gmail", kind: .custom,
                                 transport: .http(url: endpoint.absoluteString), service: .gmail)
        let token = ConnectorOAuthToken(accessToken: "fixture-access", refreshToken: "fixture-refresh",
                                        expiresAt: nil, clientID: "desktop", clientSecret: "fixture")
        try ConnectorCredentials(keys: keys).save(token, id: saved.id, service: .gmail)
        try FileManager.default.createDirectory(at: controller.fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode([saved]).write(to: controller.fileURL)
        controller.signIn = { _, _ in
            XCTFail("Check again must reuse the saved sign-in")
            throw ConnectorOAuthError.denied
        }
        serve([["name": "search_threads"], ["name": "get_message"],
               ["name": "unknown", "annotations": ["readOnlyHint": true]],
               ["name": "send_message", "inputSchema": ["type": "object", "properties": [
                   "subject": ["type": "string"], "body": ["type": "string"],
                   "to": ["type": "array", "items": ["type": "string"]]]]]])
        controller.loadIfNeeded()
        XCTAssertEqual(controller.statuses[saved.id], .notChecked)
        XCTAssertNil(controller.agentCatalog())
        XCTAssertTrue(StubURLProtocol.capturedRequests.isEmpty)

        await controller.check(saved.id)
        let source = try await finishCheck(controller)
        XCTAssertEqual(source.access, .readOnly)
        XCTAssertTrue(source.supportsSending, "The service offers sending but the user has not enabled it")
        let catalog = try XCTUnwrap(controller.agentCatalog())
        XCTAssertEqual(catalog.tools.map(\.tool), ["search_threads", "get_message"])
        XCTAssertTrue(catalog.sends.isEmpty)
        let requests = StubURLProtocol.capturedRequests
        XCTAssertEqual(requests.compactMap { $0.value(forHTTPHeaderField: "Mcp-Method") }, ["server/discover", "tools/list"])
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests.allSatisfy {
            $0.url == endpoint && $0.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-access"
        })
    }

    func testWorkspaceHTTPUsesStatelessHeadersAndMasksSecrets() async throws {
        let controller = fixture()
        serve([["name": "list_events"], ["name": "create_event", "annotations": ["readOnlyHint": true]]])
        try await controller.connectService(.googleCalendar)
        let record = try await finishCheck(controller)
        XCTAssertFalse(record.supportsSending)
        XCTAssertEqual(record.readTools.map(\.name), ["list_events"])
        _ = try await controller.callRead(sourceID: record.id, tool: "list_events", arguments: .object([:]))
        let requests = StubURLProtocol.capturedRequests
        XCTAssertEqual(requests.compactMap { $0.value(forHTTPHeaderField: "Mcp-Method") },
                       ["server/discover", "tools/list", "tools/call"])
        XCTAssertTrue(requests.allSatisfy {
            $0.url == ConnectorService.googleCalendar.endpoint && !$0.httpShouldHandleCookies &&
                $0.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2026-07-28"
        })
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "Mcp-Name"), "list_events")
    }

    func testRevokedCredentialCannotBeMovedToAnotherServiceOrRestoredByRefresh() async throws {
        let begin = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let credentials = ConnectorCredentials(keys: keys) { token, _ in
            begin.continuation.yield(())
            for await _ in resume.stream { break }
            return token
        }
        let token = ConnectorOAuthToken(accessToken: "old-access", refreshToken: "old-refresh",
                                        expiresAt: .distantPast, clientID: "demo", clientSecret: nil)
        try credentials.save(token, id: "example", service: .notion)
        XCTAssertFalse(credentials.contains("example", .jira))
        let mask = credentials.mask("example", .notion)
        let pending = Task { try await credentials.bearer("example", .notion, mask: mask) }
        for await _ in begin.stream { break }
        try credentials.remove("example", .notion)
        resume.continuation.finish()
        do { _ = try await pending.value; XCTFail("Removed while refreshing") }
        catch { XCTAssertEqual(error as? MCPError, .cancelled) }
        XCTAssertTrue(box.with { $0.isEmpty })
    }

    func testRotatedValuesStayMaskedAndRefreshIsCoalesced() async throws {
        let credentials = ConnectorCredentials(keys: keys) { token, _ in
            try await Task.sleep(nanoseconds: 5_000_000)
            return ConnectorOAuthToken(accessToken: UUID().uuidString, refreshToken: "new-refresh", expiresAt: .distantFuture,
                                       clientID: token.clientID, clientSecret: nil)
        }
        try credentials.save(.init(accessToken: "old-access", refreshToken: "old-refresh", expiresAt: .distantPast,
                                   clientID: "demo", clientSecret: nil), id: "a", service: .linear)
        let mask = credentials.mask("a", .linear)
        async let first = credentials.bearer("a", .linear, mask: mask)
        async let second = credentials.bearer("a", .linear, mask: mask)
        let result = try await (first, second)
        XCTAssertEqual(result.0, result.1)
        for value in ["old-access", "old-refresh", "new-refresh", result.0] {
            XCTAssertFalse(mask(value).contains(value))
        }
    }

    func testCreationRequiresEvidence() {
        func receipt(_ service: ConnectorService, _ body: String) -> Bool {
            service.hasCreationReceipt(.object(["content": .array([.object(["type": .string("text"), "text": .string(body)])])]))
        }
        XCTAssertTrue(receipt(.jira, #"{"key":"TASK-1"}"#))
        XCTAssertFalse(receipt(.linear, "[Failed](https://linear.app/team/issue/ABC-123/title)"))
        XCTAssertFalse(receipt(.linear, "[Failed](https://example.invalid/team/issue/ABC-123)"))
        XCTAssertTrue(receipt(.linear, #"{"identifier":"T-12"}"#))
        XCTAssertTrue(receipt(.notion, #"{"pages":[{"id":"aba16246-a070-4894-afbb-46527487c9dc"}]}"#))
        for service in [ConnectorService.jira, .notion, .linear] {
            XCTAssertFalse(receipt(service, ""))
            XCTAssertFalse(receipt(service, #"{"status":"failed","id":"request-id","key":"TEST-1","identifier":"T-1"}"#))
            XCTAssertFalse(receipt(service, #"{"error":"not allowed","id":"request-id"}"#))
            XCTAssertFalse(receipt(service, "Connection failed"))
        }
    }

    func testOnlyOneExplicitOperationPerService() throws {
        let examples: [(ConnectorService, String, String)] = [
            (.linear, "save_issue", #"{"team":"A","title":"Task","id":"1"}"#),
            (.linear, "save_issue", #"{"team":"A","title":"Task","priority":9}"#),
            (.jira, "createJiraIssue", #"{"cloudId":"s","projectKey":"P","issueTypeName":"Bug","summary":"A","fields":{}}"#),
            (.notion, "notion-create-pages", #"{"parent":{"page_id":"id"},"pages":[{"properties":{"title":"A"}},{"properties":{"title":"B"}}]}"#),
            (.gmail, "send_message", #"{"chat":"me","text":"Not an email"}"#),
            (.slack, "slack_post_message", ##"{"channel":"#general","text":"No ID"}"##),
            (.googleCalendar, "send_message", #"{"chat":"a","text":"b"}"#)
        ]
        for (service, tool, input) in examples {
            XCTAssertFalse(service.acceptsAction(tool, arguments: try MCPValue.decode(Data(input.utf8))))
            XCTAssertFalse(service.canRead(.init(name: tool, description: "", readOnlyHint: true)))
        }
    }
}
