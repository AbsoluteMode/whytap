import Foundation
import XCTest
@testable import Sidekey

@MainActor
final class LumiResponderTests: XCTestCase {
    private func fixture() throws -> (LumiResponder, AgentProviderStore, AIRoutingStore, ProviderKeyStore) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let connection = AgentProviderStore(defaults: defaults)
        let routing = AIRoutingStore(defaults: defaults)
        let catalog = ModelCatalogStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        let settings = AgentSettingsStore(defaults: defaults, routing: routing, catalogs: catalog)
        settings.allowActions = true
        settings.bypassMode = true
        let box = InMemoryTokenStore.Box()
        let keys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) })
        StubURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            StubURLProtocol.reset()
        }
        let responder = LumiResponder(connection: connection, settings: settings, routing: routing,
                                      keys: keys, configuration: configuration, usageSink: { _ in })
        return (responder, connection, routing, keys)
    }

    func testOnlyExplicitConnectionAndDedicatedAgentRouteCanSend() async throws {
        let (responder, connection, routing, keys) = try fixture()
        try keys.save("fixture", account: ProviderAccount.openAIKeychainAccount)
        routing.setRoute(.init(account: .openAI, model: "fixture"), for: .agent)
        XCTAssertNil(responder.routeID)
        await expectFailure(responder)
        connection.markConnected(.native)
        routing.setRoute(nil, for: .agent)
        await expectFailure(responder)
        routing.setRoute(.init(account: .anthropic, model: "another"), for: .agent)
        await expectFailure(responder)
        XCTAssertTrue(StubURLProtocol.capturedRequests.isEmpty)
    }

    func testTypedFollowUpUsesOnlyPriorPairsAndPinnedProviderEvenInBypassMode() async throws {
        let (responder, connection, routing, keys) = try fixture()
        connection.markConnected(.native)
        routing.setRoute(.init(account: .openRouter, model: "vendor/chat", provider: "chosen"), for: .agent)
        let original = try XCTUnwrap(responder.routeID)
        try keys.save("fixture-only", account: OpenRouterLLMKeyStore.account)
        StubURLProtocol.handler = { _ in
            let reply = #"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"  В пятницу. "}}]}"#
            return (200, [:], Data(reply.utf8))
        }
        let history = [LumiTurn(isUser: false, text: "Local notice"),
                       LumiTurn(isUser: true, text: "Что запланировали?"),
                       LumiTurn(isUser: false, text: "Демо.")]
        let answer = try await responder.reply(to: "  Когда? ", history: history)
        XCTAssertEqual(answer, "В пятницу.")
        XCTAssertEqual(StubURLProtocol.capturedRequests.map { $0.url?.host }, ["openrouter.ai"])
        let data = try XCTUnwrap(StubURLProtocol.capturedBodies.first)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("fixture-only"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "vendor/chat")
        XCTAssertNil(body["tools"])
        XCTAssertNil(body["tool_choice"])
        let provider = try XCTUnwrap(body["provider"] as? [String: Any])
        XCTAssertEqual(provider["only"] as? [String], ["chosen"])
        XCTAssertEqual(provider["allow_fallbacks"] as? Bool, false)
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.compactMap { $0["role"] }, ["system", "user", "assistant", "user"])
        XCTAssertEqual(messages.dropFirst().compactMap { $0["content"] }, ["Что запланировали?", "Демо.", "Когда?"])
        routing.setProvider("other", for: .agent)
        XCTAssertNotEqual(responder.routeID, original)
        connection.disconnect()
        XCTAssertNil(responder.routeID)
    }

    func testDirectProvidersUseOnlyTheSelectedCredentialAndPlainText() async throws {
        let (responder, connection, routing, keys) = try fixture()
        connection.markConnected(.native)
        try keys.save("fixture-a", account: ProviderAccount.openAIKeychainAccount)
        try keys.save("fixture-b", account: ProviderAccount.anthropicKeychainAccount)
        let fixtures: [(ProviderAccount, String, String)] = [
            (.openAI, "api.openai.com", #"{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"Yes."}]}]}"#),
            (.anthropic, "api.anthropic.com", #"{"stop_reason":"end_turn","content":[{"type":"thinking","thinking":"hidden"},{"type":"text","text":"Yes."}]}"#)
        ]
        for (account, host, response) in fixtures {
            StubURLProtocol.reset()
            routing.setRoute(.init(account: account, model: "fixture"), for: .agent)
            StubURLProtocol.handler = { _ in (200, [:], Data(response.utf8)) }
            let answer = try await responder.reply(to: "Ready?", history: [])
            XCTAssertEqual(answer, "Yes.")
            let request = try XCTUnwrap(StubURLProtocol.capturedRequests.first)
            XCTAssertEqual(request.url?.host, host)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), account == .openAI ? "Bearer fixture-a" : nil)
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), account == .anthropic ? "fixture-b" : nil)
            let data = try XCTUnwrap(StubURLProtocol.capturedBodies.first)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            if account == .openAI { XCTAssertEqual(body["store"] as? Bool, false) }
            XCTAssertNil(body["tools"])
        }
    }

    func testReplyToOwnMessageKeepsTheQuoteInTheUserRole() async throws {
        let (responder, connection, routing, keys) = try fixture()
        connection.markConnected(.native)
        routing.setRoute(.init(account: .openAI, model: "fixture"), for: .agent)
        try keys.save("fixture", account: ProviderAccount.openAIKeychainAccount)
        StubURLProtocol.handler = { _ in
            let reply = #"{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"Hi!"}]}]}"#
            return (200, [:], Data(reply.utf8))
        }
        let quote = LumiTurn(isUser: true, text: "Hello,\nthere.")
        _ = try await responder.reply(to: "Shorten this.", history: [quote])
        let data = try XCTUnwrap(StubURLProtocol.capturedBodies.first)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try XCTUnwrap(body["input"] as? [[String: String]])
        XCTAssertEqual(messages.compactMap { $0["role"] }, ["user"])
        let prompt = try XCTUnwrap(messages.last?["content"])
        XCTAssertTrue(prompt.contains("> Hello,\n> there."))
        XCTAssertTrue(prompt.hasSuffix("Shorten this."))
    }

    func testKeylessPrivateServerUsesItsExactModelAndRejectsToolCallsAndRawErrors() async throws {
        let (responder, connection, routing, _) = try fixture()
        connection.markConnected(.native)
        let server = routing.addServer(name: "Private", baseURL: "https://model.invalid/api/v1/")
        let name = "openrouter/local-model"
        routing.addModel(.init(name: name, kind: .llm, checked: true), toServer: server.id)
        routing.setRoute(.init(account: .server(server.id), model: name), for: .agent)
        XCTAssertFalse(try XCTUnwrap(responder.routeID).contains("model.invalid"))
        let fixtures = [
            #"{"choices":[{"finish_reason":"stop","message":{"content":"  "}}]}"#,
            #"{"choices":[{"finish_reason":"tool_calls","message":{"content":"Do not show","tool_calls":[{"id":"a","function":{"name":"run_command","arguments":"{}"}}]}}]}"#,
            #"{"error":{"message":"private provider details"}}"#
        ]
        for response in fixtures {
            StubURLProtocol.handler = { _ in (200, [:], Data(response.utf8)) }
            await expectFailure(responder)
        }
        XCTAssertEqual(StubURLProtocol.capturedRequests.count, fixtures.count)
        for request in StubURLProtocol.capturedRequests {
            XCTAssertEqual(request.url?.host, "model.invalid")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
        let data = try XCTUnwrap(StubURLProtocol.capturedBodies.first)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, name)
        XCTAssertNil(body["tools"])
    }

    func testHistoryKeepsOnlySixRecentCompleteExchangesWithinBudget() {
        var turns = (1...9).flatMap { [LumiTurn(isUser: true, text: "q\($0)"), LumiTurn(isUser: false, text: "a\($0)")] }
        let pairs = LumiResponder.recentPairs(turns)
        XCTAssertEqual(pairs.map(\.user), ["q4", "q5", "q6", "q7", "q8", "q9"])
        turns.append(.init(isUser: true, text: "unanswered"))
        XCTAssertEqual(LumiResponder.recentPairs(turns).last?.assistant, "a9")
        turns.append(.init(isUser: false, text: String(repeating: "•", count: 12_001)))
        XCTAssertTrue(LumiResponder.recentPairs(turns).isEmpty)
    }

    private func expectFailure(_ responder: LumiResponder) async {
        do {
            _ = try await responder.reply(to: "Question", history: [])
            XCTFail("Unexpected reply")
        } catch {
            XCTAssertTrue(["The Whytap Agent model isn’t available.", "Lumi couldn’t get a reply. Please try again."]
                .contains(error.localizedDescription))
        }
    }
}
