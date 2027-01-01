import XCTest
@testable import Sidekey

/// The Agent only uses a direct API route after explicit setup.
// WHY: .project-docs/decisions/2026-12-23-native-only-agent.md
@MainActor
final class AgentModelSettingsTests: XCTestCase {
    private func fixture(saved: CLIProviderID? = nil, withModel: Bool = false,
                         probe: @escaping () async -> ConnectOutcome)
        -> (AgentModelSettings, AgentProviderStore, UserDefaults) {
        let suite = "AgentModelSettingsTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        if let saved { defaults.set(saved.rawValue, forKey: AgentProviderStore.key) }
        let routing = AIRoutingStore(defaults: defaults)
        if withModel { routing.setRoute(.init(account: .openAI, model: "gpt-6.2-sol"), for: .agent) }
        let store = AgentProviderStore(defaults: defaults)
        let settings = AgentSettingsStore(defaults: defaults, routing: routing, whytapMCPCommand: { nil })
        let box = InMemoryTokenStore.Box()
        let keys = ProviderKeyStore { InMemoryTokenStore(account: $0, box: box) }
        if withModel { try? keys.save("synthetic", account: ProviderAccount.openAIKeychainAccount) }
        return (AgentModelSettings(store: store, settings: settings, keys: keys, probe: probe), store, defaults)
    }

    func testOpeningSettingsDoesNotConnectOrProbeWhenUnconfigured() async {
        let (model, store, _) = fixture {
            XCTFail("Opening setup must not connect")
            return .connected(sessionID: nil)
        }
        await model.refresh()
        XCTAssertNil(store.activeProvider)
        XCTAssertNil(model.actionTitle)
        XCTAssertTrue(model.statusLine.text.contains("Choose a model"))
        XCTAssertFalse(model.connected)
        XCTAssertFalse(model.statusLine.isProblem)
    }

    func testOldCLIWithSavedModelNeedsExplicitUseEvenAfterOpeningSettings() async {
        for old in [CLIProviderID.claude, .codex] {
            var checks = 0
            let (model, store, defaults) = fixture(saved: old, withModel: true) {
                checks += 1
                return .connected(sessionID: nil)
            }
            await model.refresh()
            XCTAssertNil(store.activeProvider)
            XCTAssertTrue(model.statusLine.isProblem)
            XCTAssertEqual(defaults.string(forKey: AgentProviderStore.key), old.rawValue)
            XCTAssertEqual(model.actionTitle, "Use model")
            XCTAssertEqual(checks, 0)
            await model.useModel()
            XCTAssertEqual(checks, 1)
            XCTAssertEqual(store.activeProvider, .native)
            XCTAssertFalse(model.statusLine.isProblem)
            XCTAssertEqual(model.actionTitle, "Check again")
            XCTAssertEqual(model.settings.selectedOpenCodeModel, "gpt-6.2-sol")
        }
    }

    func testFailedSetupDoesNotActivateAnAPIKeyAndCanBeRetried() async {
        var result: ConnectOutcome = .notLoggedIn
        let (model, store, _) = fixture(withModel: true) { result }
        await model.useModel()
        XCTAssertTrue(model.statusLine.text.contains("API key"))
        XCTAssertNil(store.activeProvider)
        result = .failed(code: "workspace", message: "Workspace unavailable")
        await model.useModel()
        XCTAssertEqual(model.statusLine.text, "Workspace unavailable")
        XCTAssertNil(store.activeProvider)
        result = .connected(sessionID: nil)
        await model.useModel()
        XCTAssertTrue(model.connected)
        XCTAssertFalse(model.statusLine.isProblem)
    }

    func testSavedNativeModelAndOptionsRemainVisible() async {
        let (model, store, _) = fixture(saved: .native, withModel: true) { .connected(sessionID: nil) }
        model.settings.nativeEffort = "high"
        model.settings.nativePriority = true
        await model.refresh()
        XCTAssertEqual(store.activeProvider, .native)
        XCTAssertEqual(model.settings.nativeEffort, "high")
        XCTAssertTrue(model.settings.nativePriority)
        XCTAssertEqual(model.settings.options(for: .native).model, "gpt-6.2-sol")
    }

    func testSyncDuringProbeCannotSilentlyActivateTheModel() async {
        var sync = {}
        let (model, store, defaults) = fixture(withModel: true) {
            sync()
            return .connected(sessionID: nil)
        }
        sync = {
            defaults.set(CLIProviderID.codex.rawValue, forKey: AgentProviderStore.key)
            store.reload()
        }
        await model.useModel()
        XCTAssertNil(store.activeProvider)
        XCTAssertEqual(defaults.string(forKey: AgentProviderStore.key), CLIProviderID.codex.rawValue)
        XCTAssertFalse(model.isChecking)
    }
}
