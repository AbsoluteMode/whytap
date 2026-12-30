import XCTest
import WhytapCaseKit
@testable import Sidekey

/// The local decoders are independent. No real model, key, provider or
/// microphone participates in these Settings and App Control checks.
@MainActor
final class TinyASRPickerTests: XCTestCase {
    private let tiny = FeatureRoute(account: .thisMac, model: TinyASRSupport.modelID)

    private struct NoProbe: ModelProbing {
        func probe(_ route: ResolvedRoute, use: ModelUse, catalog: CatalogModel?) async -> ProbeOutcome {
            XCTFail("A local model selection must never run a provider probe")
            return .inconclusive(reason: "Unexpected probe")
        }
    }

    private func fixture(parakeet: Bool, available: Bool = true,
                         language: String? = "ru") throws -> (APIAndModelsViewModel, AIRoutingStore) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".json")
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file)
        }
        let box = InMemoryTokenStore.Box()
        let routing = AIRoutingStore(defaults: defaults)
        let vm = APIAndModelsViewModel(
            routing: routing, keys: ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) }),
            catalogs: ModelCatalogStore(fileURL: file), checks: ModelCheckStore(defaults: defaults),
            keyStatuses: KeyStatusStore(defaults: defaults), probe: NoProbe(), inputLanguage: { language },
            onDevice: parakeet ? .ready : .unavailable, tinyASRReady: { available },
            subtitleEngine: SubtitleAudioTranslate.Choice(defaults: defaults))
        return (vm, routing)
    }

    func testPickerOffersTinyASROnlyForIndividualDropRoutes() async throws {
        let (vm, routing) = try fixture(parakeet: true)
        for feature in AIFeature.activeCases {
            let results = ModelPickerSearch.results(in: vm.sections(for: feature), query: "TinyASR")
            if feature == .dropFast || feature == .dropSmart {
                XCTAssertEqual(results.map(\.displayName), ["TinyASR"])
                XCTAssertEqual(results.first?.option.model, tiny.model)
                XCTAssertEqual(results.first?.option.state, .verified)
                XCTAssertTrue(vm.sections(for: feature).flatMap(\.options).contains { $0.model == ModelRegistry.onDeviceSpeechModel })
            } else {
                XCTAssertTrue(results.isEmpty)
            }
        }
        let selected = await vm.select(model: tiny.model, account: .thisMac, for: .dropFast)
        XCTAssertTrue(selected)
        XCTAssertEqual(vm.rows.first { $0.feature == .dropFast }?.selectionLabel, "On this Mac · TinyASR")
        XCTAssertEqual(vm.currentModelStatus(for: .dropFast), .ok)
        XCTAssertEqual(routing.route(for: .dropFast), tiny)
        XCTAssertNil(vm.sharedRow(.speech)?.choice)
        XCTAssertFalse(vm.sharedSections(.speech).flatMap(\.options).contains { $0.model == tiny.model })
        let shared = await vm.selectShared(model: tiny.model, account: .thisMac, kind: .speech, replaceCustom: true)
        XCTAssertFalse(shared)
        XCTAssertNil(SharedModelPlanner.recordedCounterpart(of: tiny))
        XCTAssertNil(routing.route(for: .meetings))
        XCTAssertNil(routing.route(for: .dropSmart))
        let switched = await vm.select(model: ModelRegistry.onDeviceSpeechModel, account: .thisMac, for: .dropFast)
        XCTAssertTrue(switched)
        XCTAssertEqual(routing.route(for: .dropFast)?.model, ModelRegistry.onDeviceSpeechModel)
    }

    func testAppControlPicksTinyASRWithoutParakeetAndKeepsUnrelatedRoutes() async throws {
        let (vm, routing) = try fixture(parakeet: false)
        let previous = FeatureRoute(account: .elevenLabs, model: "live")
        routing.setRoute(previous, for: .dropSmart)
        let controller = AppControlController(routing: routing, models: vm)
        let listed = await controller.handle(AppControlRequest("list_models", arguments: [
            "feature": .string("dropFast"), "account": .string("thisMac")
        ]))
        XCTAssertTrue(listed.ok)
        XCTAssertEqual(listed.data.object?["total"], .int(1))
        XCTAssertEqual(listed.data.object?["models"]?.array?.first?.object?["model"], .string(tiny.model))
        func pick(_ model: String, _ feature: String) async -> AppControlResponse {
            await controller.handle(AppControlRequest("set_model", arguments: [
                "feature": .string(feature), "account": .string("thisMac"),
                "model": .string(model), "expected": .null
            ]))
        }
        let noParakeet = await pick(ModelRegistry.onDeviceSpeechModel, "dropFast")
        XCTAssertFalse(noParakeet.ok)
        let noMeetings = await pick(tiny.model, "meetings")
        XCTAssertFalse(noMeetings.ok)
        let chosen = await pick(tiny.model, "dropFast")
        XCTAssertTrue(chosen.ok)
        XCTAssertEqual(chosen.data.object?["route"]?.object?["model"], .string(tiny.model))
        XCTAssertEqual(routing.route(for: .dropFast), tiny)
        XCTAssertEqual(routing.route(for: .dropSmart), previous)
        XCTAssertNil(routing.route(for: .meetings))
        XCTAssertTrue(vm.sharedSections(.speech).isEmpty)
    }

    func testParakeetRemovalDoesNotClearTinyASRAndWrongLanguageShowsReason() async throws {
        let (vm, routing) = try fixture(parakeet: false, language: "de")
        routing.setRoute(FeatureRoute(account: .thisMac, model: ModelRegistry.onDeviceSpeechModel), for: .voiceSearch)
        let selected = await vm.select(model: tiny.model, account: .thisMac, for: .dropSmart)
        XCTAssertTrue(selected)
        vm.onDeviceModelChanged()
        XCTAssertNil(routing.route(for: .voiceSearch))
        XCTAssertEqual(routing.route(for: .dropSmart), tiny)
        XCTAssertEqual(vm.rows.first { $0.feature == .dropSmart }?.message,
                       SpeechLanguageConfigurationError.unsupportedTinyASRLanguage.localizedDescription)
    }

    func testUnavailableDecoderAndOtherFeaturesKeepExistingSelection() async throws {
        let (vm, routing) = try fixture(parakeet: true, available: false)
        let parakeet = FeatureRoute(account: .thisMac, model: ModelRegistry.onDeviceSpeechModel)
        routing.setRoute(parakeet, for: .dropFast)
        let unavailable = await vm.select(model: tiny.model, account: .thisMac, for: .dropFast)
        XCTAssertFalse(unavailable)
        XCTAssertEqual(routing.route(for: .dropFast), parakeet)
        let (ready, other) = try fixture(parakeet: true)
        let invalid = await ready.select(model: tiny.model, account: .thisMac, for: .agentVoice)
        XCTAssertFalse(invalid)
        XCTAssertNil(other.route(for: .agentVoice))
        XCTAssertEqual(FeatureRoute(account: .server(UUID()), model: tiny.model).modelDisplayName, tiny.model)
    }
}
