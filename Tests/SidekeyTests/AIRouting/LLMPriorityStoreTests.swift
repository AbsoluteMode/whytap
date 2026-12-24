import XCTest
@testable import Sidekey

@MainActor
final class LLMPriorityStoreTests: XCTestCase {
    func test_priority_requires_an_explicit_choice_per_account_and_model() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LLMPriorityStore(defaults: defaults)
        let sol = FeatureRoute(account: .openAI, model: "gpt-6.2-sol")
        let router = FeatureRoute(account: .openRouter, model: sol.model)
        XCTAssertTrue(store.isAvailable(for: sol))
        XCTAssertFalse(store.isEnabled(for: sol))
        for route in [router, .init(account: .openAI, model: "gpt-6.2-sol-other"),
                      .init(account: .anthropic, model: sol.model), .init(account: .server(UUID()), model: sol.model)] {
            XCTAssertFalse(store.isAvailable(for: route))
            store.setEnabled(true, for: route)
            XCTAssertFalse(store.isEnabled(for: route))
        }
        store.setEnabled(true, for: sol)
        XCTAssertFalse(store.isEnabled(for: .init(account: .openAI, model: "gpt-5.5")))
        let fast = OpenRouterEndpoint(tag: "test/fast", providerName: "Test", quantization: nil,
                                      latencyMs: nil, tokensPerSecond: nil, isUp: true, serviceTier: "fast")
        store.updateEndpoints([fast], for: router.model)
        XCTAssertTrue(store.isAvailable(for: router))
        XCTAssertFalse(store.isEnabled(for: router))
        store.setEnabled(true, for: router)
        let restored = LLMPriorityStore(defaults: defaults)
        XCTAssertTrue(restored.isEnabled(for: sol))
        XCTAssertTrue(restored.isEnabled(for: router))
        restored.setEnabled(false, for: sol)
        XCTAssertFalse(LLMPriorityStore(defaults: defaults).isEnabled(for: sol))
        XCTAssertTrue(restored.isEnabled(for: router))
        restored.updateEndpoints([], for: router.model)
        XCTAssertFalse(restored.isEnabled(for: router))
    }
}
