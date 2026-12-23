import XCTest
@testable import Sidekey

/// WHY: .project-docs/decisions/2026-12-23-native-only-agent.md
@MainActor
final class AgentProviderStoreTests: XCTestCase {
    private func defaults(_ name: String = #function) -> UserDefaults {
        let suite = "AgentProviderStoreTests-\(name)-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testOnlyExplicitNativeSetupCanConnect() {
        let d = defaults()
        let store = AgentProviderStore(defaults: d)
        for id in CLIProviderID.allCases where id != .native {
            store.markConnected(id)
            XCTAssertNil(store.activeProvider)
            XCTAssertNil(d.string(forKey: AgentProviderStore.key))
        }
        store.markConnected(.native)
        for id in CLIProviderID.allCases where id != .native {
            store.markConnected(id)
            XCTAssertEqual(store.activeProvider, .native)
        }
        XCTAssertEqual(d.string(forKey: AgentProviderStore.key), "native")
        XCTAssertEqual(AgentProviderStore(defaults: d).activeProvider, .native)
    }

    func testSavedCLIsNeedSetupAndRemainOnDiskForRollback() {
        for id in [CLIProviderID.claude, .codex] {
            let d = defaults()
            d.set(id.rawValue, forKey: AgentProviderStore.key)
            d.set(true, forKey: "agent.harness.chosen")
            let store = AgentProviderStore(defaults: d)
            XCTAssertNil(store.activeProvider)
            XCTAssertTrue(store.needsModelSetup)
            store.disconnect()
            XCTAssertEqual(d.string(forKey: AgentProviderStore.key), id.rawValue)
            store.markConnected(.native)
            XCTAssertEqual(store.activeProvider, .native)
            XCTAssertFalse(store.needsModelSetup)
            XCTAssertEqual(d.string(forKey: AgentProviderStore.key), "native")
        }
    }

    func testMigrationMatrixNeverConnectsByItselfAndKeepsTheLegacyKey() {
        let cases: [(legacy: String?, needsSetup: Bool, asks: Bool)] = [
            (nil, false, false), ("opencode", false, true), ("native", false, true),
            ("claude", false, true), ("codex", false, true), ("unknown", false, false), (nil, true, true),
        ]
        for item in cases {
            let d = defaults("matrix-\(item.legacy ?? "nil")-\(item.needsSetup)")
            if let legacy = item.legacy { d.set(legacy, forKey: "agent.activeProvider") }
            if item.needsSetup { d.set(true, forKey: "agent.opencode.needsSetup") }
            let store = AgentProviderStore(defaults: d)
            XCTAssertNil(store.activeProvider, "\(item)")
            XCTAssertEqual(store.needsModelSetup, item.asks, "\(item)")
            XCTAssertEqual(d.string(forKey: "agent.activeProvider"), item.legacy, "legacy key untouched: \(item)")
            XCTAssertEqual(d.bool(forKey: "agent.opencode.needsSetup"), item.needsSetup)
        }
    }

    func testConnectingWhytapEndsTheOneTimeAskButNeverWritesTheLegacyKey() {
        let d = defaults()
        d.set("opencode", forKey: "agent.activeProvider")
        d.set("anthropic/claude-sonnet", forKey: "agent.opencode.model")
        let store = AgentProviderStore(defaults: d)
        XCTAssertTrue(store.needsModelSetup)
        store.markConnected(.native)
        XCTAssertFalse(store.needsModelSetup)
        XCTAssertFalse(AgentProviderStore(defaults: d).needsModelSetup)
        store.disconnect()
        XCTAssertNil(AgentProviderStore(defaults: d).activeProvider)
        XCTAssertFalse(AgentProviderStore(defaults: d).needsModelSetup, "the ask is one-time")
        // Rollback: an earlier build reads its own key and finds the native agent as it left it.
        XCTAssertEqual(d.string(forKey: "agent.activeProvider"), "opencode")
        XCTAssertEqual(d.string(forKey: "agent.opencode.model"), "anthropic/claude-sonnet")
    }

    func testUnknownAndOpenCodeChoicesAreStillDropped() {
        for choice in ["unknown", "opencode"] {
            let d = defaults()
            d.set(choice, forKey: AgentProviderStore.key)
            XCTAssertNil(AgentProviderStore(defaults: d).activeProvider)
            XCTAssertNil(d.string(forKey: AgentProviderStore.key))
        }
    }

    func testSyncInvalidatesPendingSetupEvenBetweenTwoInactiveChoices() {
        let d = defaults()
        let store = AgentProviderStore(defaults: d)
        for id in [CLIProviderID.claude, .codex, .native, .claude] {
            let before = store.connectionRevision
            d.set(id.rawValue, forKey: AgentProviderStore.key)
            store.reload()
            XCTAssertNotEqual(store.connectionRevision, before)
            XCTAssertEqual(store.activeProvider, id == .native ? .native : nil)
            XCTAssertEqual(store.needsModelSetup, id != .native)
            XCTAssertEqual(d.string(forKey: AgentProviderStore.key), id.rawValue)
            let current = store.connectionRevision
            store.reload()
            XCTAssertEqual(store.connectionRevision, current)
        }
        d.removeObject(forKey: AgentProviderStore.key)
        store.reload()
        XCTAssertNil(store.activeProvider)
        XCTAssertFalse(store.needsModelSetup)
    }
}
