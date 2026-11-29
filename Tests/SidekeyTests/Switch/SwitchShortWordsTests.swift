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
        for phrase in ["да", "не", "на", "и", "в", "я", "а и б", "А и Б", "ну да", "у нас", "но", "за", "от", "по"] {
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
        for phrase in ["a", "i", "to", "of", "ok", "x", "c", "id", "vs", "js", "ui", "pr"] {
            XCTAssertEqual(try screen(phrase, intended: 0, active: 0), phrase + " ", phrase)
        }
    }

    /// After the layout is chosen by hand, a short word of it is left alone.
    func testShortWordAfterAManualSwitchStays() throws {
        for phrase in ["lf", "b", "yt"] {
            XCTAssertEqual(try screen(phrase, intended: 0, active: 0, manual: true), phrase + " ", phrase)
        }
    }
}
