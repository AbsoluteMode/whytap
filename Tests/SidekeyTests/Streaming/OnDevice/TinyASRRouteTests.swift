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
        for feature in [AIFeature.dropFast, .dropSmart, .agentVoice, .voiceSearch, .meetings] {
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
        for feature in [AIFeature.subtitlesAudio, .dropSmartCleanup, .meetingNotes, .agent] {
            XCTAssertThrowsError(try ready.resolve(route, for: feature)) {
                XCTAssertEqual($0 as? FeatureRouteError, .notSet(feature))
            }
        }
    }

    func testFactoryKeepsTheLocalRouteAndRefusesUnrelatedLanguages() throws {
        let (store, vocab) = try fixture()
        let resolver = FeatureRouteResolver(routing: store, onDevice: .unavailable, tinyASRReady: { true })
        let factory = TranscriptionSessionFactory(resolver: resolver, vocab: vocab, makeAdapter: { _ in
            XCTFail("Must not open an adapter")
            throw FeatureRouteError.notSet(.dropFast)
        }, makeOnDeviceSession: { _, _ in
            XCTFail("Must not construct a Parakeet session")
            return OnDeviceTranscriptionSession(language: nil)
        })
        for feature in [AIFeature.dropFast, .dropSmart, .agentVoice, .voiceSearch] {
            store.setRoute(route, for: feature)
            #if WHYTAP_OWNER_TINYASR && arch(arm64)
            for language in [nil, "en", "ru", "uk"] {
                XCTAssertTrue(try factory.make(feature: feature, language: language) is OnDeviceTranscriptionSession)
            }
            XCTAssertThrowsError(try factory.make(feature: feature, language: "de")) {
                XCTAssertEqual($0 as? FeatureRouteError, .invalidLanguageConfiguration(feature, .unsupportedTinyASRLanguage))
            }
            #else
            XCTAssertThrowsError(try factory.make(feature: feature, language: "ru"))
            #endif
        }
        let live = LiveUtterance()
        #if WHYTAP_OWNER_TINYASR && arch(arm64)
        XCTAssertTrue(try factory.makeLive(audio: live, language: nil) is OnDeviceTranscriptionSession)
        XCTAssertThrowsError(try factory.makeLive(audio: live, language: "de")) {
            XCTAssertEqual($0 as? FeatureRouteError, .invalidLanguageConfiguration(.agentVoice, .unsupportedTinyASRLanguage))
        }
        #else
        XCTAssertThrowsError(try factory.makeLive(audio: live, language: "ru"))
        #endif
    }

    private func meetingAdapter() throws -> BYOKTranscriptionAdapter {
        let (store, _) = try fixture()
        store.setRoute(route, for: .meetings)
        let resolver = FeatureRouteResolver(routing: store, onDevice: .unavailable, tinyASRReady: { true })
        return try RealtimeAdapterFactory.makeMetered(resolver.resolve(.meetings))
    }

    func testMeetingUsesTinyASRAndChecksLanguageBeforeAcceptingAudio() async throws {
        #if WHYTAP_OWNER_TINYASR && arch(arm64)
        let adapter = try XCTUnwrap(meetingAdapter() as? OnDeviceStreamingAdapter)
        XCTAssertTrue(adapter.decoder is TinyASRDecoder)
        XCTAssertFalse(adapter.livePartials)
        do {
            _ = try await adapter.open(language: "de", terms: [])
            XCTFail("Meeting opened with an unsupported language")
        } catch {
            XCTAssertEqual(error as? SpeechLanguageConfigurationError, .unsupportedTinyASRLanguage)
        }
        let stream = try await adapter.open(language: "auto", terms: [])
        await stream.close()
        #else
        XCTAssertThrowsError(try meetingAdapter())
        #endif
    }

    #if WHYTAP_OWNER_TINYASR && arch(arm64)
    private func syntheticWAV() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_TINYASR_SYNTHETIC_WAV"], !path.isEmpty else {
            throw XCTSkip("Requires an opt-in synthetic fixture")
        }
        return URL(fileURLWithPath: path)
    }

    func testSyntheticSessionAndRetryAgree() async throws {
        let wav = try Data(contentsOf: syntheticWAV())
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

    func testSyntheticLiveUsesProvidedAudioAndMatchesTinyASRRetry() async throws {
        let pcm = OnDeviceBatchTranscriber.pcm16(from: try Data(contentsOf: syntheticWAV()))
        let (store, vocab) = try fixture()
        store.setRoute(route, for: .agentVoice)
        let resolver = FeatureRouteResolver(routing: store, onDevice: .unavailable, tinyASRReady: { true })
        let factory = TranscriptionSessionFactory(resolver: resolver, vocab: vocab)
        let live = LiveUtterance()
        let session = try factory.makeLive(audio: live, language: "ru")
        let task = Task { await session.run() }
        live.push(pcm)
        await session.stop()
        guard case .transcript(let text) = await task.value else { return XCTFail("No Live transcript") }
        XCTAssertFalse(text.isEmpty)
        XCTAssertEqual(session.capturedAudioPCM16().count, pcm.count)
        let batch = ProviderBatchTranscriber(route: { .onDevice(model: TinyASRSupport.modelID) })
        let retry = try await batch.transcribe(audio: pcm, language: "ru")
        XCTAssertTrue(retry == text)
    }

    func testSyntheticMeetingContinuesAfterANoisyEmptyPhraseThatWouldRequireRetry() async throws {
        let wav = try syntheticWAV()
        let adapter = try meetingAdapter()
        let stream = try await adapter.open(language: "ru", terms: [])
        // An isolated full-scale click exceeds the 100 ms RMS guard but
        // contains no words. Leave a long enough pause to end the phrase.
        let click = Data([0xff, 0x7f]) + Data(repeating: 0, count: 31_998)
        let batch = ProviderBatchTranscriber(route: { .onDevice(model: TinyASRSupport.modelID) })
        do {
            _ = try await batch.transcribe(audio: click, language: "ru")
            XCTFail("Expected Retry for an empty whole take")
        } catch {
            XCTAssertEqual(error as? OnDeviceSpeechError, .modelNoText)
        }
        await stream.sendAudio(click)
        await stream.sendAudio(try MeetingPCM16WAVReader.readPCM16Data(from: wav))
        await stream.endInput()
        var sawWords = false
        var completed = false
        for await event in stream.events {
            switch event {
            case .final(let words): sawWords = sawWords || !words.isEmpty
            case .done: completed = true
            case .partial, .error: XCTFail("Unexpected meeting event")
            }
        }
        await stream.close()
        XCTAssertTrue(sawWords && completed)
    }
    #endif
}
