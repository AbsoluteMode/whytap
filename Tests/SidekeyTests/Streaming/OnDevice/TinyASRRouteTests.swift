import XCTest
@testable import Sidekey

@MainActor
final class TinyASRRouteTests: XCTestCase {
    private let route = FeatureRoute(account: .thisMac, model: TinyASRSupport.modelID)

    private func fixture() throws -> (AIRoutingStore, VocabularyCache) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return (AIRoutingStore(defaults: defaults), VocabularyCache(defaults: defaults))
    }

    func testSeparateLocalModelsAndFeatures() throws {
        let (store, _) = try fixture()
        let ready = FeatureRouteResolver(routing: store, onDevice: .unavailable, tinyASRReady: { true })
        let missing = FeatureRouteResolver(routing: store, onDevice: .ready, tinyASRReady: { false })
        for feature in [AIFeature.dropFast, .dropSmart] {
            store.setRoute(route, for: feature)
            let resolved = try ready.resolve(feature)
            XCTAssertEqual(resolved.model, route.model)
            XCTAssertNil(resolved.apiKey)
            XCTAssertNil(resolved.server)
            XCTAssertEqual(ProviderBatchRoute.make(for: resolved), .onDevice(model: route.model))
            XCTAssertThrowsError(try missing.resolve(feature)) {
                XCTAssertEqual($0 as? FeatureRouteError, .missingKey(feature))
            }
        }
        XCTAssertFalse(OnDeviceSpeechWarmup.usesThisMac(store.state))
        store.setRoute(FeatureRoute(account: .thisMac, model: ModelRegistry.onDeviceSpeechModel), for: .voiceSearch)
        XCTAssertTrue(OnDeviceSpeechWarmup.usesThisMac(store.state))
        for feature in [AIFeature.agentVoice, .voiceSearch, .meetings, .subtitlesAudio, .dropSmartCleanup] {
            XCTAssertThrowsError(try ready.resolve(route, for: feature)) {
                XCTAssertEqual($0 as? FeatureRouteError, .notSet(feature))
            }
        }
    }

    func testFactoryKeepsTheLocalRouteAndRefusesUnrelatedLanguages() throws {
        let (store, vocab) = try fixture()
        store.setRoute(route, for: .dropFast)
        let resolver = FeatureRouteResolver(routing: store, onDevice: .unavailable, tinyASRReady: { true })
        let factory = TranscriptionSessionFactory(resolver: resolver, vocab: vocab, makeAdapter: { _ in
            XCTFail("Must not open an adapter")
            throw FeatureRouteError.notSet(.dropFast)
        })
        #if WHYTAP_OWNER_TINYASR && arch(arm64)
        for language in [nil, "en", "ru", "uk"] {
            XCTAssertTrue(try factory.make(feature: .dropFast, language: language) is OnDeviceTranscriptionSession)
        }
        XCTAssertThrowsError(try factory.make(feature: .dropFast, language: "de")) {
            XCTAssertEqual($0 as? FeatureRouteError, .invalidLanguageConfiguration(.dropFast, .unsupportedTinyASRLanguage))
        }
        #else
        XCTAssertThrowsError(try factory.make(feature: .dropFast, language: "ru"))
        #endif
    }

    #if WHYTAP_OWNER_TINYASR && arch(arm64)
    func testSyntheticSessionAndRetryAgree() async throws {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_TINYASR_SYNTHETIC_WAV"] else {
            throw XCTSkip("Requires an opt-in synthetic fixture")
        }
        let wav = try Data(contentsOf: URL(fileURLWithPath: path))
        let pcm = OnDeviceBatchTranscriber.pcm16(from: wav)
        let audio = CapturingStubAudioSource(captured: pcm)
        let session = OnDeviceTranscriptionSession(audioEngine: audio, decoder: TinyASRDecoder.shared, language: "ru")
        async let result = session.run()
        while !audio.didStart { await Task.yield() }
        await session.stop()
        audio.stop()
        guard case .transcript(let text) = await result else { return XCTFail("No final transcript") }
        XCTAssertFalse(text.isEmpty)
        XCTAssertEqual(session.capturedAudioPCM16().count, pcm.count)
        let batch = ProviderBatchTranscriber(route: { .onDevice(model: TinyASRSupport.modelID) })
        let retry = try await batch.transcribe(audio: wav, language: "ru")
        XCTAssertTrue(retry == text)
    }
    #endif
}
