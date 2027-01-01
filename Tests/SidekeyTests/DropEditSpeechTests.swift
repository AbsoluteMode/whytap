import XCTest
@testable import Sidekey

@MainActor
final class DropEditSpeechTests: XCTestCase {
    private func request(_ speech: String, mode: TranscriptionMode = .fast) -> DropEditRequest {
        DropEditRequest(previous: "Поеду на поезде.", speech: speech, mode: mode, outputLanguage: nil, formatting: .plain)
    }

    private func speechSent(_ request: DropEditRequest) throws -> String {
        let messages = try request.messages(targetApp: nil, language: nil)
        let message = try XCTUnwrap(messages.last?.content.components(separatedBy: "\n\n").last)
        let payload = try JSONDecoder().decode([String: String].self, from: Data(message.utf8))
        XCTAssertEqual(payload["previous"], request.previous)
        return try XCTUnwrap(payload["speech"])
    }

    func testSpokenReversalReachesBothModesWithoutStumbles() async throws {
        let raw = "А-а-а, нет, погоди. М-м-можешь, э-э-э, написать, что я поеду на такси ?"
        let clean = "Нет, погоди. Можешь написать, что я поеду на такси?"
        for mode in [TranscriptionMode.fast, .smart] {
            let r = request(raw, mode: mode)
            XCTAssertEqual(try speechSent(r), clean)
            let revised = try await r.decode(#"["edit",[["Поеду на поезде.","Я поеду на такси."]],""]"#, fillerTerms: ["э-э"])
            XCTAssertEqual(revised.action, .edit)
            XCTAssertEqual(revised.text, "Я поеду на такси.")
            XCTAssertNil(revised.chunk)

            // An uncertain model can still prefer an append or Smart pass.
            let reply = mode == .fast ? #"["append",[],""]"# : #"["append",[],"<WHYTAP_PASS>"]"#
            let appended = try await r.decode(reply, fillerTerms: ["э-э"])
            XCTAssertEqual(appended.chunk, clean)
            XCTAssertEqual(appended.text, r.previous + " " + clean)
        }
    }
}

extension DropEditSpeechTests {

    func testRequestsWithAnotherAddresseeOrQuotedTextCanStillAppend() async throws {
        for phrase in [
            "Антон, можешь исправить сообщение?",
            "А можешь отредактировать сообщение, пожалуйста, для Лены?",
            "Можешь отредактировать сообщение Оли, пожалуйста?",
            "Попроси отредактировать сообщение, пожалуйста.",
            "«Можешь отредактировать сообщение, пожалуйста?»",
            "Отредактируй сообщение и добавь адрес.",
            "Можешь исправить сообщение для курьера?",
            "Можешь написать Анне, что я задержусь?",
            "Не, подожди. Можешь взять билеты?",
            "«Поправь сообщение»", "Скажи: «Исправь сообщение».",
            "Нет, я не просил исправить сообщение.", "Исправь сообщение и допиши адрес."
        ] {
            let r = request(phrase)
            let result = try await r.decode(#"["append",[],""]"#, fillerTerms: [])
            XCTAssertEqual(result.text, r.previous + " " + phrase)
        }
    }

    func testStandaloneRequestsUseOnlyEditEvenWithAStumbleAndPunctuationSpaces() async throws {
        for phrase in [
            "А можешь отредактировать сообщение, пожалуйста?",
            "Отредактируйте, пожалуйста, моё сообщение.",
            "отредактируй сообщение пожалуйста", "Поправь сообщение, пожалуйста!",
            "Можешь отредактировать последнее сообщение , пожалуйста ?",
            "А м-м-можешь исправить это сообщение ?", "Пожалуйста, исправь сообщение.",
            "Можете, пожалуйста, поправить предыдущее сообщение?", "Исправь моё сообщение"
        ] {
            let r = request(phrase)
            do {
                _ = try await r.decode(#"["append",[],""]"#, fillerTerms: [])
                XCTFail("Correction would have been appended")
            } catch DropEditRequest.Failure.invalid {}
            let unchanged = try await r.decode(#"["edit",[],""]"#, fillerTerms: [])
            XCTAssertEqual(unchanged.text, r.previous)
            XCTAssertNil(unchanged.chunk)
        }
    }

    func testFastBothCannotInventAnAdditionAfterRepair() async throws {
        let r = request("Замени поезде на автобусе и добавь п-п-позвони мне.")
        let result = try await r.decode(#"["both",[["поезде","автобусе"]],"Позвони мне."]"#, fillerTerms: [])
        XCTAssertEqual(result.text, "Поеду на автобусе. позвони мне.")
        do {
            _ = try await r.decode(#"["both",[["поезде","автобусе"]],"Передай привет."]"#, fillerTerms: [])
            XCTFail("An invented suffix must not reach Fast")
        } catch DropEditRequest.Failure.invalid {}
    }

    func testProtectsQuotesCodeAndOrdinaryHyphens() throws {
        let untouched = [
            "А-а-а! Северо-запад и жёлто-зелёный цвет.", "А-а, ясно. Т-Техника.",
            "В тексте «он м-м-молчит» и \"я п-п-пишу\" есть повторы.",
            "Напиши дословно я м-м-молчу.",
            "См. §п-п-план, пере-пере-перевод, а-б-в, А-а-автор-редактор.",
            "Ссылка https://example.com/п-п-план и "
            + "вставка `let слово = п-п-план`"
        ]
        for speech in untouched {
            XCTAssertEqual(try speechSent(request(speech)), speech)
        }
        let speech = "Э‑э‑э, п‑п‑проверь «там п-п-план».\nА-а-а, з-з-затем ответь."
        XCTAssertEqual(try speechSent(request(speech)), "Проверь «там п-п-план».\nЗатем ответь.")
    }

    func testFirstFastTakeAndInputLimitsAreUnaffected() async throws {
        let raw = "Э-э-э, п-п-проверим."
        let ordinary = try await DropOutputPolicy(mode: .fast).prepare(rawText: raw, fillerTerms: []) {
            XCTFail("An ordinary Fast take must skip the model")
            return ""
        }
        XCTAssertEqual(ordinary, raw)
        let overLimit = String(repeating: "э-э-э, п-п-проверь.\n", count: 2_000)
        XCTAssertThrowsError(try request(overLimit).messages(targetApp: nil, language: nil))
    }
}

extension DropEditSpeechTests {
    func testReviewOverlapUsesTheLongestWholeWordBoundary() {
        for (before, after, expected) in [
            ("", "a", ""), ("a", "", ""), ("abc", "bc", ""),
            ("a x a x a", "a x a z", "a x a"), ("a a a b", "a a a", ""),
            ("a b c d", "b c d", "b c d"), ("a b", "a b c", "a b")
        ] {
            let match = DropEditSpeechProgress.overlap(
                previous: before.split(separator: " ").map(String.init),
                addition: after.split(separator: " ").map(String.init)
            )
            XCTAssertEqual(match.joined(separator: " "), expected)
        }
    }
}
