import Foundation
import XCTest
@testable import Sidekey

final class DropEditSilkDiffTests: XCTestCase {
    private func check(_ old: String, _ new: String, before: [String], after: [String],
                       file: StaticString = #filePath, line: UInt = #line) {
        let diff = DropEditSilkDiff(original: old, replacement: new)
        XCTAssertEqual(diff.before.map { (old as NSString).substring(with: $0) }, before, file: file, line: line)
        XCTAssertEqual(diff.after.map { (new as NSString).substring(with: $0) }, after, file: file, line: line)
    }

    func testTimeChangeKeepsConsecutiveWordsAndPunctuationTogether() {
        let tail = ". Покажу тебе, как работает новое меню, и мы вместе выберем анимацию для кнопки."
        check("Предлагаю встретиться в среду после обеда" + tail,
              "Предлагаю встретиться в четверг в 11:00" + tail,
              before: ["среду после обеда"], after: ["четверг в 11:00"])
    }

    func testDistantChangesSkipTheUnchangedMiddleEvenInALongDraft() {
        let middle = ".\n" + String(repeating: "Пример текста. ", count: 2100) + "\nВерсию отправлю в "
        check("Встреча в среду" + middle + "пятницу.", "Встреча в четверг" + middle + "понедельник.",
              before: ["среду", "пятницу"], after: ["четверг", "понедельник"])
    }

    func testEditAndAppendKeepsTheOriginalPeriodWithItsSentence() {
        check("Встреча в пятницу.", "Встреча в субботу. И ещё.",
              before: ["пятницу"], after: ["субботу", "И ещё."])
    }

    func testLongAppendDoesNotSwallowTheGapAfterAnEdit() {
        let extra = String(repeating: "Ещё одна фраза. ", count: 40) + "Всё."
        check("Жду сегодня возле офиса.", "Жду завтра возле офиса. " + extra,
              before: ["сегодня"], after: ["завтра", extra])
    }

    func testInsertionAndDeletionHaveNoStrokeOnTheUnchangedSide() {
        check("Мы здесь.", "Мы здесь.\nЕщё фраза.  ", before: [], after: ["Ещё фраза."])
        check("Мы уже здесь.", "Мы здесь.", before: ["уже"], after: [])
        check("Мы здесь.", "Мы уже здесь.", before: [], after: ["уже"])
    }

    func testRangesUseUTF16WithoutSplittingEmojiOrCombiningMarks() {
        check("👍🏼 и 👨‍👩‍👧‍👦, cafe\u{301}?", "👍🏼 и 🧑🏽‍💻, tea!",
              before: ["👨‍👩‍👧‍👦", "cafe\u{301}?"], after: ["🧑🏽‍💻", "tea!"])
    }

    func testWhitespaceAndCanonicallyEqualWordsDoNotCreateStrokes() {
        check("Café и чай.", " Cafe\u{301}\n и   чай. ", before: [], after: [])
    }

    func testRepeatedWordRemovalAndPunctuationChange() {
        let original = "Я точно точно приду, да?"
        let replacement = "Я точно приду, да!"
        let diff = DropEditSilkDiff(original: original, replacement: replacement)
        XCTAssertEqual(diff.before, [(original as NSString).range(of: "точно", options: .backwards),
                                     (original as NSString).range(of: "?")])
        XCTAssertEqual(diff.after, [(replacement as NSString).range(of: "!")])
    }

    func testLargeRewriteStillExcludesStableEnds() {
        let old = String(repeating: "да ", count: 80) + "да"
        let new = String(repeating: "нет ", count: 80) + "нет"
        check("Начало. " + old + ". Конец.", "Начало. " + new + ". Конец.",
              before: [old], after: [new])
    }
}
