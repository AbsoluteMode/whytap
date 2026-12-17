import XCTest
@testable import Sidekey

/// One- and two-letter words typed in the wrong layout, with the layouts this
/// Mac really has. Skipped where English and Russian are not both on.
@MainActor
final class SwitchShortWordsTests: XCTestCase {
    /// What is on screen after the person types `meant` (text of layout
    /// `intended`) while layout `active` is on, and then a space.
    private func screen(_ meant: String, intended: Int, active: Int, manual: Bool = false) throws -> String {
        guard let pair = SwitchSystemLayouts.pair() else { throw XCTSkip("English and Russian layouts are not both enabled") }
        let models = try XCTUnwrap(SwitchLiveLayoutsTests.repositoryModels())
        let layouts = pair.map(\.layout)
        let switcher = LayoutSwitcher(layouts: layouts, models: models, active: manual ? 1 - active : active)
        if manual { switcher.layoutChanged(to: active) }
        var screen = ""
        for word in meant.split(separator: " ") {
            for press in try XCTUnwrap(layouts[intended].presses(typing: String(word)), String(word)) {
                _ = switcher.feed(press)
                screen += layouts[switcher.active].render([press])
            }
            if let change = switcher.feed(LayoutKeyPress(key: LayoutKeyPress.spaceKey, shift: false)) {
                screen.removeLast(change.deleteCount)
                screen += change.insert
            }
            screen += " "
        }
        return screen
    }

    func testShortWordsAloneAreTurned() throws {
        for phrase in ["да", "не", "на", "а и б", "А и Б", "я не", "и да", "в и", "и мне надо", "ну да", "у нас", "но", "за", "от", "по"] {
            XCTAssertEqual(try screen(phrase, intended: 1, active: 0), phrase + " ", phrase)
        }
        for phrase in ["to", "is", "it", "we", "no", "ok", "i am"] {
            XCTAssertEqual(try screen(phrase, intended: 0, active: 1), phrase + " ", phrase)
        }
    }

    /// "ща" and "шт" are the same keys as "of" and "in": everyday words on
    /// screen win, so those two English words are not turned alone.
    func testShortWordsOfTheActiveLayoutStay() throws {
        for phrase in ["ща приду", "шт", "да", "не", "я", "и", "а", "ну ща", "т е", "мб да", "хз", "я ща", "у"] {
            XCTAssertEqual(try screen(phrase, intended: 1, active: 1), phrase + " ", phrase)
        }
        for phrase in ["a", "i", "to", "of", "ok", "x", "c", "b", "f", "z", "id", "vs", "js", "ui", "pr"] {
            XCTAssertEqual(try screen(phrase, intended: 0, active: 0), phrase + " ", phrase)
        }
    }

    /// After the layout is chosen by hand, a short word of it is left alone.
    func testShortWordAfterAManualSwitchStays() throws {
        for phrase in ["lf", "b", "yt"] {
            XCTAssertEqual(try screen(phrase, intended: 0, active: 0, manual: true), phrase + " ", phrase)
        }
    }

    /// "pf yfghbvth" becomes "за например"; the first Backspace returns only
    /// "pf", which came along, the second returns the rest.
    func testBackspaceReturnsTheWordsThatCameAlongFirst() throws {
        guard let pair = SwitchSystemLayouts.pair() else { throw XCTSkip("English and Russian layouts are not both enabled") }
        let models = try XCTUnwrap(SwitchLiveLayoutsTests.repositoryModels())
        let layouts = pair.map(\.layout)
        let session = SwitchSession(switcher: LayoutSwitcher(layouts: layouts, models: models, active: 0))
        // A confirmed English layout, so "pf" waits for the next word.
        var edits: [SwitchEdit] = []
        for word in ["this", "is", "pf", "yfghbvth"] {
            for press in try XCTUnwrap(layouts[0].presses(typing: word)) {
                _ = session.keyDown(keyCode: press.key, modifiers: .init(shift: press.shift), now: 1)
            }
            if let edit = session.keyDown(keyCode: 49, modifiers: .init(), now: 1).edit { edits.append(edit) }
        }
        XCTAssertEqual(edits, [SwitchEdit(original: "pf yfghbvth", text: "за например ", layout: 1, undoable: true)])
        let first = session.keyDown(keyCode: SwitchSession.backspaceKey, modifiers: .init(), now: 2)
        XCTAssertEqual(first.edit, SwitchEdit(original: "за например ", text: "pf например ", layout: 1, undoable: true))
        XCTAssertEqual(session.activeLayout, 1)
        let second = session.keyDown(keyCode: SwitchSession.backspaceKey, modifiers: .init(), now: 3)
        XCTAssertEqual(second.edit, SwitchEdit(original: "pf например ", text: "pf yfghbvth ", layout: 0, undoable: false))
        XCTAssertEqual(session.activeLayout, 0)
        // Nothing more to take back: Backspace is the person's own again.
        XCTAssertNil(session.keyDown(keyCode: SwitchSession.backspaceKey, modifiers: .init(), now: 3.5).edit)
    }

    /// The comma key is "б" in Russian: after a known word it stays a comma.
    func testACommaAfterAWordStaysAComma() throws {
        guard let pair = SwitchSystemLayouts.pair() else { throw XCTSkip("English and Russian layouts are not both enabled") }
        let models = try XCTUnwrap(SwitchLiveLayoutsTests.repositoryModels())
        let layouts = pair.map(\.layout)
        func typed(_ keys: String) throws -> String? {
            let switcher = LayoutSwitcher(layouts: layouts, models: models, active: 0)
            for press in try XCTUnwrap(layouts[0].presses(typing: keys)) { _ = switcher.feed(press) }
            return switcher.feed(LayoutKeyPress(key: LayoutKeyPress.spaceKey, shift: false))?.insert
        }
        XCTAssertEqual(try typed("dcnhtxfv,"), "встречам,")
        XCTAssertEqual(try typed("ghbdtn."), "привет.")
        // The letter is part of the word where the word needs it.
        XCTAssertEqual(try typed("[kt,"), "хлеб")
        XCTAssertEqual(try typed("levf."), "думаю")
        XCTAssertEqual(try typed("k.,k."), "люблю")
    }
}
