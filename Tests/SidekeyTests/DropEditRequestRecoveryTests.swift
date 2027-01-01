import XCTest
@testable import Sidekey

@MainActor
final class DropEditRequestRecoveryTests: XCTestCase {
    private func final(_ speech: String, handled: String? = nil, previous: String = "В среду.") -> DropEditRequest {
        DropEditRequest(previous: previous, speech: speech, mode: .fast, outputLanguage: nil,
                        formatting: .plain, live: true, recordingEnded: true, precedingCommand: handled)
    }

    private func reject(_ request: DropEditRequest, _ reply: String,
                        reason: DropEditRequest.Rejection) async throws {
        do {
            _ = try await request.decode(reply, fillerTerms: [])
            XCTFail("Expected rejection")
        } catch DropEditRequest.Failure.invalid(let actual) {
            XCTAssertEqual(actual, reason)
        }
    }

    func testOnlyTheMissingListCloseCanBeRepaired() async throws {
        let request = final("Перенеси на пятницу")
        var repairs = 0
        for reply in [#"["edit",[["среду","пятницу"],""]"#, #"["edit", [ ["среду", "пятницу" ] , "" ]"#,
                      #"["edit",[["среду","пятницу"]],""]"#] {
            let result = try await request.decode(reply, fillerTerms: [], onRepair: { repairs += 1 })
            XCTAssertEqual(result.text, "В пятницу.")
        }
        XCTAssertEqual(repairs, 2)
        let literal = try await request.decode(#"["edit",[["среду","[\"A\"]"],""]"#, fillerTerms: [])
        XCTAssertEqual(literal.text, #"В ["A"]."#)
        for reply in [
            #"["edit",[["среду","пятницу"]],"""#, #"["edit",[["среду","пятницу"],""#,
            #"["edit",[["среду","пятницу"],"ещё"]"#, #"["both",[["среду","пятницу"],""]"#,
            #"["edit",[["среду","пятницу"],["В","На"],""]"#, #"["edit",[["среду"],""]"#,
            #"["edit",["rewrite","пятницу",""]"#, #"["edit",[["среду","пятницу",],""]"#,
            #"Ответ ["edit",[["среду","пятницу"],""]"#, #"["edit",[["среду","пятницу"],""] готово"#,
            #"["edit",[["среду","пятницу"],""]["edit",[["среду","пятницу"],""]"#
        ] {
            try await reject(request, reply, reason: .envelope)
        }
        try await reject(request, #"["edit",[["среду","пятницу"]],"ещё"]"#, reason: .unexpectedAddition)
        try await reject(request, #"["edit",[["субботу","пятницу"],""]"#, reason: .missingAnchor)
        try await reject(final("Перенеси", previous: "В среду или в среду."),
                         #"["edit",[["среду","пятницу"],""]"#, reason: .ambiguousAnchor)
    }

    func testFastCanOnlyRecoverACompleteSpokenSuffix() async throws {
        let request = final("В среду. я принесу  макеты!", handled: "В среду.")
        let output = try await request.decode(#"["append",[],"Я принесу, макеты."]"#, fillerTerms: [])
        XCTAssertEqual(output.chunk, "я принесу  макеты!")
        for reply in [#"["append",[],"В среду. Я принесу макеты."]"#, #"["append",[],"Я принесу"]"#,
                      #"["append",[],"Я пришлю макеты."]"#, #"["append",[],"Я принесу макеты дважды"]"#,
                      #"["append",[],"<WHYTAP_PASS>"]"#] {
            try await reject(request, reply, reason: .unexpectedAddition)
        }
        try await reject(final("Версия 3.14"), #"["append",[],"Версия 314"]"#, reason: .unexpectedAddition)
        try await reject(final("Код A-B"), #"["append",[],"код A B"]"#, reason: .unexpectedAddition)
        try await reject(final("В пятницу. Макеты.", handled: "В среду."),
                         #"["append",[],"Макеты."]"#, reason: .appendSource)
    }

    func testOverlongSmartPreviewWaitsForMoreWordsOrFinalReview() async throws {
        let previous = "Отчёт готов."
        func request(final: Bool = false, language: String? = nil) -> DropEditRequest {
            DropEditRequest(previous: previous, speech: "Пришлю вечером.", mode: .smart, outputLanguage: language,
                            formatting: .plain, live: true, recordingEnded: final)
        }
        let expanded = #"["append",[],"Пришлю вечером. Обязательно напишите мне до пятницы."]"#
        try await reject(request(), expanded, reason: .expandedPreview)
        let normal = try await request().decode(#"["append",[],"Я пришлю вечером."]"#, fillerTerms: [])
        XCTAssertEqual(normal.text, previous + " Я пришлю вечером.")
        for permitted in [request(final: true), request(language: "en")] {
            _ = try await permitted.decode(expanded, fillerTerms: [])
        }
    }

    func testFastDoesNotCommitTheOpeningOfAnAddCommand() async throws {
        let empty = #"["append",[],""]"#
        for prefix in ["Добавь", "добавь,", "Добавь что", "Добавь, что…"] {
            let request = DropEditRequest(previous: "В среду.", speech: prefix, mode: .fast,
                                          outputLanguage: nil, formatting: .plain, live: true)
            do {
                _ = try await request.decode(empty, fillerTerms: [])
                XCTFail("Premature append")
            } catch DropEditRequest.Failure.waiting {}
        }
        let result = try await final("Добавь, что нужно взять документы.").decode(empty, fillerTerms: [])
        XCTAssertEqual(result.chunk, "Нужно взять документы.")
        let literal = try await final("Добавь что нужно.").decode(empty, fillerTerms: [])
        XCTAssertEqual(literal.chunk, "Добавь что нужно.")
    }

    func testFastAddThatUsesOnlyTheRequestedClause() async throws {
        let empty = #"["append",[],""]"#
        for request in [final("Добавь, что я принесу макеты."), final("добавь что я принесу макеты."),
                        final("В среду. Добавь, что я принесу макеты.", handled: "В среду.")] {
            for reply in [empty, #"["append",[],"Я принесу макеты"]"#] {
                let result = try await request.decode(reply, fillerTerms: [])
                XCTAssertEqual(result.text, "В среду. Я принесу макеты.")
            }
        }
        let name = try await final("Добавь, что iPhone обновился.").decode(empty, fillerTerms: [])
        XCTAssertEqual(name.chunk, "iPhone обновился.")
        for literal in ["Оля, добавь, что я принесу макеты.", "«Добавь, что я принесу макеты.»",
                        "Добавь что хочешь.", "Добавь, что считаешь нужным.",
                        "Дословно добавь, что я принесу макеты.", "Добавь что-нибудь в список."] {
            let result = try await final(literal).decode(empty, fillerTerms: [])
            XCTAssertEqual(result.chunk, literal)
        }
        for mixed in ["Добавь, что...", "Замени день и добавь, что я приду.",
                      "Добавь, что я приду, и убери дату."] {
            try await reject(final(mixed), empty, reason: .unexpectedAddition)
        }
        try await reject(final("Добавь, что я приду."), #"["append",[],"Я не приду."]"#, reason: .unexpectedAddition)
        try await reject(final("Оля, добавь, что я приду."), #"["append",[],"Я приду."]"#, reason: .unexpectedAddition)
    }
}
