import XCTest
@testable import LayoutSwitcherCore

final class CoreTests: XCTestCase {
    /// Three keys of a US layout and of a Greek-like one with a dead key on key 41.
    private func layouts() -> [KeyboardLayout] {
        let english: [String: Any] = ["keys": [
            "0": ["plain": "a", "shift": "A"], "41": ["plain": ";", "shift": ":"],
            "45": ["plain": "n", "shift": "N"], "49": ["plain": " ", "shift": " "],
        ]]
        let greek: [String: Any] = [
            "keys": [
                "0": ["plain": "α", "shift": "Α"], "41": ["plain": "΄", "shift": "¨"],
                "45": ["plain": "ν", "shift": "Ν"], "49": ["plain": " ", "shift": " "],
            ],
            "dead": ["ά": [["41", "plain"], ["0", "plain"]]],
        ]
        return [KeyboardLayout(name: "en", json: english), KeyboardLayout(name: "el", json: greek)]
    }

    private func presses(_ keys: [UInt16]) -> [LayoutKeyPress] { keys.map { LayoutKeyPress(key: $0, shift: false) } }

    func testDeadKeyComposesOrFallsBackToTheAccent() {
        let greek = layouts()[1]
        XCTAssertEqual(greek.render(presses([41, 0])), "ά")
        XCTAssertEqual(greek.render(presses([41, 45])), "΄ν")
        XCTAssertEqual(greek.render(presses([45, 41])), "ν΄")
        XCTAssertEqual(layouts()[0].render(presses([41, 0])), ";a")
    }

    func testWordsKeepOnlyTheirOwnScript() {
        XCTAssertEqual(LayoutModelBuilder.words(in: "Don't push в main, ок? Love-сервис x2", script: .latin),
                       ["don't", "push", "main", "love", "x"])
        XCTAssertEqual(LayoutModelBuilder.words(in: "Don't push в main, ок? Love-сервис", script: .native),
                       ["в", "ок", "сервис"])
        XCTAssertEqual(LayoutModelBuilder.words(in: "", script: .native), [])
    }

    private func model(_ script: LayoutScript, _ lines: [String]) throws -> LayoutLanguageModel {
        var builder = LayoutModelBuilder(script: script)
        builder.minWordCount = 1
        for line in lines { for _ in 0..<5 { builder.add(line: line) } }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tsv")
        try builder.serialized().write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        return try LayoutLanguageModel(contentsOf: url)
    }

    func testWordInTheWrongLayoutIsReplacedAtTheSpaceAndRightTextIsLeftAlone() throws {
        let models = [try model(.latin, ["a nana an"]), try model(.native, ["ανανα να"])]
        // "ανανα" typed while English is active shows "anana".
        let switcher = LayoutSwitcher(layouts: layouts(), models: models, active: 0)
        var answer: LayoutReplacement?
        for press in presses([0, 45, 0, 45, 0, 49]) { answer = switcher.feed(press) ?? answer }
        XCTAssertEqual(answer, LayoutReplacement(deleteCount: 5, insert: "ανανα", layout: 1, original: "anana"))
        XCTAssertEqual(switcher.active, 1)

        // "nana" typed in English is an English word: nothing happens.
        let calm = LayoutSwitcher(layouts: layouts(), models: models, active: 0)
        for press in presses([45, 0, 45, 0, 49]) { XCTAssertNil(calm.feed(press)) }
        XCTAssertNil(calm.flush())
        XCTAssertEqual(calm.active, 0)
    }

    func testUndoRestoresLayoutAndTheWordIsNotTouchedAgain() throws {
        let models = [try model(.latin, ["a nana an"]), try model(.native, ["ανανα να"])]
        let switcher = LayoutSwitcher(layouts: layouts(), models: models, active: 0)
        var answer: LayoutReplacement?
        for press in presses([0, 45, 0, 45, 0, 49]) { answer = switcher.feed(press) ?? answer }
        let replacement = try XCTUnwrap(answer)
        XCTAssertEqual(replacement.original, "anana")
        switcher.didUndo(replacement)
        XCTAssertEqual(switcher.active, 0)
        for press in presses([0, 45, 0, 45, 0, 49]) { XCTAssertNil(switcher.feed(press)) }
        XCTAssertEqual(switcher.active, 0)
    }

    func testSavedExceptionIsNeverConverted() throws {
        let models = [try model(.latin, ["a nana an"]), try model(.native, ["ανανα να"])]
        let switcher = LayoutSwitcher(layouts: layouts(), models: models, active: 0)
        switcher.exceptions = ["anana"]
        for press in presses([0, 45, 0, 45, 0, 49]) { XCTAssertNil(switcher.feed(press)) }
    }

    func testBackspaceInsideTheWordKeepsTheDecision() throws {
        let models = [try model(.latin, ["a nana an"]), try model(.native, ["ανανα να"])]
        let switcher = LayoutSwitcher(layouts: layouts(), models: models, active: 0)
        // "anann", Backspace, "a": the word is "anana" again.
        for press in presses([0, 45, 0, 45, 45]) { _ = switcher.feed(press) }
        switcher.backspace()
        _ = switcher.feed(LayoutKeyPress(key: 0, shift: false))
        let answer = switcher.feed(LayoutKeyPress(key: LayoutKeyPress.spaceKey, shift: false))
        XCTAssertEqual(answer?.insert, "ανανα")
        // Backspace with nothing typed forgets the words before the cursor.
        switcher.backspace()
        XCTAssertNil(switcher.flush())
    }

    func testFirstWordAfterManualSwitchNeedsTheStrongestEvidence() throws {
        let models = [try model(.latin, ["a nana an"]), try model(.native, ["ανανα να αν"])]
        // A word that reads as nothing in the layout just chosen is replaced.
        let switcher = LayoutSwitcher(layouts: layouts(), models: models, active: 1)
        switcher.layoutChanged(to: 0)
        var answer: LayoutReplacement?
        for press in presses([0, 45, 0, 45, 0, 49]) { answer = switcher.feed(press) ?? answer }
        XCTAssertEqual(answer?.insert, "ανανα")
        // A word of the layout just chosen ("an") stays, though the other reading is a word too.
        let calm = LayoutSwitcher(layouts: layouts(), models: models, active: 1)
        calm.layoutChanged(to: 0)
        for press in presses([0, 45, 49]) { XCTAssertNil(calm.feed(press)) }
    }

    func testFlipLastTurnsTheCurrentOrTheLastFinishedWord() throws {
        let models = [try model(.latin, ["a nana an"]), try model(.native, ["ανανα να"])]
        // Half a word: "nan" in English becomes "ναν", and typing goes on in Greek.
        let typing = LayoutSwitcher(layouts: layouts(), models: models, active: 0)
        for press in presses([45, 0, 45]) { _ = typing.feed(press) }
        XCTAssertEqual(typing.flipLast(), LayoutReplacement(deleteCount: 3, insert: "ναν", layout: 1, original: "nan"))
        XCTAssertEqual(typing.active, 1)
        // A finished word the switcher left alone: it goes with its space.
        let finished = LayoutSwitcher(layouts: layouts(), models: models, active: 0)
        for press in presses([45, 0, 45, 0, 49]) { XCTAssertNil(finished.feed(press)) }
        XCTAssertEqual(finished.flipLast(),
                       LayoutReplacement(deleteCount: 5, insert: "νανα ", layout: 1, original: "nana "))
        // Nothing typed, or already flipped: nothing to do.
        XCTAssertNil(finished.flipLast())
        XCTAssertNil(LayoutSwitcher(layouts: layouts(), models: models, active: 0).flipLast())
    }

    func testEmptyInputAndManualSwitchDoNothing() throws {
        let models = [try model(.latin, ["a nana an"]), try model(.native, ["ανανα να"])]
        let switcher = LayoutSwitcher(layouts: layouts(), models: models, active: 0)
        XCTAssertNil(switcher.flush())
        XCTAssertNil(switcher.feed(LayoutKeyPress(key: LayoutKeyPress.spaceKey, shift: false)))
        // Half a word, then the person switches by hand: the half is forgotten.
        for press in presses([0, 45, 0]) { _ = switcher.feed(press) }
        switcher.layoutChanged(to: 1)
        XCTAssertNil(switcher.flush())
        XCTAssertEqual(switcher.active, 1)
    }
}
