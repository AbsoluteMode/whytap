import XCTest
@testable import Sidekey

/// The small things the owner reported while trying Switch, each as what was
/// typed and what must be on screen. A rule change that breaks one of them
/// fails here. Runs with the layouts this Mac has; skipped where English and
/// Russian are not both on.
// WHY: .project-docs/decisions/2026-11-29-layout-switch.md
@MainActor
final class SwitchOwnerCasesTests: XCTestCase {
    /// `words` are what the person means, each with the layout it belongs to
    /// (0 English, 1 Russian); `active` is the layout that is on at the start.
    private func screen(_ words: [(String, Int)], active: Int) throws -> String {
        guard let pair = SwitchSystemLayouts.pair() else { throw XCTSkip("English and Russian layouts are not both enabled") }
        let models = try XCTUnwrap(SwitchLiveLayoutsTests.repositoryModels())
        let layouts = pair.map(\.layout)
        let switcher = LayoutSwitcher(layouts: layouts, models: models, active: active)
        var screen = ""
        for (word, intended) in words {
            for press in try XCTUnwrap(layouts[intended].presses(typing: word), word) {
                _ = switcher.feed(press)
                screen += layouts[switcher.active].render([press])
            }
            if let change = switcher.feed(LayoutKeyPress(key: LayoutKeyPress.spaceKey, shift: false)) {
                screen.removeLast(change.deleteCount)
                screen += change.insert
            }
            screen += " "
        }
        return String(screen.dropLast())
    }

    private func russian(_ text: String) -> [(String, Int)] { text.split(separator: " ").map { (String($0), 1) } }
    private func english(_ text: String) -> [(String, Int)] { text.split(separator: " ").map { (String($0), 0) } }

    func testWhatTheOwnerTypedComesOutRight() throws {
        // A whole phrase in the wrong layout.
        XCTAssertEqual(try screen(russian("Привет как дела"), active: 0), "Привет как дела")
        XCTAssertEqual(try screen(english("next gen"), active: 1), "next gen")
        XCTAssertEqual(try screen(english("llm"), active: 1), "llm")
        // Back to Russian after English words, with the English layout still on.
        XCTAssertEqual(try screen(english("applied engineer") + russian("топовый"), active: 0), "applied engineer топовый")
        // A Russian word, then an English one with the Russian layout still on.
        XCTAssertEqual(try screen(russian("меню") + english("setting"), active: 1), "меню setting")
        // Short words alone, and one letter only next to another word.
        XCTAssertEqual(try screen(russian("да"), active: 0), "да")
        XCTAssertEqual(try screen(russian("нет"), active: 0), "нет")
        XCTAssertEqual(try screen(russian("или"), active: 0), "или")
        XCTAssertEqual(try screen(russian("и мне надо"), active: 0), "и мне надо")
        XCTAssertEqual(try screen(russian("А и Б"), active: 0), "А и Б")
        XCTAssertEqual(try screen(russian("и грянул гром"), active: 0), "и грянул гром")
    }

    func testWhatTheOwnerMeantToStayStays() throws {
        XCTAssertEqual(try screen(english("f"), active: 0), "f")
        XCTAssertEqual(try screen(english("a"), active: 0), "a")
        XCTAssertEqual(try screen(russian("ща приду"), active: 1), "ща приду")
        XCTAssertEqual(try screen(english("this is ok"), active: 0), "this is ok")
        XCTAssertEqual(try screen(russian("я тут"), active: 1), "я тут")
    }

    /// The English comma key after a mistyped Russian word is a comma, not "б".
    func testPunctuationTypedWithTheEnglishKeysStays() throws {
        guard let pair = SwitchSystemLayouts.pair() else { throw XCTSkip("English and Russian layouts are not both enabled") }
        let layouts = pair.map(\.layout)
        let models = try XCTUnwrap(SwitchLiveLayoutsTests.repositoryModels())
        let switcher = LayoutSwitcher(layouts: layouts, models: models, active: 0)
        var screen = ""
        for word in ["dcnhtxfv,", "f", "vs"] {
            for press in try XCTUnwrap(layouts[0].presses(typing: word)) {
                _ = switcher.feed(press)
                screen += layouts[switcher.active].render([press])
            }
            if let change = switcher.feed(LayoutKeyPress(key: LayoutKeyPress.spaceKey, shift: false)) {
                screen.removeLast(change.deleteCount)
                screen += change.insert
            }
            screen += " "
        }
        XCTAssertEqual(screen, "встречам, а мы ")
    }
}
