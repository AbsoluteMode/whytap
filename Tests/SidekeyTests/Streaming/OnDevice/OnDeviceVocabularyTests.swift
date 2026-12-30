import XCTest
@testable import Sidekey

@MainActor
final class OnDeviceVocabularyTests: XCTestCase {
    @MainActor
    private final class Decoder: OnDeviceSpeechDecoding {
        var previews = 0
        var finals = [[String]]()
        func decode(samples: [Float], language: String?) async throws -> String {
            previews += 1
            return "preview"
        }

        func decodeFinal(samples: [Float], language: String?, terms: [String]) async throws -> String {
            finals.append(terms)
            return "final"
        }
    }

    func test_terms_keep_first_spelling_and_skip_unusable_entries() {
        let terms = ["  SQLite ", "sqlite", "Я", " Go ", "a b", "", "Мой проект", String(repeating: "x", count: 51)]
        XCTAssertEqual(ParakeetSpeechDecoder.vocabulary(terms).map(\.text), ["SQLite", "Мой проект"])
        XCTAssertEqual(ParakeetSpeechDecoder.vocabulary((0...1_000).map { "term\($0)" }).count, 1_000)
    }

    func test_only_the_final_pass_receives_the_take_vocabulary() async {
        let audio = CapturingStubAudioSource(captured: Data())
        let decoder = Decoder()
        let session = OnDeviceTranscriptionSession(
            audioEngine: audio, decoder: decoder, language: "ru", vocabulary: ["SQLite"]
        )
        async let result = session.run()
        audio.emit(Data(repeating: 1, count: 16_000))
        await assertEventually("preview decoded without terms") { decoder.previews == 1 }
        XCTAssertTrue(decoder.finals.isEmpty)
        await session.stop()
        audio.stop()
        let outcome = await result
        XCTAssertEqual(outcome, .transcript("final"))
        XCTAssertEqual(decoder.finals, [["SQLite"]])
    }

    func test_batch_reads_current_vocabulary_including_removal_on_retry() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = VocabularyCache(defaults: defaults)
        let decoder = Decoder()
        let batch = ProviderBatchTranscriber(
            route: { .onDevice(model: "parakeet-ultra") }, terms: { cache.terms },
            onDevice: OnDeviceBatchTranscriber(readiness: .ready, decoder: decoder)
        )
        for terms in [["SQLite"], ["Whytap"], []] {
            cache.setTerms(terms)
            _ = try await batch.transcribe(audio: Data(repeating: 1, count: 16_000), language: "ru")
        }
        XCTAssertEqual(decoder.finals, [["SQLite"], ["Whytap"], []])
        XCTAssertEqual(decoder.previews, 0)
    }

    /// Optional offline fixture with a copy of parakeet-ultra-coreml and a
    /// mono 16 kHz signed PCM16 ru.wav. Does not use the app's model store.
    func test_real_ultra_keeps_parallel_vocabularies_isolated() async throws {
        guard let folder = ProcessInfo.processInfo.environment["WHYTAP_ULTRA_FIXTURE"] else {
            throw XCTSkip("Requires a local Parakeet Ultra fixture")
        }
        let root = URL(fileURLWithPath: folder)
        let wav = try Data(contentsOf: root.appendingPathComponent("ru.wav"))
        let store = OnDeviceSpeechModelStore(
            rootDirectory: root, history: OnDeviceModelPreparationTests.MemoryHistory()
        )
        let plain = try await store.acquire()
        let a = try await store.acquire(within: nil, vocabulary: ParakeetSpeechDecoder.vocabulary(["SQLite"]))
        let b = try await store.acquire(within: nil, vocabulary: ParakeetSpeechDecoder.vocabulary(["Whytap"]))
        XCTAssertTrue(a !== b && a !== plain && b !== plain)
        await store.release()
        await store.release()
        await store.release()

        let decoder = ParakeetSpeechDecoder(store: store)
        let batch = OnDeviceBatchTranscriber(readiness: .ready, decoder: decoder)
        let before = try await batch.transcribe(audio: wav, language: "ru")
        XCTAssertFalse(before.isEmpty)
        async let final = batch.transcribe(audio: wav, language: "ru", terms: ["SQLite"])
        async let simultaneous = batch.transcribe(audio: wav, language: "ru")
        let results = try await (final, simultaneous)
        XCTAssertFalse(results.0.isEmpty)
        XCTAssertTrue(results.1 == before)
        let after = try await batch.transcribe(audio: wav, language: "ru")
        XCTAssertTrue(after == before)
        let reused = try await store.acquire()
        XCTAssertTrue(reused === plain)
        await store.release()
    }
}
