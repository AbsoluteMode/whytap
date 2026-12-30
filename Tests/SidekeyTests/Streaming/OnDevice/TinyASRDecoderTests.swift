#if WHYTAP_OWNER_TINYASR && arch(arm64)
import XCTest
@testable import Sidekey

final class TinyASRDecoderTests: XCTestCase {
    func testContextKeepsNamesTogetherAndSeparatesUnrelatedTerms() {
        let terms = ["  Whytap ", "whytap", "Алексей\t Журавлёв", "", "Go", "a b",
                     "Bad\0Entry", String(repeating: "a", count: 51), "TinyASR"]
        XCTAssertEqual(TinyASRDecoder.vocabularyContext(terms), "Whytap | Алексей Журавлёв | TinyASR")
        XCTAssertTrue(TinyASRDecoder.vocabularyContext([" ", "\0", "и"]).isEmpty)
        let full = (0...VocabularyCache.maxTermCount).map { "word\($0)" }
        XCTAssertEqual(TinyASRDecoder.vocabularyContext(full).components(separatedBy: " | ").count,
                       VocabularyCache.maxTermCount)
    }

    func test_explicit_language_has_to_belong_to_the_pack() throws {
        for code in [nil, "", " auto ", "AUTO"] {
            XCTAssertNil(try TinyASRSupport.languageCode(code))
        }
        XCTAssertEqual(try TinyASRSupport.languageCode("ru-RU"), "ru")
        XCTAssertEqual(try TinyASRSupport.languageCode("EN_us"), "en")
        XCTAssertEqual(try TinyASRSupport.languageCode("uk"), "uk")
        XCTAssertThrowsError(try TinyASRSupport.languageCode("fr"))
        XCTAssertThrowsError(try TinyASRSupport.languageCode("en,ru"))
    }

    func test_words_join_across_native_pieces_and_keep_paragraphs() throws {
        var text = ""
        try TinyASRDecoder.append(Data(#"[{"text":"Первая"},{"text":"строка"}]"#.utf8), to: &text)
        try TinyASRDecoder.append(Data(#"[{"text":".","join":true},{"text":"\n\n","join":true}]"#.utf8), to: &text)
        try TinyASRDecoder.append(Data(#"[{"text":"Second"},{"text":"line."}]"#.utf8), to: &text)
        XCTAssertEqual(text, "Первая строка.\n\nSecond line.")
        XCTAssertThrowsError(try TinyASRDecoder.append(Data(#"[{"join":true}]"#.utf8), to: &text))
    }

    func test_a_missed_word_offers_retry_but_silence_does_not() throws {
        let quiet = [Float](repeating: 0.001, count: 16_000)
        let voice = [Float](repeating: 0.05, count: 1_600)
        var click = quiet
        click[0] = 0.2
        XCTAssertEqual(try TinyASRDecoder.checkedResult("", samples: quiet), "")
        XCTAssertEqual(try TinyASRDecoder.checkedResult("", samples: click), "")
        XCTAssertEqual(try TinyASRDecoder.checkedResult("Yes", samples: voice), "Yes")
        XCTAssertThrowsError(try TinyASRDecoder.checkedResult("", samples: quiet + voice)) { error in
            XCTAssertEqual(error as? OnDeviceSpeechError, .modelNoText)
        }
    }

    func test_cancelled_take_does_not_load_the_model() async throws {
        let decoder = TinyASRDecoder()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await decoder.decode(samples: [0], language: "ru")
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled decode succeeded")
        } catch is CancellationError {}
        let loaded = await decoder.modelIsLoaded()
        XCTAssertFalse(loaded)
    }

    /// Opt in with a synthetic 16 kHz mono PCM16 WAV in Russian. No network,
    /// microphone or access to dictation history.
    func test_synthetic_replay() async throws {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_TINYASR_SYNTHETIC_WAV"], !path.isEmpty else {
            throw XCTSkip("Supply a synthetic WAV to run TinyASR")
        }
        let wav = try Data(contentsOf: URL(fileURLWithPath: path))
        let decoder = TinyASRDecoder()
        await decoder.prepareModel()
        let loaded = await decoder.modelIsLoaded()
        XCTAssertTrue(loaded)
        let batch = OnDeviceBatchTranscriber(readiness: .ready, decoder: decoder)
        for language in ["ru", nil] {
            let text = try await batch.transcribe(audio: wav, language: language)
            XCTAssertFalse(text.isEmpty)
            let silence = try await decoder.decode(samples: .init(repeating: 0, count: 16_000), language: language)
            XCTAssertTrue(silence.isEmpty)
        }
    }
}
#endif
