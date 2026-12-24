import XCTest
@testable import Sidekey

@MainActor
final class LLMFeatureSettingsTests: XCTestCase {
    func test_priority_requires_an_explicit_choice_per_account_and_model() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LLMFeatureSettings(defaults: defaults)
        let sol = FeatureRoute(account: .openAI, model: "gpt-6.2-sol")
        let router = FeatureRoute(account: .openRouter, model: sol.model)
        XCTAssertTrue(store.isAvailable(for: sol))
        XCTAssertFalse(store.isEnabled(for: .translation, route: sol))
        for route in [router, .init(account: .openAI, model: "gpt-6.2-sol-other"),
                      .init(account: .anthropic, model: sol.model), .init(account: .server(UUID()), model: sol.model)] {
            XCTAssertFalse(store.isAvailable(for: route))
            store.setEnabled(true, for: .translation, route: route)
            XCTAssertFalse(store.isEnabled(for: .translation, route: route))
        }
        store.setEnabled(true, for: .translation, route: sol)
        XCTAssertFalse(store.isEnabled(for: .translation, route: .init(account: .openAI, model: "gpt-5.5")))
        let fast = OpenRouterEndpoint(tag: "test/fast", providerName: "Test", quantization: nil,
                                      latencyMs: nil, tokensPerSecond: nil, isUp: true, serviceTier: "fast")
        store.updateEndpoints([fast], for: router.model)
        XCTAssertTrue(store.isAvailable(for: router))
        XCTAssertFalse(store.isEnabled(for: .translation, route: router))
        store.setEnabled(true, for: .translation, route: router)
        let restored = LLMFeatureSettings(defaults: defaults)
        XCTAssertTrue(restored.isEnabled(for: .translation, route: sol))
        XCTAssertTrue(restored.isEnabled(for: .translation, route: router))
        restored.setEnabled(false, for: .translation, route: sol)
        XCTAssertFalse(LLMFeatureSettings(defaults: defaults).isEnabled(for: .translation, route: sol))
        XCTAssertTrue(restored.isEnabled(for: .translation, route: router))
        restored.updateEndpoints([], for: router.model)
        XCTAssertFalse(restored.isEnabled(for: .translation, route: router))
    }

    func test_only_effective_legacy_choices_migrate_once() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let before = AIRoutingStore(defaults: defaults)
        let sol = FeatureRoute(account: .openAI, model: "gpt-6.2-sol")
        let router = FeatureRoute(account: .openRouter, model: "test/model")
        for feature in SharedModelKind.llm.features { before.setRoute(sol, for: feature) }
        before.setRoute(router, for: .meetingNotes)
        before.setRoute(router, for: .translation)
        before.setProvider("pinned", for: .translation)
        let legacy = ["\(sol.account.storageID):\(sol.model)", "\(router.account.storageID):\(router.model)"]
        defaults.set(legacy, forKey: "sidekey.llm.priorityModels")

        let updated = AIRoutingStore(defaults: defaults)
        XCTAssertEqual(before.state, updated.state)
        for feature in SharedModelKind.llm.features {
            let route = try XCTUnwrap(updated.route(for: feature))
            XCTAssertEqual(updated.llmSettings.isEnabled(for: feature, route: route), feature != .translation)
            XCTAssertNil(updated.llmSettings.effort(for: feature, route: route))
        }
        updated.setProvider(nil, for: .translation)
        XCTAssertFalse(updated.llmSettings.isEnabled(for: .translation, route: router))
        updated.setRoute(sol, for: .translation)
        updated.llmSettings.setEnabled(false, for: .dropSmartCleanup, route: sol)
        let restored = AIRoutingStore(defaults: defaults)
        XCTAssertFalse(restored.llmSettings.isEnabled(for: .dropSmartCleanup, route: sol))
        XCTAssertFalse(restored.llmSettings.isEnabled(for: .translation, route: sol))
        XCTAssertTrue(restored.llmSettings.isEnabled(for: .meetingNotes, route: router))
        XCTAssertEqual(defaults.stringArray(forKey: "sidekey.llm.priorityModels"), legacy)
    }

    func test_effort_is_validated_per_feature_and_model_and_can_return_to_auto() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LLMFeatureSettings(defaults: defaults)
        let sol = FeatureRoute(account: .openAI, model: "gpt-6.2-sol")
        XCTAssertEqual(store.efforts(for: sol), ["low", "medium", "high", "xhigh", "max"])
        XCTAssertTrue(store.efforts(for: .init(account: .openAI, model: "gpt-5")).contains("minimal"))
        XCTAssertTrue(store.efforts(for: .init(account: .server(UUID()), model: sol.model)).isEmpty)
        store.setEffort("none", for: .translation, route: sol)
        XCTAssertNil(store.effort(for: .translation, route: sol))
        store.setEffort("high", for: .translation, route: sol)
        store.setEffort("low", for: .meetingNotes, route: sol)
        store.setEffort("low", for: .agent, route: sol)
        let restored = LLMFeatureSettings(defaults: defaults)
        XCTAssertNil(restored.effort(for: .agent, route: sol))
        XCTAssertEqual(restored.effort(for: .translation, route: sol), "high")
        XCTAssertEqual(restored.effort(for: .meetingNotes, route: sol), "low")
        XCTAssertNil(restored.effort(for: .translation, route: .init(account: .openAI, model: "gpt-5.5")))
        restored.setEffort(nil, for: .translation, route: sol)
        XCTAssertNil(LLMFeatureSettings(defaults: defaults).effort(for: .translation, route: sol))
    }
}
