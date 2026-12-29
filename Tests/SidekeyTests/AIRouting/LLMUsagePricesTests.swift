import XCTest
@testable import Sidekey

final class LLMUsagePricesTests: XCTestCase {
    private let sol = "gpt-6.2-sol"
    private let usage: [String: Any] = [
        "prompt_tokens": 1_000, "completion_tokens": 100,
        "prompt_tokens_details": ["cached_tokens": 400, "cache_write_tokens": 200],
        "completion_tokens_details": ["reasoning_tokens": 80]
    ]

    func testCacheAndReasoningTokensAreNotCountedTwice() throws {
        let standard = try XCTUnwrap(OpenAITextPrices.cost(model: sol, tier: .standard, usage: usage))
        let priority = try XCTUnwrap(OpenAITextPrices.cost(model: sol + "-2026-12-01", tier: .priority, usage: usage))
        // 400 ordinary + 400 cached + 200 writes + 100 output including reasoning.
        XCTAssertEqual(standard, 0.00234, accuracy: 1e-12)
        XCTAssertEqual(priority, 0.00468, accuracy: 1e-12)
        XCTAssertTrue(NativeAgentEffort.openAIPriority(sol + "-2026-12-01"))
        XCTAssertFalse(NativeAgentEffort.openAIPriority(sol + "-custom"))
    }

    func testModelSpecificPriorityAndLongPromptRates() throws {
        let sample = ["prompt_tokens": 1_000, "completion_tokens": 100]
        XCTAssertEqual(OpenAITextPrices.cost(model: "gpt-5.5", tier: .priority, usage: sample), 0.020)
        XCTAssertEqual(OpenAITextPrices.cost(model: "gpt-4o-mini", tier: .priority, usage: sample), 0.00035)
        func at(_ count: Int) -> [String: Any] {
            ["prompt_tokens": count, "completion_tokens": 500, "prompt_tokens_details": ["cached_tokens": 270_000]]
        }
        XCTAssertEqual(try XCTUnwrap(OpenAITextPrices.cost(model: sol, tier: .priority, usage: at(272_000))),
                       0.072, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(OpenAITextPrices.cost(model: sol, tier: .priority, usage: at(272_001))),
                       0.139008, accuracy: 1e-12)
        XCTAssertNil(OpenAITextPrices.cost(model: "gpt-5.4", tier: .priority, usage: at(272_001)))
    }

    func testAbsentOrMalformedEvidenceIsNeverFreeOrAssumedStandard() {
        XCTAssertNil(OpenAITextPrices.cost(model: sol, tier: nil, usage: usage))
        XCTAssertNil(OpenAITextPrices.cost(model: "gpt-6.2-sol-pro", tier: .priority, usage: usage))
        for value in [true, -1, 0.5, Double.infinity, "100", NSNull()] as [Any] {
            var broken = usage
            broken["completion_tokens"] = value
            XCTAssertNil(OpenAITextPrices.cost(model: sol, tier: .priority, usage: broken))
        }
        for details in [["cached_tokens": 999, "cache_write_tokens": 2], ["cached_tokens": false], "bad"] as [Any] {
            var broken = usage
            broken["prompt_tokens_details"] = details
            XCTAssertNil(OpenAITextPrices.cost(model: sol, tier: .standard, usage: broken))
        }
        XCTAssertNil(OpenAITextPrices.cost(model: sol, tier: .standard, usage: ["prompt_tokens": 100]))
        for name in ["auto", "flex", "ultrafast", ""] {
            let event = AIUsageEvent.textCompletion(context: .init(feature: .dropSmartCleanup, account: .openAI, model: sol),
                endpoint: .openAI(apiKey: nil), response: ["usage": usage, "service_tier": name])
            XCTAssertNil(event.llmTier)
            XCTAssertNil(event.amount)
            XCTAssertEqual(event.basis, .unavailable)
        }
    }

    func testOnlyOpenRouterUsesTheReportedChargeIncludingPriority() {
        let response: [String: Any] = ["model": sol, "service_tier": "priority",
                                        "usage": usage.merging(["cost": 0.012]) { _, new in new }]
        let router = AIUsageEvent.textCompletion(context: .init(feature: .translation, account: .openRouter, model: "auto"),
                                                  endpoint: .openRouter(apiKey: nil), response: response)
        XCTAssertEqual(router.llmTier, .priority)
        XCTAssertEqual(router.basis, .reported)
        XCTAssertEqual(router.amount, 0.012)
        let server = AIUsageEvent.textCompletion(context: .init(feature: .translation, account: .server(UUID()), model: sol),
            endpoint: .custom(baseURL: URL(string: "https://fixture.invalid")!, apiKey: nil), response: response)
        XCTAssertNil(server.llmTier)
        XCTAssertNil(server.amount)
        XCTAssertEqual(server.basis, .unavailable)
    }

    func testReasoningRetryChargesOnlyTheProcessedReplyEvenIfContentIsEmpty() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.reset() }
        var events: [AIUsageEvent] = []
        let client = OpenRouterLLMClient(session: session, profile: .smart, reasoningRefusals: SmartReasoningRefusals(),
                                         usageSink: { events.append($0) }, diagnostics: { _ in })
        let context = AIUsageContext(feature: .dropSmartCleanup, account: .openAI, model: sol)
        let route = DirectLLMRoute(endpoint: .openAI(apiKey: "fixture"), model: sol, usageContext: context)
        StubURLProtocol.handler = { _ in
            if StubURLProtocol.capturedBodies.count == 1 { return (400, [:], Data()) }
            return (200, [:], Data(#"{"service_tier":"default","usage":{"prompt_tokens":1000,"completion_tokens":100},"choices":[]}"#.utf8))
        }
        do {
            _ = try await client.complete(route: route, messages: [])
            XCTFail("Expected an empty completion")
        } catch OpenRouterLLMError.emptyContent {}
        XCTAssertEqual(StubURLProtocol.capturedBodies.count, 2)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.llmTier, .standard)
        XCTAssertEqual(events.first?.amount, 0.003)
    }

    func testChatRepliesKeepTheirActualTierThroughBackupAndCosts() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { session.invalidateAndCancel(); StubURLProtocol.reset(); try? FileManager.default.removeItem(at: root) }
        var events: [AIUsageEvent] = []
        let client = OpenRouterLLMClient(session: session, usageSink: { events.append($0) })
        let context = AIUsageContext(feature: .dropSmartCleanup, account: .openAI, model: "requested")
        let route = DirectLLMRoute(endpoint: .openAI(apiKey: "fixture"), model: "requested", usageContext: context)
        for tier in ["priority", "fast", "default"] {
            let data = try JSONSerialization.data(withJSONObject: [
                "model": sol, "service_tier": tier, "usage": usage,
                "choices": [["message": ["content": "private-reply"]]]
            ])
            StubURLProtocol.handler = { _ in (200, [:], data) }
            _ = try await client.complete(route: route, messages: [])
        }
        XCTAssertEqual(events.count, 3)
        XCTAssertTrue(events.allSatisfy { $0.context.model == sol && $0.basis == .estimated })
        let store = AIUsageStore(url: root.appendingPathComponent("journal.sqlite"))
        for event in events { try await store.insert(event) }
        let legacy = AIUsageEvent(context: events[0].context, currency: .usd, amount: nil, basis: .unavailable)
        try await store.insert(legacy)
        let snapshot = try await store.exportArtifactGeneration(into: root.appendingPathComponent("export"))
        let restored = try await AIUsageStore(url: XCTUnwrap(snapshot)).events(from: .distantPast, to: .distantFuture)
        let row = AIUsageCostRow(title: "Smart", events: restored)
        XCTAssertEqual(row.models.count, 3)
        XCTAssertTrue(row.models.allSatisfy { $0.model == sol })
        XCTAssertEqual(row.models.first { $0.provider == "OpenAI · Priority" }?.events.count, 2)
        XCTAssertEqual(row.models.first { $0.provider == "OpenAI · Standard" }?.events.count, 1)
        XCTAssertEqual(row.models.first { $0.provider == "OpenAI" }?.events.count, 1)
        let total = AIUsageTotal(events: restored, currency: .usd)
        XCTAssertEqual(total.amount, 0.0117, accuracy: 1e-12)
        XCTAssertTrue(total.estimated)
        XCTAssertEqual(total.unpricedCount, 1)
    }
}
