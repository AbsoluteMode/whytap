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

    /// Two presses of one key are two labels as likely as two words: left alone.
    func testTheSameLetterTwiceStaysAsTyped() throws {
        XCTAssertEqual(try screen(english("a b b"), active: 0), "a b b")
        XCTAssertEqual(try screen(english("b b"), active: 0), "b b")
    }

    /// A letter taken back is not remembered: next to a Russian word it is
    /// turned with it. And the Backspace sign ends with the next key.
    func testALetterTakenBackIsTurnedAgainInAPair() throws {
        guard let pair = SwitchSystemLayouts.pair() else { throw XCTSkip("English and Russian layouts are not both enabled") }
        let models = try XCTUnwrap(SwitchLiveLayoutsTests.repositoryModels())
        let layouts = pair.map(\.layout)
        let session = SwitchSession(switcher: LayoutSwitcher(layouts: layouts, models: models, active: 0))
        func type(_ word: String, in layout: Int) throws -> SwitchKeyOutcome {
            for press in try XCTUnwrap(layouts[layout].presses(typing: word)) {
                _ = session.keyDown(keyCode: press.key, modifiers: .init(shift: press.shift), now: 1)
            }
            return session.keyDown(keyCode: 49, modifiers: .init(), now: 1)
        }
        _ = try type("f", in: 0)
        XCTAssertEqual(try type("b", in: 0).edit?.text, "а и ")
        let back = session.keyDown(keyCode: SwitchSession.backspaceKey, modifiers: .init(), now: 2)
        XCTAssertEqual(back.edit?.text, "f b ")
        XCTAssertNil(back.suggestion)
        XCTAssertFalse(session.canTakeBack)
        // The same letter again, now before a Russian word typed in the English layout.
        _ = try type("b", in: 0)
        let turned = try type("vyt", in: 0)
        XCTAssertEqual(turned.edit?.text, "и мне ")
        XCTAssertTrue(session.canTakeBack)
        // Any other key ends the undo, and says so for the island.
        let next = session.keyDown(keyCode: 0, modifiers: .init(), now: 3)
        XCTAssertTrue(next.undoEnded)
        XCTAssertFalse(session.canTakeBack)
        XCTAssertFalse(session.keyDown(keyCode: 0, modifiers: .init(), now: 3).undoEnded)
    }

    /// "a или b": the word between two Latin labels is turned and takes the
    /// layout along, so the key of "b" prints a Russian letter. It is the
    /// second label; the sentence goes on in Russian.
    func testALetterAfterALabelAndATurnedWordIsALabelToo() throws {
        XCTAssertEqual(try screen([("a", 0), ("или", 1), ("b", 0)], active: 0), "a или b")
        XCTAssertEqual(try screen([("A", 0), ("или", 1), ("B", 0)], active: 0), "A или B")
        XCTAssertEqual(try screen([("x", 0), ("либо", 1), ("y", 0), ("лучше", 1)], active: 0), "x либо y лучше")
        // No label before the turned word: the letter is the Russian word.
        XCTAssertEqual(try screen([("или", 1), ("и", 1)], active: 0), "или и")
        XCTAssertEqual(try screen([("да", 1), ("я", 1), ("тут", 1)], active: 0), "да я тут")
        // A longer word after the turned one is not a label.
        XCTAssertEqual(try screen([("a", 0), ("или", 1), ("нет", 1)], active: 0), "a или нет")
        // Russian typed in the Russian layout is never touched by this.
        XCTAssertEqual(try screen(russian("вариант а или б и в"), active: 1), "вариант а или б и в")
    }

    /// One Backspace gives the Russian letter back and the layout stays Russian.
    func testTheSecondLabelIsTakenBackWithOneBackspace() throws {
        guard let pair = SwitchSystemLayouts.pair() else { throw XCTSkip("English and Russian layouts are not both enabled") }
        let models = try XCTUnwrap(SwitchLiveLayoutsTests.repositoryModels())
        let layouts = pair.map(\.layout)
        let session = SwitchSession(switcher: LayoutSwitcher(layouts: layouts, models: models, active: 0))
        var last: SwitchKeyOutcome = .pass
        for word in ["a", "bkb", "b"] {
            for press in try XCTUnwrap(layouts[0].presses(typing: word)) {
                _ = session.keyDown(keyCode: press.key, modifiers: .init(shift: press.shift), now: 1)
            }
            last = session.keyDown(keyCode: 49, modifiers: .init(), now: 1)
        }
        XCTAssertEqual(last.edit, SwitchEdit(deleteCount: 1, text: "b ", layout: 1, undoable: true))
        XCTAssertEqual(session.activeLayout, 1)
        let back = session.keyDown(keyCode: SwitchSession.backspaceKey, modifiers: .init(), now: 2)
        XCTAssertEqual(back.edit, SwitchEdit(deleteCount: 2, text: "и ", layout: 1, undoable: false))
        XCTAssertEqual(session.activeLayout, 1)
    }

    /// From the council review before the release.
    func testAWordOnTheNeverListStaysWithPunctuationAroundIt() throws {
        guard let pair = SwitchSystemLayouts.pair() else { throw XCTSkip("English and Russian layouts are not both enabled") }
        let models = try XCTUnwrap(SwitchLiveLayoutsTests.repositoryModels())
        let layouts = pair.map(\.layout)
        let switcher = LayoutSwitcher(layouts: layouts, models: models, active: 0)
        switcher.exceptions = ["ghbdtn"]
        for word in ["ghbdtn", "ghbdtn!", "(ghbdtn)"] {
            for press in try XCTUnwrap(layouts[0].presses(typing: word)) { _ = switcher.feed(press) }
            XCTAssertNil(switcher.feed(LayoutKeyPress(key: LayoutKeyPress.spaceKey, shift: false)), word)
        }
    }

    /// Switch reads every key: turning it on is each Mac's own decision.
    func testTheSwitchSettingStaysOnThisMac() {
        XCTAssertFalse(SettingsSyncItem.syncsPreference("sidekey.preferences.layoutSwitch"))
        XCTAssertFalse(SettingsSyncItem.syncsPreference("sidekey.preferences.layoutSwitchLanguage"))
        XCTAssertTrue(SettingsSyncItem.syncsPreference("sidekey.preferences.layoutSwitchExceptions"))
        XCTAssertNotNil(ConfigBackupRegistry.entries["sidekey.preferences.layoutSwitchLanguage"])
    }

    /// A key Whytap typed itself never answers a Case prompt, and a tap that
    /// macOS switched off forgets what it remembered.
    func testSyntheticKeysAndADisabledTapAreHandledInSource() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Sidekey")
        let caseTap = try String(contentsOf: root.appendingPathComponent("Case/Approval/CaseApprovalKeyTap.swift"), encoding: .utf8)
        XCTAssertTrue(caseTap.contains("!= SpaceHoldMonitor.syntheticEventTag"))
        let switchTap = try String(contentsOf: root.appendingPathComponent("Switch/SwitchKeyTap.swift"), encoding: .utf8)
        XCTAssertFalse(switchTap.contains("DispatchQueue.main.sync"), "the tap callback never waits for the main thread without a limit")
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
