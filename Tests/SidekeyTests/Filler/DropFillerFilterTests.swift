import XCTest
@testable import Sidekey

final class DropFillerFilterTests: XCTestCase {
    func testEmptyTermsReturnsTextUnchanged() {
        XCTAssertEqual(DropFillerFilter.apply("привет", removing: []), "привет")
    }
    func testTermNotPresentReturnsUnchanged() {
        XCTAssertEqual(DropFillerFilter.apply("это всё", removing: ["мм"]), "это всё")
    }
    func testSubstringInsideWordNotStripped() {
        XCTAssertEqual(DropFillerFilter.apply("Программа работает", removing: ["мм"]), "Программа работает")
    }
    func testCommaSpacedFillerInMiddle() {
        XCTAssertEqual(DropFillerFilter.apply("Привет, мм, как дела?", removing: ["мм"]), "Привет, как дела?")
    }
    func testFillerAtSentenceStartCapitalizes() {
        XCTAssertEqual(DropFillerFilter.apply("мм, ладно.", removing: ["мм"]), "Ладно.")
    }
    func testFillerBeforePeriodKeepsLowercase() {
        XCTAssertEqual(DropFillerFilter.apply("текст ааа.", removing: ["ааа"]), "текст.")
    }
    func testFillerBetweenWordsCollapsesSpace() {
        XCTAssertEqual(DropFillerFilter.apply("Ну мм давай", removing: ["мм"]), "Ну давай")
    }
    func testCaseInsensitiveMultipleOccurrences() {
        XCTAssertEqual(DropFillerFilter.apply("ЭЭ что ээ там", removing: ["ээ"]), "Что там")
    }
    func testHyphenatedTerm() {
        XCTAssertEqual(DropFillerFilter.apply("э-э понятно", removing: ["э-э"]), "Понятно")
    }
    func testRepeatedLetterFillerRemovesWholeHyphenatedRun() {
        let terms = ["э-э", "м-м-м"]
        XCTAssertEqual(DropFillerFilter.apply("Э-э-Э, открой макет.", removing: terms), "Открой макет.")
        XCTAssertEqual(DropFillerFilter.apply("Нужен м-м-м-м-м чертёж.", removing: terms), "Нужен чертёж.")
        XCTAssertEqual(DropFillerFilter.apply("Готово, э-э-э-э.", removing: terms), "Готово.")
        XCTAssertEqual(DropFillerFilter.apply("План:\n- э-э-э, проверить.", removing: terms), "План:\n- Проверить.")
    }

    func testRepeatedPauseCommasKeepWordsSeparated() {
        XCTAssertEqual(DropFillerFilter.apply("Пришли,э-э-э,чертёж.", removing: ["э-э"]), "Пришли чертёж.")
        XCTAssertEqual(DropFillerFilter.apply("Э-э-э, пришли, э-э-э, чертёж!", removing: ["э-э"]), "Пришли чертёж!")
    }

    func testLongRunDoesNotBacktrackIntoTheNextWord() {
        let run = String(repeating: "э-", count: 4_000)
        let compound = run + "экран"
        XCTAssertEqual(DropFillerFilter.apply(compound, removing: ["э-э"]), compound)
        XCTAssertEqual(DropFillerFilter.apply(run + "э, экран", removing: ["э-э"]), "Экран")
    }

    func testHyphenatedWordsAreNeverPartlyStripped() {
        let text = "Э-э-электронный, м-м-модель, план-э-э и как-то. X-ray, x-y-z, x‐ray, x‑ray."
        XCTAssertEqual(DropFillerFilter.apply(text, removing: ["э-э", "м-м", "как", "то", "x", "y"]), text)
        XCTAssertEqual(DropFillerFilter.apply("Привет как-то всем.", removing: ["как-то"]), "Привет всем.")
    }

    func testHyphenatedRunsDoNotEnableFuzzyOrUnconfiguredRemoval() {
        let text = "Э-э-э, ммм, м-м, аааааа."
        XCTAssertEqual(DropFillerFilter.apply(text, removing: []), text)
        XCTAssertEqual(DropFillerFilter.apply(text, removing: ["э-э-э-э", "м-м-м", "мм", "ааа"]), text)
    }

    @MainActor
    func testRepeatDropFiltersTheAdditionInFastAndSmart() async throws {
        for mode in [TranscriptionMode.fast, .smart] {
            let previous = "Метка «э-э-э»."
            let request = DropEditRequest(
                previous: previous, speech: "Можешь, э-э-э, прислать файл ?",
                mode: mode, outputLanguage: nil, formatting: .plain
            )
            let reply = mode == .fast ? #"["append",[],""]"# : #"["append",[],"<WHYTAP_PASS>"]"#
            let result = try await request.decode(reply, fillerTerms: ["э-э"])
            XCTAssertEqual(result.chunk, "Можешь прислать файл?")
            XCTAssertEqual(result.text, previous + " Можешь прислать файл?")
        }
    }

    func testWhitespaceOnlyTermsIgnored() {
        XCTAssertEqual(DropFillerFilter.apply("привет мир", removing: ["   "]), "привет мир")
    }
    func testTrailingCommaOrphanRemoved() {
        XCTAssertEqual(DropFillerFilter.apply("текст, мм", removing: ["мм"]), "текст")
    }
    func testTrailingPeriodKept() {
        XCTAssertEqual(DropFillerFilter.apply("вот так мм.", removing: ["мм"]), "вот так.")
    }
    func testMultipleFillersInARow() {
        XCTAssertEqual(DropFillerFilter.apply("мм мм привет", removing: ["мм"]), "Привет")
    }
    func testFillerSurroundedByCommas() {
        XCTAssertEqual(DropFillerFilter.apply("ну, мм, и всё", removing: ["мм"]), "ну, и всё")
    }

    func testParagraphInitialFillerKeepsBlankLineAndRemovesOrphanComma() {
        XCTAssertEqual(DropFillerFilter.apply("Нужны две проверки:\n\nмм, проверь импорт.", removing: ["мм"]),
                       "Нужны две проверки:\n\nПроверь импорт.")
    }

    func testBulletedFillerKeepsListAndParagraphBoundaries() {
        XCTAssertEqual(DropFillerFilter.apply("Проверь:\n- мм, импорт;\n- экспорт.\n\nНа production ничего не меняй.", removing: ["мм"]),
                       "Проверь:\n- Импорт;\n- экспорт.\n\nНа production ничего не меняй.")
    }

    func testNumberedFillerKeepsNumbering() {
        XCTAssertEqual(DropFillerFilter.apply("1) мм, проверь импорт.\n2. мм, проверь экспорт.", removing: ["мм"]),
                       "1) Проверь импорт.\n2. Проверь экспорт.")
    }
}
