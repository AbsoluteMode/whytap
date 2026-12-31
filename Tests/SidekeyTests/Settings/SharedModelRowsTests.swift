import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// The shared Speech and LLM rows, from the user's side: an empty Mac set up
/// in two picks, a text model the Agent cannot use, a custom per-feature
/// model, an older Mac whose features disagree, a speech provider without a
/// usable recorded model and a self-hosted server.
@MainActor
final class SharedModelRowsTests: XCTestCase {
    private final class RecordingProbe: ModelProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var log: [(model: String, use: ModelUse)] = []
        private var outcome: ProbeOutcome = .passed
        func answer(_ next: ProbeOutcome) { lock.withLock { outcome = next } }
        var calls: [(model: String, use: ModelUse)] { lock.withLock { log } }
        func probe(_ route: ResolvedRoute, use: ModelUse, catalog: CatalogModel?) async -> ProbeOutcome {
            lock.withLock {
                log.append((route.model, use))
                return outcome
            }
        }
    }

    private struct AlwaysValid: ProviderKeyChecking {
        func check(_ account: ProviderAccount, apiKey: String?, server: ServerEndpoint?, allowPaidProbe: Bool) async -> KeyStatus { .valid }
    }

    private struct Offline: ModelCatalogFetching {
        func fetch(account: ProviderAccount, apiKey: String?, server: ServerEndpoint?) async throws -> [CatalogModel] {
            throw CatalogFetchError.offline
        }
    }

    @MainActor private struct Env {
        let defaults: UserDefaults
        let routing: AIRoutingStore
        let keys: ProviderKeyStore
        let catalogs: ModelCatalogStore
        let checks: ModelCheckStore
        let keyStatuses: KeyStatusStore
        let probe = RecordingProbe()

        func makeViewModel(reloading: Bool = false) -> APIAndModelsViewModel {
            APIAndModelsViewModel(routing: reloading ? AIRoutingStore(defaults: defaults) : routing, keys: keys, catalogs: catalogs, checks: checks,
                                  keyStatuses: keyStatuses, keyChecker: AlwaysValid(), probe: probe,
                                  now: { Date(timeIntervalSince1970: 1_800_000_000) }, inputLanguage: { nil },
                                  onDevice: OnDeviceSpeechReadiness(isReady: { false }))
        }
    }

    private func fresh(_ models: [CatalogModel]) -> CatalogSnapshot {
        CatalogSnapshot(models: models, fetchedAt: Date(), lastRefreshFailed: false, limited: false)
    }

    private func makeEnv(snapshots: [ProviderAccount: CatalogSnapshot] = [:], keyed: [ProviderAccount]) throws -> Env {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(suite).json")
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file)
        }
        try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: snapshots.map { ($0.key.storageID, $0.value) }))
            .write(to: file)
        let routing = AIRoutingStore(defaults: defaults)
        let box = InMemoryTokenStore.Box()
        let keys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) })
        for account in keyed {
            if let name = account.keychainAccount(in: routing) { try keys.save("key", account: name) }
        }
        return Env(defaults: defaults, routing: routing, keys: keys, catalogs: ModelCatalogStore(fileURL: file, fetcher: Offline()),
                   checks: ModelCheckStore(defaults: defaults), keyStatuses: KeyStatusStore(defaults: defaults))
    }

    private func llm(_ id: String, tools: Bool = true) -> CatalogModel {
        CatalogModel(id: id, uses: tools ? [.chat, .chatWithTools] : [.chat], contextLength: 1_000_000, supportsTools: tools)
    }

    private func row(_ kind: SharedModelKind, _ vm: APIAndModelsViewModel) throws -> SharedModelRow {
        try XCTUnwrap(vm.sharedRow(kind))
    }

    // MARK: - Scenarios

    func test_every_active_feature_belongs_to_exactly_one_shared_row() {
        let shared = SharedModelKind.allCases.flatMap(\.features)
        XCTAssertEqual(Set(shared), Set(AIFeature.activeCases))
        XCTAssertEqual(shared.count, Set(shared).count)
        XCTAssertTrue(SharedModelKind.speech.features.allSatisfy { [.realtime, .recorded].contains($0.mode) })
        XCTAssertTrue(SharedModelKind.llm.features.allSatisfy { [.llm, .llmWithTools].contains($0.mode) })
    }

    func test_empty_mac_is_set_up_with_two_picks_and_one_check() async throws {
        let env = try makeEnv(snapshots: [.anthropic: fresh([llm("claude-opus-5")])], keyed: [.elevenLabs, .anthropic])
        let vm = env.makeViewModel()
        XCTAssertEqual(try row(.speech, vm).label, "Choose a model")
        XCTAssertEqual(try row(.llm, vm).label, "Choose a model")
        XCTAssertTrue(try row(.speech, vm).needsSetup)
        XCTAssertEqual(vm.rows.filter { $0.status == .notSet }.count, AIFeature.activeCases.count)

        let speech = await vm.selectShared(model: ModelRegistry.elevenLabsRealtimeModel, account: .elevenLabs,
                                           kind: .speech, replaceCustom: false)
        XCTAssertTrue(speech)
        XCTAssertTrue(env.probe.calls.isEmpty, "built-in speech models need no check")
        for feature in [AIFeature.dropFast, .dropSmart, .agentVoice, .voiceSearch] {
            XCTAssertEqual(env.routing.route(for: feature), FeatureRoute(account: .elevenLabs, model: "scribe_v3_live"))
        }
        XCTAssertEqual(env.routing.route(for: .meetings), FeatureRoute(account: .elevenLabs, model: "scribe_v3"),
                       "Meetings get the recorded counterpart")

        let text = await vm.selectShared(model: "claude-opus-5", account: .anthropic, kind: .llm, replaceCustom: false)
        XCTAssertTrue(text)
        XCTAssertEqual(env.probe.calls.map(\.model), ["claude-opus-5"], "one check for the whole pick")
        XCTAssertEqual(env.probe.calls.map(\.use), [.chat], "the LLM features need plain text, no tool use")
        for feature in SharedModelKind.llm.features {
            XCTAssertEqual(env.routing.route(for: feature), FeatureRoute(account: .anthropic, model: "claude-opus-5"))
        }
        XCTAssertEqual(try row(.speech, vm).label, "ElevenLabs · scribe_v3_live")
        XCTAssertEqual(try row(.llm, vm).label, "Anthropic · claude-opus-5")
        XCTAssertFalse(try row(.llm, vm).needsSetup)
        XCTAssertTrue(vm.rows.allSatisfy { $0.status == .ok }, "\(vm.rows.map { ($0.feature, $0.status) })")
    }

    /// The Agent runs on Claude Code or Codex, so no LLM feature needs tool
    /// use: a model without tools serves the whole LLM row.
    func test_text_model_without_tools_serves_every_llm_feature() async throws {
        let env = try makeEnv(snapshots: [.openRouter: fresh([llm("vendor/no-tools", tools: false)])],
                              keyed: [.openRouter])
        let vm = env.makeViewModel()
        await vm.selectShared(model: "vendor/no-tools", account: .openRouter, kind: .llm, replaceCustom: false)
        for feature in SharedModelKind.llm.features {
            XCTAssertEqual(env.routing.route(for: feature)?.model, "vendor/no-tools", "\(feature)")
        }
        let shared = try row(.llm, vm)
        XCTAssertEqual(shared.label, "OpenRouter · vendor/no-tools")
        XCTAssertEqual(shared.custom, [])
        XCTAssertEqual(shared.notes, [])
        XCTAssertEqual(env.probe.calls.map(\.use), [.chat])
    }

    func test_custom_model_in_advanced_survives_a_shared_pick_unless_replaced() async throws {
        let env = try makeEnv(snapshots: [.anthropic: fresh([llm("claude-opus-5"), llm("claude-haiku-5-5"), llm("claude-sonnet-5")])],
                              keyed: [.anthropic])
        let vm = env.makeViewModel()
        await vm.selectShared(model: "claude-opus-5", account: .anthropic, kind: .llm, replaceCustom: false)
        // Advanced: Translation on its own model.
        await vm.select(model: "claude-haiku-5-5", account: .anthropic, for: .translation)
        XCTAssertEqual(try row(.llm, vm).label, "Anthropic · claude-opus-5 · 1 custom")
        XCTAssertEqual(try row(.llm, vm).custom, [.translation])

        await vm.selectShared(model: "claude-sonnet-5", account: .anthropic, kind: .llm, replaceCustom: false)
        XCTAssertEqual(env.routing.route(for: .translation)?.model, "claude-haiku-5-5", "custom kept")
        XCTAssertEqual(env.routing.route(for: .meetingNotes)?.model, "claude-sonnet-5")
        XCTAssertEqual(try row(.llm, vm).label, "Anthropic · claude-sonnet-5 · 1 custom")

        await vm.selectShared(model: "claude-sonnet-5", account: .anthropic, kind: .llm, replaceCustom: true)
        XCTAssertEqual(env.routing.route(for: .translation)?.model, "claude-sonnet-5")
        XCTAssertEqual(try row(.llm, vm).label, "Anthropic · claude-sonnet-5")
        XCTAssertEqual(APIAndModelsView.replaceQuestion(1), "1 feature has its own model. Replace it too?")
    }

    func testEditPickerChangesOnlyEditAndKeepsItsOwnProviderPin() async throws {
        let env = try makeEnv(snapshots: [.openRouter: fresh([llm("a/one"), llm("b/two")])], keyed: [.openRouter])
        let vm = env.makeViewModel()
        await vm.selectShared(model: "a/one", account: .openRouter, kind: .llm, replaceCustom: false)
        vm.selectProvider("first", for: .dropSmartCleanup)
        await vm.select(model: "b/two", account: .openRouter, for: .dropEdit)
        vm.selectProvider("second", for: .dropEdit)
        XCTAssertEqual(try row(.llm, vm).custom, [.dropEdit])
        XCTAssertEqual(env.routing.route(for: .dropSmartCleanup), .init(account: .openRouter, model: "a/one", provider: "first"))
        XCTAssertEqual(env.routing.route(for: .dropEdit), .init(account: .openRouter, model: "b/two", provider: "second"))
        await vm.selectShared(model: "a/one", account: .openRouter, kind: .llm, replaceCustom: false)
        XCTAssertEqual(env.routing.route(for: .dropEdit)?.model, "b/two")
    }

    func test_older_mac_with_different_models_reads_as_mixed_and_nothing_moves() throws {
        let env = try makeEnv(snapshots: [.openRouter: fresh([llm("a/one"), llm("b/two")]),
                                          .anthropic: fresh([llm("claude-opus-5")])],
                              keyed: [.openRouter, .anthropic, .elevenLabs])
        let routes: [AIFeature: FeatureRoute] = [
            .dropSmartCleanup: FeatureRoute(account: .openRouter, model: "a/one"),
            .meetingNotes: FeatureRoute(account: .openRouter, model: "b/two"),
            .translation: FeatureRoute(account: .anthropic, model: "claude-opus-5"),
            .dropFast: FeatureRoute(account: .elevenLabs, model: "scribe_v3_live"),
            .dropSmart: FeatureRoute(account: .elevenLabs, model: "scribe_v3_live"),
            .agentVoice: FeatureRoute(account: .elevenLabs, model: "scribe_v3_live"),
            .voiceSearch: FeatureRoute(account: .elevenLabs, model: "scribe_v3_live"),
            .meetings: FeatureRoute(account: .elevenLabs, model: "scribe_v3"),
        ]
        for (feature, route) in routes { env.routing.setRoute(route, for: feature) }
        let before = env.routing.state
        let vm = env.makeViewModel()
        XCTAssertEqual(env.routing.state, before, "reading the shared rows changes no route")
        let text = try row(.llm, vm)
        XCTAssertTrue(text.isMixed)
        XCTAssertEqual(text.label, "Mixed · 3 custom · 1 not set")
        XCTAssertNil(text.choice)
        XCTAssertEqual(try row(.speech, vm).label, "ElevenLabs · scribe_v3_live", "Scribe v3 on Meetings follows v3 Live")
        XCTAssertFalse(try row(.speech, vm).isMixed)
    }

    func testUnavailableModelReasonsOnInlineSpeechRows() {
        let planner = SharedModelPlanner(reach: { _, _, _ in .notListed }, route: { _ in nil })
        let choice = FeatureRoute(account: .soniox, model: "missing")
        XCTAssertEqual(planner.plan(choice, for: .dropFast).skipReason, "Soniox doesn't offer missing here")
        XCTAssertEqual(planner.plan(choice, for: .meetings).skipReason, "Soniox has no recorded-audio model")
    }

    func test_speech_provider_without_a_usable_recorded_model_says_which_feature_missed_out() async throws {
        let env = try makeEnv(keyed: [.soniox])
        env.checks.store(.failed(reason: "answered 403"),
                         for: ModelCheckKey(account: ProviderAccount.soniox.storageID, model: ModelRegistry.sonioxRecordedModel, use: .asyncSTT),
                         adapterVersion: 1, at: Date())
        let vm = env.makeViewModel()
        await vm.selectShared(model: ModelRegistry.sonioxRealtimeModel, account: .soniox, kind: .speech, replaceCustom: false)
        XCTAssertNil(env.routing.route(for: .meetings))
        XCTAssertEqual(env.routing.route(for: .dropSmart)?.model, ModelRegistry.sonioxRealtimeModel)
        let shared = try row(.speech, vm)
        XCTAssertEqual(shared.label, "Soniox · stt-rt-v6 · 1 not set")
        XCTAssertEqual(shared.uncovered.map(\.feature), [.meetings])
        XCTAssertEqual(shared.notes.count, 1)
        XCTAssertTrue(shared.notes[0].hasPrefix("Meetings: "), shared.notes[0])
        XCTAssertTrue(APIAndModelsView.sharedStatusLines(shared).allSatisfy { $0.hasPrefix("Meetings: ") })
    }

    // OpenAI speech on the shared OpenAI key: one pick in Speech sets the four
    // live features; Meetings has no OpenAI model and says so. The picker
    // has an OpenAI section with the live models and the turn-based ones from
    // the catalog, the diarizing model left out.
    // WHY: .project-docs/decisions/2026-11-22-openai-speech-provider.md
    func test_openai_speech_pick_sets_live_features_and_names_meetings() async throws {
        let catalog = try ModelCatalogFetcher.parseOpenAI(Data(#"""
        {"data":[{"id":"gpt-live-transcribe","created":1790000000},{"id":"gpt-realtime-whisper"},
                 {"id":"gpt-4o-mini-transcribe"},{"id":"gpt-4o-transcribe-diarize"},{"id":"gpt-6"},
                 {"id":"gpt-realtime-translate"}]}
        """#.utf8))
        let env = try makeEnv(snapshots: [.openAI: fresh(catalog)], keyed: [.openAI])
        let vm = env.makeViewModel()

        // One live model on offer, with its price; the catalog's other
        // transcription models are not.
        // WHY: .project-docs/decisions/2026-11-22-openai-speech-provider.md
        let section = try XCTUnwrap(vm.sections(for: SharedModelKind.speech.pickerFeature).first { $0.account == .openAI })
        XCTAssertEqual(section.options.map(\.model), ["gpt-live-transcribe"])
        XCTAssertNil(section.options.first?.hint)
        XCTAssertEqual(section.options.first?.priceLabel, "$0.017 per min")

        let picked = await vm.selectShared(model: ModelRegistry.openAILiveModel, account: .openAI,
                                           kind: .speech, replaceCustom: false)
        XCTAssertTrue(picked)
        XCTAssertTrue(env.probe.calls.isEmpty, "built-in speech models need no check")
        for feature in [AIFeature.dropFast, .dropSmart, .agentVoice, .voiceSearch] {
            XCTAssertEqual(env.routing.route(for: feature), FeatureRoute(account: .openAI, model: "gpt-live-transcribe"))
        }
        XCTAssertNil(env.routing.route(for: .meetings))
        let shared = try row(.speech, vm)
        XCTAssertEqual(shared.label, "OpenAI · gpt-live-transcribe · 1 not set")
        XCTAssertEqual(shared.uncovered.map(\.feature), [.meetings])
        XCTAssertEqual(shared.uncovered.first?.skipReason, "OpenAI can't serve Meetings")
    }

    func test_self_hosted_server_serves_its_kinds_with_one_check_each() async throws {
        let env = try makeEnv(keyed: [])
        let server = env.routing.addServer(name: "Lab", baseURL: "http://localhost:8000/v1")
        env.routing.addModel(ServerModel(name: "whisper-large-v3", kind: .transcription, checked: true), toServer: server.id)
        env.routing.addModel(ServerModel(name: "qwen3:8b", kind: .llm, checked: true), toServer: server.id)
        let account = ProviderAccount.server(server.id)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        try JSONEncoder().encode([account.storageID: fresh([CatalogModel(id: "whisper-large-v3"), CatalogModel(id: "qwen3:8b")])])
            .write(to: file)
        let env2 = Env(defaults: env.defaults, routing: env.routing, keys: env.keys, catalogs: ModelCatalogStore(fileURL: file, fetcher: Offline()),
                       checks: env.checks, keyStatuses: env.keyStatuses)
        let vm = env2.makeViewModel()

        await vm.selectShared(model: "whisper-large-v3", account: account, kind: .speech, replaceCustom: false)
        for feature in SharedModelKind.speech.features {
            XCTAssertEqual(env.routing.route(for: feature), FeatureRoute(account: account, model: "whisper-large-v3"), "\(feature)")
        }
        XCTAssertEqual(env2.probe.calls.map(\.use), [.realtimeSTT], "Meetings on a server use the same live check")

        await vm.selectShared(model: "qwen3:8b", account: account, kind: .llm, replaceCustom: false)
        for feature in [AIFeature.dropSmartCleanup, .dropEdit, .meetingNotes, .translation] {
            XCTAssertEqual(env.routing.route(for: feature)?.model, "qwen3:8b")
        }
        XCTAssertEqual(env2.probe.calls.map(\.use), [.realtimeSTT, .chat])
        let text = try row(.llm, vm)
        XCTAssertEqual(text.label, "localhost:8000 · qwen3:8b", "a server is named by its address")
        XCTAssertTrue(text.uncovered.isEmpty)
    }

    func test_a_failed_check_changes_nothing_and_says_why() async throws {
        let env = try makeEnv(snapshots: [.anthropic: fresh([llm("claude-opus-5")])], keyed: [.anthropic])
        env.probe.answer(.failed(reason: "answered 404"))
        let vm = env.makeViewModel()
        let applied = await vm.selectShared(model: "claude-opus-5", account: .anthropic, kind: .llm, replaceCustom: false)
        XCTAssertFalse(applied)
        XCTAssertTrue(SharedModelKind.llm.features.allSatisfy { env.routing.route(for: $0) == nil })
        let notes = try row(.llm, vm).notes
        XCTAssertTrue(notes.contains { $0.contains("answered 404") }, "\(notes)")
    }

    /// A server serves a model only as the kind the user added it as. Its
    /// LLM is refused in the shared Speech row like in Advanced, before any
    /// check or write, and so is a name the user never added; adding it as
    /// Transcription makes it a speech model.
    // WHY: .project-docs/decisions/2026-11-22-server-explicit-models.md
    func test_server_llm_is_refused_as_speech_until_added_as_transcription() async throws {
        let env = try makeEnv(keyed: [])
        let server = env.routing.addServer(name: "Lab", baseURL: "http://localhost:11434/v1")
        env.routing.addModel(ServerModel(name: "qwen3:8b", kind: .llm, checked: true), toServer: server.id)
        let account = ProviderAccount.server(server.id)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        try JSONEncoder().encode([account.storageID: fresh([CatalogModel(id: "qwen3:8b"), CatalogModel(id: "parakeet-rt")])]).write(to: file)
        let env2 = Env(defaults: env.defaults, routing: env.routing, keys: env.keys, catalogs: ModelCatalogStore(fileURL: file, fetcher: Offline()),
                       checks: env.checks, keyStatuses: env.keyStatuses)
        let vm = env2.makeViewModel()
        XCTAssertNil(vm.sharedSections(.speech).first { $0.account == account }, "no Transcription model: no speech section")
        XCTAssertEqual(vm.sharedSections(.llm).first { $0.account == account }?.options.map(\.model), ["qwen3:8b"])

        // Advanced refuses it without a check.
        await vm.select(model: "qwen3:8b", account: account, for: .dropFast)
        XCTAssertNil(env.routing.route(for: .dropFast))

        for model in ["qwen3:8b", "parakeet-rt"] {
            let applied = await vm.selectShared(model: model, account: account, kind: .speech, replaceCustom: false)
            XCTAssertFalse(applied, model)
        }
        XCTAssertTrue(env2.probe.calls.isEmpty, "\(env2.probe.calls)")
        XCTAssertTrue(SharedModelKind.speech.features.allSatisfy { env.routing.route(for: $0) == nil })
        let notes = try row(.speech, vm).notes
        XCTAssertEqual(notes.count, SharedModelKind.speech.features.count)
        XCTAssertTrue(notes.allSatisfy { $0.contains("Not added to Ollama · localhost:11434 as a Transcription model") }, "\(notes)")

        // Added as Transcription, the same name is a speech model too.
        XCTAssertNil(vm.addServerModel("qwen3:8b", kind: .transcription, checked: true, to: account))
        let typed = await vm.selectShared(model: "qwen3:8b", account: account, kind: .speech, replaceCustom: false)
        XCTAssertTrue(typed)
        for feature in SharedModelKind.speech.features {
            XCTAssertEqual(env.routing.route(for: feature), FeatureRoute(account: account, model: "qwen3:8b"), "\(feature)")
        }
    }

    /// Build queue 397: the rows are recomputed when Settings opens and on
    /// every preference change, so they must not build picker lists. A
    /// 2,500-model OpenRouter cache cost 3.7 s on the main actor when they did.
    func test_rows_stay_fast_with_a_large_cached_catalog() throws {
        let models = (0..<2_500).map { llm("vendor/model-\($0)") }
        let env = try makeEnv(snapshots: [.openRouter: fresh(models)], keyed: [.openRouter])
        env.routing.setRoute(FeatureRoute(account: .openRouter, model: "vendor/model-1200"), for: .dropSmartCleanup)
        let start = Date()
        let vm = env.makeViewModel()
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(try row(.llm, vm).label, "OpenRouter · vendor/model-1200 · 3 not set")
        XCTAssertLessThan(elapsed, 1.0, "view model init took \(elapsed) s")
    }

    // MARK: - Offscreen renders

    /// The top of Models in three states: nothing set, both rows filled, and
    /// an Advanced override ("· 1 custom"). Written to
    /// `WHYTAP_MODEL_METADATA_RENDER_DIR` when set; always compared by bytes.
    func testVisibleOverridesDoNotQueryEveryOpenRouterRouteOrProbeAModel() async throws {
        struct SharedOnly: OpenRouterEndpointsFetching {
            func endpoints(model: String, apiKey: String) async throws -> [OpenRouterEndpoint] {
                XCTAssertEqual(model, "test/shared", "Per-feature metadata waits for its menu")
                return []
            }
        }
        let env = try makeEnv(snapshots: [.openRouter: fresh([llm("test/shared"), llm("test/custom")])],
                              keyed: [.openRouter])
        for feature in SharedModelKind.llm.features {
            let model = feature == .translation ? "test/custom" : "test/shared"
            env.routing.setRoute(FeatureRoute(account: .openRouter, model: model), for: feature)
        }
        let vm = APIAndModelsViewModel(routing: env.routing, keys: env.keys, catalogs: env.catalogs, checks: env.checks,
                                       keyStatuses: env.keyStatuses, keyChecker: AlwaysValid(), probe: env.probe,
                                       endpoints: SharedOnly(), inputLanguage: { nil })
        let before = env.routing.state
        _ = try await render(vm, name: "inline-custom", focus: .translation)
        XCTAssertNil(vm.providerLists["test/custom"])
        XCTAssertTrue(env.probe.calls.isEmpty)
        XCTAssertEqual(env.routing.state, before)
    }

    func test_openrouter_speed_discovery_does_not_require_opening_advanced() async throws {
        struct PriorityEndpoints: OpenRouterEndpointsFetching {
            func endpoints(model: String, apiKey: String) async throws -> [OpenRouterEndpoint] {
                [.init(tag: "test/fast", providerName: "Test", quantization: nil, latencyMs: nil,
                       tokensPerSecond: nil, isUp: true, serviceTier: "priority")]
            }
        }
        let route = FeatureRoute(account: .openRouter, model: "test/model")
        let env = try makeEnv(snapshots: [.openRouter: fresh([llm(route.model)])], keyed: [.openRouter])
        for feature in SharedModelKind.llm.features { env.routing.setRoute(route, for: feature) }
        let vm = APIAndModelsViewModel(routing: env.routing, keys: env.keys, catalogs: env.catalogs, checks: env.checks,
                                       keyStatuses: env.keyStatuses, keyChecker: AlwaysValid(), probe: env.probe,
                                       endpoints: PriorityEndpoints(), inputLanguage: { nil })
        XCTAssertFalse(vm.llmSettings.isAvailable(for: route))
        _ = try await render(vm, name: "shared-speed-router")
        XCTAssertTrue(vm.llmSettings.isAvailable(for: route))
        XCTAssertTrue(env.probe.calls.isEmpty)
    }

    func test_llm_speed_menu_tracks_the_shared_model_and_custom_routes() async throws {
        let env = try makeEnv(snapshots: [.openAI: fresh([llm("gpt-6.2-sol"), llm("gpt-5.5")])],
                              keyed: [.openAI, .elevenLabs])
        let vm = env.makeViewModel()
        await vm.selectShared(model: ModelRegistry.elevenLabsRealtimeModel, account: .elevenLabs,
                              kind: .speech, replaceCustom: false)
        XCTAssertTrue(vm.llmRows.allSatisfy { vm.currentRoute(for: $0.feature) == nil })
        await vm.selectShared(model: "gpt-6.2-sol", account: .openAI, kind: .llm, replaceCustom: false)
        let shared = try XCTUnwrap(vm.currentRoute(for: .dropSmartCleanup))
        XCTAssertEqual(shared, FeatureRoute(account: .openAI, model: "gpt-6.2-sol"))
        XCTAssertEqual(vm.llmRows.map(\.feature), SharedModelKind.llm.features)
        XCTAssertFalse(vm.llmSettings.isEnabled(for: .translation, route: shared))
        let auto = try await render(vm, name: "shared-speed-auto")
        vm.llmSettings.setEnabled(true, for: nil, route: shared)
        vm.llmSettings.setEffort("high", for: nil, route: shared)
        let priority = try await render(vm, name: "shared-speed-priority")
        XCTAssertNotEqual(auto, priority)
        vm.llmSettings.setEnabled(false, for: .dropSmartCleanup, route: shared)
        vm.llmSettings.setEffort("low", for: .dropSmartCleanup, route: shared)
        let advanced = try await render(vm, name: "shared-advanced", focus: .dropSmart)
        XCTAssertNotEqual(advanced, priority)
        _ = try await render(vm, name: "shared-inherited", focus: .meetings)
        _ = try await render(vm, name: "shared-speed-dark", width: 580, dark: true)
        XCTAssertEqual(env.probe.calls.count, 1)
        await vm.select(model: "gpt-5.5", account: .openAI, for: .translation)
        let custom = try XCTUnwrap(vm.currentRoute(for: .translation))
        XCTAssertNil(vm.llmSettings.effort(for: .translation, route: custom))
        XCTAssertFalse(vm.llmSettings.isEnabled(for: .translation, route: custom))
        XCTAssertFalse(vm.llmSettings.isEnabled(for: .dropSmartCleanup, route: shared))
        XCTAssertTrue(vm.llmSettings.isEnabled(for: .meetingNotes, route: shared))
        XCTAssertEqual(vm.currentRoute(for: .dropSmartCleanup), shared)
        _ = try await render(vm, name: "feature-model-custom", focus: .translation)
    }

    func test_one_feature_can_change_provider_without_inheriting_options_or_moving_other_routes() async throws {
        let openAI = FeatureRoute(account: .openAI, model: "gpt-6.2-sol")
        let claude = CatalogModel(id: "claude-test", uses: [.chat], effortLevels: ["medium", "high"])
        let env = try makeEnv(snapshots: [.openAI: fresh([llm(openAI.model)]), .anthropic: fresh([claude])],
                              keyed: [.openAI, .anthropic])
        for feature in SharedModelKind.llm.features { env.routing.setRoute(openAI, for: feature) }
        let vm = env.makeViewModel()
        let settings = vm.llmSettings
        settings.setEnabled(true, for: .meetingNotes, route: openAI)
        settings.setEffort("low", for: .meetingNotes, route: openAI)
        XCTAssertEqual(Set(vm.sections(for: .meetingNotes).map(\.account)), [.openAI, .anthropic])
        await vm.select(model: claude.id, account: .anthropic, for: .meetingNotes)
        let custom = try XCTUnwrap(vm.currentRoute(for: .meetingNotes))
        XCTAssertEqual(custom.account, .anthropic)
        XCTAssertFalse(settings.isAvailable(for: custom))
        XCTAssertNil(settings.effort(for: .meetingNotes, route: custom, catalogs: vm.llmCatalogs))
        settings.setEffort("high", for: .meetingNotes, route: custom, catalogs: vm.llmCatalogs)
        XCTAssertEqual(vm.currentRoute(for: .dropSmartCleanup), openAI)
        XCTAssertFalse(settings.isEnabled(for: .dropSmartCleanup, route: openAI))
        _ = try await render(vm, name: "mixed-provider-options", focus: .meetings)
        await vm.select(model: openAI.model, account: .openAI, for: .meetingNotes)
        XCTAssertEqual(vm.currentRoute(for: .meetingNotes), openAI)
        XCTAssertTrue(settings.isEnabled(for: .meetingNotes, route: openAI))
        XCTAssertEqual(settings.effort(for: .meetingNotes, route: openAI), "low")
    }

    func test_shared_change_can_keep_a_pinned_provider_and_reset_only_that_exception() async throws {
        let previous = FeatureRoute(account: .openRouter, model: "test/old")
        let proposed = FeatureRoute(account: .openRouter, model: "test/new")
        let env = try makeEnv(snapshots: [.openRouter: fresh([llm(previous.model), llm(proposed.model)])], keyed: [.openRouter])
        let vm = env.makeViewModel()
        await vm.selectShared(model: previous.model, account: previous.account, kind: .llm, replaceCustom: false)
        vm.selectProvider("pin", for: .meetingNotes)
        XCTAssertEqual(vm.customModels(in: try row(.llm, vm), replacingWith: proposed), [.meetingNotes])
        await vm.selectShared(model: proposed.model, account: proposed.account, kind: .llm, replaceCustom: false)
        let restored = env.makeViewModel(reloading: true)
        XCTAssertEqual(restored.currentRoute(for: .meetingNotes), FeatureRoute(account: .openRouter, model: previous.model, provider: "pin"))
        XCTAssertEqual(restored.currentRoute(for: .translation), proposed)
        await restored.useSharedLLM(for: .meetingNotes)
        XCTAssertEqual(restored.currentRoute(for: .meetingNotes), proposed)
        XCTAssertTrue(try row(.llm, restored).custom.isEmpty)
    }

    func test_failed_return_to_shared_keeps_the_custom_model_and_saved_options() async throws {
        let shared = FeatureRoute(account: .anthropic, model: "claude-test")
        let custom = FeatureRoute(account: .openAI, model: "gpt-6.2-sol")
        let env = try makeEnv(snapshots: [.anthropic: fresh([llm(shared.model)]), .openAI: fresh([llm(custom.model)])],
                              keyed: [.anthropic, .openAI])
        for feature in SharedModelKind.llm.features { env.routing.setRoute(shared, for: feature) }
        env.routing.setRoute(custom, for: .translation)
        let vm = env.makeViewModel()
        vm.llmSettings.setEnabled(true, for: .translation, route: custom)
        env.probe.answer(.failed(reason: "No access"))
        await vm.useSharedLLM(for: .translation)
        XCTAssertEqual(vm.currentRoute(for: .translation), custom)
        XCTAssertTrue(vm.llmSettings.isEnabled(for: .translation, route: custom))
        XCTAssertEqual(try row(.llm, vm).choice, shared)
    }

    func test_advanced_overrides_do_not_replace_the_default_even_when_they_outnumber_followers() async throws {
        let shared = FeatureRoute(account: .openAI, model: "gpt-6.2-sol")
        let custom = FeatureRoute(account: .anthropic, model: "claude-test")
        let env = try makeEnv(snapshots: [.openAI: fresh([llm(shared.model)]), .anthropic: fresh([llm(custom.model)])],
                              keyed: [.openAI, .anthropic])
        let vm = env.makeViewModel()
        await vm.selectShared(model: shared.model, account: shared.account, kind: .llm, replaceCustom: false)
        vm.llmSettings.setEnabled(true, for: nil, route: shared)
        vm.llmSettings.setEffort("high", for: nil, route: shared)
        vm.llmSettings.setEnabled(false, for: .meetingNotes, route: shared)
        vm.llmSettings.setEffort(nil, for: .meetingNotes, route: shared)
        for feature in SharedModelKind.llm.features where feature != .dropSmartCleanup {
            await vm.select(model: custom.model, account: custom.account, for: feature)
            XCTAssertEqual(try row(.llm, vm).choice, shared)
        }
        let restored = env.makeViewModel(reloading: true)
        XCTAssertEqual(try row(.llm, restored).choice, shared)
        for feature in SharedModelKind.llm.features {
            XCTAssertEqual(restored.currentRoute(for: feature), feature == .dropSmartCleanup ? shared : custom)
        }
        await restored.useSharedLLM(for: .meetingNotes)
        let reset = env.makeViewModel(reloading: true)
        XCTAssertEqual(reset.currentRoute(for: .meetingNotes), shared)
        XCTAssertTrue(reset.llmSettings.isEnabled(for: .meetingNotes, route: shared))
        XCTAssertEqual(reset.llmSettings.effort(for: .meetingNotes, route: shared), "high")
        XCTAssertEqual(reset.currentRoute(for: .translation), custom)
        XCTAssertFalse(reset.llmSettings.isEnabled(for: .translation, route: custom))
    }

    func test_catalog_levels_are_shared_with_the_request_resolver() async throws {
        let router = CatalogModel(id: "test/model", uses: [.chat], reasoning:
            .init(mandatory: true, supportedEfforts: ["minimal", "low", "high", "unknown"]))
        let claude = CatalogModel(id: "claude-test", uses: [.chat], effortLevels: ["medium", "high"])
        let env = try makeEnv(snapshots: [.openRouter: fresh([router]), .anthropic: fresh([claude])],
                              keyed: [.openRouter, .anthropic])
        let vm = env.makeViewModel()
        for (account, model, levels) in [(ProviderAccount.openRouter, router, ["minimal", "low", "high"]),
                                         (.anthropic, claude, ["medium", "high"])] {
            let route = FeatureRoute(account: account, model: model.id)
            env.routing.setRoute(route, for: .translation)
            let settings = vm.llmSettings
            XCTAssertEqual(settings.efforts(for: route, catalogs: vm.llmCatalogs), levels)
            settings.setEffort("high", for: .translation, route: route, catalogs: vm.llmCatalogs)
            let resolver = DirectLLMRouteResolver(feature: .translation, routing: env.routing,
                                                   keys: env.keys)
            let current = try await resolver.routeIfEnabled(catalogs: env.catalogs)
            XCTAssertEqual(current?.endpoint.reasoningEffort, "high")
            XCTAssertEqual(current?.endpoint.requestsPriority, false)
            env.catalogs.forget(account)
            let refreshed = try await resolver.routeIfEnabled(catalogs: env.catalogs)
            XCTAssertNil(refreshed?.endpoint.reasoningEffort)
        }
    }

    func test_render_shared_rows_empty_filled_and_with_an_override() async throws {
        let env = try makeEnv(snapshots: [.anthropic: fresh([llm("claude-opus-5"), llm("claude-haiku-5-5")])],
                              keyed: [.elevenLabs, .anthropic])
        let vm = env.makeViewModel()
        let empty = try await render(vm, name: "shared-empty")
        await vm.selectShared(model: ModelRegistry.elevenLabsRealtimeModel, account: .elevenLabs, kind: .speech, replaceCustom: false)
        await vm.selectShared(model: "claude-opus-5", account: .anthropic, kind: .llm, replaceCustom: false)
        let filled = try await render(vm, name: "shared-filled")
        await vm.select(model: "claude-haiku-5-5", account: .anthropic, for: .translation)
        XCTAssertEqual(try row(.llm, vm).label, "Anthropic · claude-opus-5 · 1 custom")
        let custom = try await render(vm, name: "shared-override")
        XCTAssertNotEqual(empty, filled)
        XCTAssertNotEqual(filled, custom)
    }

    private func render(_ vm: APIAndModelsViewModel, name: String, width: CGFloat = 720, dark: Bool = false,
                        focus: AIFeature? = nil) async throws -> Data {
        let view = APIAndModelsView(viewModel: vm, focusedFeature: .constant(focus))
            .background(MacSettingsTheme.bgContent)
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = NSSize(width: width, height: focus == nil ? 480 : 1020)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.isVisible)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        if let output = ProcessInfo.processInfo.environment["WHYTAP_MODEL_METADATA_RENDER_DIR"] {
            try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("\(name).png"))
        }
        return png
    }

    // MARK: - OpenAI Sol and the Agent check (orchestrator task 78, REV 2)

}
