import XCTest
@testable import Sidekey

final class LLMFeatureReasoningTests: XCTestCase {
    private var session: URLSession!
    private let refusals = SmartReasoningRefusals()

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        session = URLSession(configuration: config)
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST", "Explicit reasoning must not fetch the Auto catalog")
            let reply = request.url?.lastPathComponent == "messages"
                ? #"{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}"#
                : #"{"choices":[{"message":{"content":"ok"}}]}"#
            return (200, [:], Data(reply.utf8))
        }
    }

    override func tearDown() {
        session.invalidateAndCancel()
        StubURLProtocol.reset()
        super.tearDown()
    }

    private func send(_ endpoint: OpenAICompatibleLLMEndpoint, model: String, level: String,
                      profile: OpenRouterLLMClient.Profile) async throws -> [String: Any] {
        var selected = endpoint
        selected.reasoningEffort = level
        let client = OpenRouterLLMClient(session: session, profile: profile, reasoningRefusals: refusals,
                                         usageSink: { _ in }, diagnostics: { _ in })
        _ = try await client.complete(endpoint: selected, model: model, messages: [.init(role: "user", content: "test")])
        let data = try XCTUnwrap(StubURLProtocol.capturedBodies.last)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testExplicitEffortOverridesAutoAndItsRefusalCacheAcrossProfiles() async throws {
        refusals.record(.openAI, model: "gpt-6.2-sol")
        refusals.record(.anthropic, model: "claude-sonnet-5-5")
        for profile in [OpenRouterLLMClient.Profile.standard, .dictation, .smart] {
            let openAI = try await send(.openAI(apiKey: "test", priority: true), model: "gpt-6.2-sol",
                                        level: "high", profile: profile)
            XCTAssertEqual(openAI["reasoning_effort"] as? String, "high")
            XCTAssertEqual(openAI["service_tier"] as? String, "priority")
            XCTAssertNil(openAI["reasoning"])

            let anthropic = try await send(.anthropic(apiKey: "test"), model: "claude-sonnet-5-5",
                                           level: "medium", profile: profile)
            XCTAssertEqual(anthropic["output_config"] as? [String: String], ["effort": "medium"])
            XCTAssertNil(anthropic["thinking"])
            XCTAssertNil(anthropic["service_tier"])

            let router = try await send(.openRouter(apiKey: "test", priority: true), model: "test/model",
                                        level: "low", profile: profile)
            XCTAssertEqual(router["reasoning"] as? [String: String], ["effort": "low"])
            XCTAssertEqual(router["service_tier"] as? String, "priority")
            XCTAssertNil(router["reasoning_effort"])

            let off = try await send(.openRouter(apiKey: "test", provider: "pin"), model: "test/model",
                                     level: "none", profile: profile)
            XCTAssertEqual(off["reasoning"] as? [String: Bool], ["enabled": false])
            XCTAssertEqual((off["provider"] as? [String: Any])?["order"] as? [String], ["pin"])
        }
        XCTAssertEqual(StubURLProtocol.capturedRequests.count, 12)
    }

    func testRefusedExplicitChoiceIsNeverRetriedWithoutIt() async throws {
        let cases: [(OpenAICompatibleLLMEndpoint, String, Int)] = [
            (.openAI(apiKey: "test"), "gpt-6.2-sol", 400),
            (.anthropic(apiKey: "test"), "claude-sonnet-5-5", 422)
        ]
        for (endpoint, model, status) in cases {
            StubURLProtocol.reset()
            StubURLProtocol.handler = { _ in (status, [:], Data()) }
            do {
                _ = try await send(endpoint, model: model, level: "high", profile: .smart)
                XCTFail("Expected provider refusal")
            } catch let error as OpenRouterLLMError {
                switch (status, error) {
                case (422, .inputRejected), (400, .unexpectedStatus(400, _)): break
                default: XCTFail("Unexpected error")
                }
            }
            XCTAssertEqual(StubURLProtocol.capturedRequests.count, 1)
            XCTAssertFalse(refusals.contains(endpoint.textAPI, model: model))
        }
    }

    func testCustomServerReceivesNoReasoningFields() async throws {
        let custom = OpenAICompatibleLLMEndpoint.custom(baseURL: URL(string: "https://example.invalid")!, apiKey: nil)
        let json = try await send(custom, model: "gpt-6.2-sol", level: "high", profile: .smart)
        XCTAssertNil(json["reasoning"])
        XCTAssertNil(json["reasoning_effort"])
        XCTAssertNil(json["output_config"])
    }
}
