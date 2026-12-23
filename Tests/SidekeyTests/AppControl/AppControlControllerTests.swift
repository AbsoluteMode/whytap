import XCTest
import WhytapCaseKit
@testable import Sidekey

private actor ControlTestProbe: ModelProbing {
    var outcome: ProbeOutcome = .passed
    var pause = false
    var calls = 0
    private var pending: CheckedContinuation<ProbeOutcome, Never>?
    private var started: CheckedContinuation<Void, Never>?
    func configure(outcome: ProbeOutcome = .passed, pause: Bool = false) { self.outcome = outcome; self.pause = pause }
    func probe(_ route: ResolvedRoute, use: ModelUse, catalog: CatalogModel?) async -> ProbeOutcome {
        calls += 1
        started?.resume(); started = nil
        if pause { return await withCheckedContinuation { pending = $0 } }
        return outcome
    }
    func waitStarted() async {
        if calls > 0 { return }
        await withCheckedContinuation { started = $0 }
    }
    func finish() { pending?.resume(returning: outcome); pending = nil }
}

private struct ControlTestCatalog: ModelCatalogFetching {
    func fetch(account: ProviderAccount, apiKey: String?, server: ServerEndpoint?) async throws -> [CatalogModel] {
        throw CatalogFetchError.offline
    }
}

private struct ControlTestEndpoints: OpenRouterEndpointsFetching {
    func endpoints(model: String, apiKey: String) async throws -> [OpenRouterEndpoint] {
        [OpenRouterEndpoint(tag: "test/fast", providerName: "Test", quantization: nil,
                            latencyMs: nil, tokensPerSecond: nil, isUp: true)]
    }
}

@MainActor
final class AppControlControllerTests: XCTestCase {
    private struct Env {
        let routing: AIRoutingStore
        let preferences: UserPreferencesCache
        let dropEdit: DropEditPreferences
        let probe: ControlTestProbe
        let controller: AppControlController
        let keys: ProviderKeyStore
        let subtitleEngine: SubtitleAudioTranslate.Choice
    }

    private func env(googleReview: @escaping () -> Bool = { false },
                     reportMode: ((DropModeSource, TranscriptionMode, TranscriptionMode) -> Void)? = nil) throws -> Env {
        let suite = "app-control-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".json")
        let snapshot = CatalogSnapshot(models: [CatalogModel(id: "candidate-text", uses: [.chat])], fetchedAt: Date(), lastRefreshFailed: false, limited: false)
        try JSONEncoder().encode(["openRouter": snapshot]).write(to: file)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file)
        }
        defaults.set("fake-secret-not-for-output", forKey: "private.otherSetting")
        let box = InMemoryTokenStore.Box()
        let keys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) })
        let routing = AIRoutingStore(defaults: defaults)
        try keys.save("fake-provider-key-not-for-output", account: ProviderAccount.openRouter.keychainAccount(in: routing)!)
        routing.setRoute(FeatureRoute(account: .openRouter, model: "old-text", provider: "old/pin"), for: .dropSmartCleanup)
        routing.setRoute(FeatureRoute(account: .elevenLabs, model: "scribe_v2_realtime"), for: .dropSmart)
        let probe = ControlTestProbe()
        let models = APIAndModelsViewModel(routing: routing, keys: keys,
            catalogs: ModelCatalogStore(fileURL: file, fetcher: ControlTestCatalog()),
            checks: ModelCheckStore(defaults: defaults), keyStatuses: KeyStatusStore(defaults: defaults),
            probe: probe, endpoints: ControlTestEndpoints(), inputLanguage: { nil },
            subtitleEngine: SubtitleAudioTranslate.Choice(defaults: defaults))
        let preferences = UserPreferencesCache(defaults: defaults, report: reportMode)
        let dropEdit = DropEditPreferences(defaults: defaults)
        let controller = AppControlController(routing: routing, models: models, preferences: preferences,
            languages: PrivacyPreferences(defaults: defaults), idle: IslandIdlePreferences(defaults: defaults),
            dropEdit: dropEdit,
            identity: AppBuildIdentity(info: ["CFBundleVersion": "test-42", "ExodiaSourceRevision": "fixture-sha"], bundleURL: URL(fileURLWithPath: "/tmp/Whytap.app")),
            activity: { .object(["drop": .string("idle")]) }, googleCalendarReview: googleReview,
            agentWorkspace: { "/tmp/fixture-app-support/whytap/agent" },
            subtitleEngine: SubtitleAudioTranslate.Choice(defaults: defaults))
        return Env(routing: routing, preferences: preferences, dropEdit: dropEdit, probe: probe, controller: controller,
                   keys: keys, subtitleEngine: SubtitleAudioTranslate.Choice(defaults: defaults))
    }

    private var expectedOld: AppControlValue {
        .object(["account": .string("openRouter"), "model": .string("old-text"), "provider": .string("old/pin")])
    }
    private func pick(expected: AppControlValue? = nil) -> AppControlRequest {
        AppControlRequest("set_model", arguments: ["feature": .string("dropSmartCleanup"), "account": .string("openRouter"),
                                                  "model": .string("candidate-text"), "expected": expected ?? expectedOld])
    }

    func test_live_state_uses_injected_build_and_omits_keys_raw_preferences_and_contents() async throws {
        let e = try env()
        let state = await e.controller.handle(AppControlRequest("get_state"))
        XCTAssertEqual(state.data.object?["build"], .string("test-42"))
        XCTAssertEqual(state.data.object?["sourceRevision"], .string("fixture-sha"))
        XCTAssertEqual(state.data.object?["googleCalendarReviewActive"], .bool(false))
        // The Agents tab's Open folder moved here: the plugin names the folder.
        XCTAssertEqual(state.data.object?["agentWorkspace"], .string("/tmp/fixture-app-support/whytap/agent"))
        let settings = await e.controller.handle(AppControlRequest("get_settings"))
        let text = String(data: try JSONEncoder().encode([state, settings]), encoding: .utf8)!
        XCTAssertFalse(text.contains("fake-provider-key"))
        XCTAssertFalse(text.contains("private.otherSetting"))
        XCTAssertFalse(text.contains("fake-secret"))
        let calls = await e.probe.calls
        XCTAssertEqual(calls, 0)
    }

    /// get_state names the shared Speech and LLM rows (read-only): the model
    /// most features follow, which features they are, and which differ or
    /// have none, so a harness can set them one by one with set_model.
    func test_state_reports_the_shared_rows_without_writing() async throws {
        let e = try env()
        let before = e.routing.state
        let state = await e.controller.handle(AppControlRequest("get_state"))
        let shared = try XCTUnwrap(state.data.object?["shared"]?.object)
        let llm = try XCTUnwrap(shared["llm"]?.object)
        XCTAssertEqual(llm["route"], .object(["account": .string("openRouter"), "model": .string("old-text")]))
        XCTAssertEqual(llm["mixed"], .bool(false))
        XCTAssertEqual(llm["features"], .array(SharedModelKind.llm.features.map { .string($0.rawValue) }))
        XCTAssertEqual(llm["custom"], .array([]))
        XCTAssertEqual(llm["unset"], .array(["dropEdit", "meetingNotes", "translation"].map { .string($0) }))
        XCTAssertEqual(llm["label"], .string("OpenRouter · old-text · 3 not set"))
        let speech = try XCTUnwrap(shared["speech"]?.object)
        XCTAssertEqual(speech["features"], .array(SharedModelKind.speech.features.map { .string($0.rawValue) }))
        XCTAssertEqual(e.routing.state, before)
        let calls = await e.probe.calls
        XCTAssertEqual(calls, 0)
    }

    func test_runtime_review_status_updates_without_exposing_the_session_configuration() async throws {
        var active = true
        let e = try env(googleReview: { active })
        let started = await e.controller.handle(AppControlRequest("get_state"))
        XCTAssertEqual(started.data.object?["googleCalendarReviewActive"], .bool(true))
        active = false
        let expired = await e.controller.handle(AppControlRequest("get_state"))
        XCTAssertEqual(expired.data.object?["googleCalendarReviewActive"], .bool(false))
        let encoded = String(data: try JSONEncoder().encode([started, expired]), encoding: .utf8)!
        XCTAssertFalse(encoded.contains("WHYTAP_GOOGLE_CALENDAR_REVIEW"))
        XCTAssertFalse(encoded.contains("expiresAt"))
        let calls = await e.probe.calls
        XCTAssertEqual(calls, 0)
    }

    func test_retired_decision_feature_cannot_be_selected_or_listed() async throws {
        let e = try env()
        let response = await e.controller.handle(AppControlRequest("list_models", arguments: ["feature": .string("dropSmartDecision")]))
        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.data.object?["code"], .string("invalid_arguments"))
        let attempted = await e.controller.handle(AppControlRequest("set_model", arguments: [
            "feature": .string("dropSmartDecision"), "account": .string("openRouter"),
            "model": .string("typesafe/jev-1.14"), "expected": .null
        ]))
        XCTAssertFalse(attempted.ok)
        XCTAssertEqual(attempted.data.object?["code"], .string("invalid_arguments"))
        let calls = await e.probe.calls
        XCTAssertEqual(calls, 0)
    }

    func test_model_change_resets_pin_preserves_speech_and_persists_in_app_store() async throws {
        let e = try env()
        let response = await e.controller.handle(pick())
        XCTAssertTrue(response.ok)
        XCTAssertEqual(e.routing.route(for: .dropSmartCleanup), FeatureRoute(account: .openRouter, model: "candidate-text"))
        XCTAssertEqual(e.routing.route(for: .dropSmart), FeatureRoute(account: .elevenLabs, model: "scribe_v2_realtime"))
        let calls = await e.probe.calls
        XCTAssertEqual(calls, 1)
    }

    func test_failed_probe_and_stale_expected_route_do_not_change_selection() async throws {
        let e = try env()
        await e.probe.configure(outcome: .failed(reason: "test refusal"))
        let refused = await e.controller.handle(pick())
        XCTAssertFalse(refused.ok)
        XCTAssertEqual(e.routing.route(for: .dropSmartCleanup)?.model, "old-text")
        let stale = await e.controller.handle(pick(expected: .null))
        XCTAssertEqual(stale.data.object?["code"], .string("conflict"))
        let calls = await e.probe.calls
        XCTAssertEqual(calls, 1)
    }

    func test_manual_route_change_during_probe_is_not_overwritten_and_plugin_writes_report_busy() async throws {
        let e = try env()
        await e.probe.configure(pause: true)
        let task = Task { await e.controller.handle(pick()) }
        await e.probe.waitStarted()
        let busy = await e.controller.handle(AppControlRequest("set_setting", arguments: ["key": .string("dropMode"), "value": .string("smart"), "expected": .string("fast")]))
        XCTAssertEqual(busy.data.object?["code"], .string("busy"))
        e.routing.setRoute(FeatureRoute(account: .openRouter, model: "manual-choice"), for: .dropSmartCleanup)
        await e.probe.finish()
        let response = await task.value
        XCTAssertEqual(response.data.object?["code"], .string("conflict"))
        XCTAssertEqual(e.routing.route(for: .dropSmartCleanup)?.model, "manual-choice")
    }

    func test_disconnected_cancelled_probe_never_assigns_model() async throws {
        let e = try env()
        await e.probe.configure(pause: true)
        let task = Task { await e.controller.handle(pick()) }
        await e.probe.waitStarted()
        task.cancel()
        await e.probe.finish()
        let result = await task.value
        XCTAssertFalse(result.ok)
        XCTAssertEqual(e.routing.route(for: .dropSmartCleanup)?.model, "old-text")
    }

    func test_settings_validate_types_expected_values_and_notify_existing_mode_store() async throws {
        var events: [DropModeSource] = []
        let e = try env(reportMode: { source, _, _ in events.append(source) })
        let changed = await e.controller.handle(AppControlRequest("set_setting", arguments: ["key": .string("dropMode"), "value": .string("smart"), "expected": .string("fast")]))
        XCTAssertTrue(changed.ok)
        XCTAssertEqual(e.preferences.currentMode, .smart)
        for args: [String: AppControlValue] in [
            ["key": .string("dropMode"), "value": .string("fast"), "expected": .string("fast")],
            ["key": .string("autoHideIsland"), "value": .int(0), "expected": .bool(true)],
            ["key": .string("inputLanguage"), "value": .string("invalid"), "expected": .null],
            ["key": .string("screenshotProtection"), "value": .bool(false), "expected": .bool(true)],
            ["key": .string("dropMode"), "value": .string("fast"), "expected": .string("smart"), "unexpected": .bool(true)]
        ] {
            let response = await e.controller.handle(AppControlRequest("set_setting", arguments: args))
            XCTAssertFalse(response.ok)
        }
        XCTAssertEqual(e.preferences.currentMode, .smart)
        XCTAssertEqual(events, [.appControl])
    }

    func test_drop_edit_requires_an_exact_boolean_and_a_working_model_only_to_enable() async throws {
        let e = try env()
        let initial = await e.controller.handle(AppControlRequest("get_settings"))
        XCTAssertEqual(initial.data.object?["values"]?.object?["dropEdit"], .bool(false))
        XCTAssertEqual(initial.data.object?["acceptedValues"]?.object?["dropEdit"], .array([.bool(true), .bool(false)]))
        let enable = AppControlRequest("set_setting", arguments: [
            "key": .string("dropEdit"), "value": .bool(true), "expected": .bool(false)])
        XCTAssertNotNil(e.routing.route(for: .dropSmartCleanup))
        let missing = await e.controller.handle(enable)
        XCTAssertEqual(missing.data.object?["code"], .string("not_configured"))
        XCTAssertFalse(e.dropEdit.isEnabled)

        e.routing.setRoute(nil, for: .dropSmartCleanup)
        e.routing.setRoute(FeatureRoute(account: .openRouter, model: "candidate-text"), for: .dropEdit)
        let changed = await e.controller.handle(enable)
        XCTAssertTrue(changed.ok)
        XCTAssertTrue(e.dropEdit.isEnabled)
        XCTAssertEqual(NativeAgentAppControl.changeLine("set_setting", changed.data), "Drop Edit → On")
        let current = await e.controller.handle(AppControlRequest("get_settings"))
        XCTAssertEqual(current.data.object?["values"]?.object?["dropEdit"], .bool(true))
        let stale = await e.controller.handle(AppControlRequest("set_setting", arguments: [
            "key": .string("dropEdit"), "value": .bool(false), "expected": .bool(false)]))
        XCTAssertEqual(stale.data.object?["code"], .string("conflict"))
        let invalid = await e.controller.handle(AppControlRequest("set_setting", arguments: [
            "key": .string("dropEdit"), "value": .int(0), "expected": .bool(true)]))
        XCTAssertEqual(invalid.data.object?["code"], .string("invalid_arguments"))
        XCTAssertTrue(e.dropEdit.isEnabled)

        e.routing.setRoute(nil, for: .dropEdit)
        let disabled = await e.controller.handle(AppControlRequest("set_setting", arguments: [
            "key": .string("dropEdit"), "value": .bool(false), "expected": .bool(true)]))
        XCTAssertTrue(disabled.ok)
        XCTAssertFalse(e.dropEdit.isEnabled)
        XCTAssertEqual(e.preferences.currentMode, .fast)
    }

    /// Subtitles' engine: read without the Keychain, set only to an engine
    /// whose key can be read, with the same expected-value check.
    func test_subtitles_engine_setting_follows_the_keys_and_the_saved_choice() async throws {
        let e = try env()
        let initial = await e.controller.handle(AppControlRequest("get_settings"))
        XCTAssertEqual(initial.data.object?["values"]?.object?["subtitlesEngine"], .null)
        XCTAssertEqual(initial.data.object?["acceptedValues"]?.object?["subtitlesEngine"],
                       .array([.string("soniox"), .string("openAI")]))
        let noKey = await e.controller.handle(AppControlRequest("set_setting", arguments: [
            "key": .string("subtitlesEngine"), "value": .string("soniox"), "expected": .null]))
        XCTAssertEqual(noKey.data.object?["code"], .string("not_configured"))
        XCTAssertNil(e.subtitleEngine.saved)
        try e.keys.save("fake-soniox-key", account: BYOKKeyStore.account(for: .soniox))
        let set = await e.controller.handle(AppControlRequest("set_setting", arguments: [
            "key": .string("subtitlesEngine"), "value": .string("soniox"), "expected": .null]))
        XCTAssertTrue(set.ok)
        XCTAssertEqual(set.data.object?["value"], .string("soniox"))
        XCTAssertEqual(e.subtitleEngine.saved, .soniox)
        XCTAssertEqual(NativeAgentAppControl.changeLine("set_setting", set.data), "Subtitles model → Soniox · stt-rt-v6")
        for args: [String: AppControlValue] in [
            ["key": .string("subtitlesEngine"), "value": .string("openAI"), "expected": .null],
            ["key": .string("subtitlesEngine"), "value": .string("whisper"), "expected": .string("soniox")],
            ["key": .string("subtitlesEngine"), "value": .null, "expected": .string("soniox")]
        ] {
            let response = await e.controller.handle(AppControlRequest("set_setting", arguments: args))
            XCTAssertFalse(response.ok, "\(args)")
        }
        XCTAssertEqual(e.subtitleEngine.saved, .soniox)
    }

    func test_provider_must_belong_to_current_model_and_auto_removes_pin() async throws {
        let e = try env()
        let wrong = await e.controller.handle(AppControlRequest("set_provider", arguments: ["feature": .string("dropSmartCleanup"), "provider": .string("foreign/pin"), "expected": expectedOld]))
        XCTAssertEqual(wrong.data.object?["code"], .string("unknown_provider"))
        XCTAssertEqual(e.routing.route(for: .dropSmartCleanup)?.provider, "old/pin")
        let auto = await e.controller.handle(AppControlRequest("set_provider", arguments: ["feature": .string("dropSmartCleanup"), "provider": .null, "expected": expectedOld]))
        XCTAssertTrue(auto.ok)
        XCTAssertNil(e.routing.route(for: .dropSmartCleanup)?.provider)
    }
}
