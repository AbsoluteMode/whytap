import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Sidekey

/// Switch as a person meets it: keys go in, the text field and the layout
/// come out. Uses the frequency tables the app ships and the US and Russian
/// key tables.
// WHY: .project-docs/decisions/2026-11-29-layout-switch.md
final class SwitchSessionTests: XCTestCase {
    private static let letters: [(key: UInt16, en: String, ru: String)] = [
        (12, "q", "й"), (13, "w", "ц"), (14, "e", "у"), (15, "r", "к"), (17, "t", "е"), (16, "y", "н"),
        (32, "u", "г"), (34, "i", "ш"), (31, "o", "щ"), (35, "p", "з"), (33, "[", "х"), (30, "]", "ъ"),
        (0, "a", "ф"), (1, "s", "ы"), (2, "d", "в"), (3, "f", "а"), (5, "g", "п"), (4, "h", "р"),
        (38, "j", "о"), (40, "k", "л"), (37, "l", "д"), (41, ";", "ж"), (39, "'", "э"),
        (6, "z", "я"), (7, "x", "ч"), (8, "c", "с"), (9, "v", "м"), (11, "b", "и"), (45, "n", "т"),
        (46, "m", "ь"), (43, ",", "б"), (47, ".", "ю"),
    ]

    static let layouts: [KeyboardLayout] = {
        var english: [LayoutKeyPress: String] = [:]
        var russian: [LayoutKeyPress: String] = [:]
        for letter in letters {
            english[LayoutKeyPress(key: letter.key, shift: false)] = letter.en
            russian[LayoutKeyPress(key: letter.key, shift: false)] = letter.ru
            english[LayoutKeyPress(key: letter.key, shift: true)] = letter.en.uppercased()
            russian[LayoutKeyPress(key: letter.key, shift: true)] = letter.ru.uppercased()
        }
        for shift in [false, true] {
            english[LayoutKeyPress(key: 49, shift: shift)] = " "
            russian[LayoutKeyPress(key: 49, shift: shift)] = " "
        }
        return [KeyboardLayout(name: "en", table: english, compositions: []),
                KeyboardLayout(name: "ru", table: russian, compositions: [])]
    }()

    /// The shipped tables, read from the repository as the app reads them from its bundle.
    static let models = SwitchLiveLayoutsTests.repositoryModels()!

    /// A text field and a keyboard: applies what the key tap would.
    private final class Desk {
        let session: SwitchSession
        var text = ""
        var layout: Int
        var now: TimeInterval = 100
        var asked: [String] = []
        var converted: [String] = []

        init(layout: Int, exceptions: Set<String> = []) {
            self.layout = layout
            session = SwitchSession(switcher: LayoutSwitcher(
                layouts: SwitchSessionTests.layouts, models: SwitchSessionTests.models, active: layout))
            session.exceptions = exceptions
        }

        /// Types the characters on the keys that print them in `keysOf`
        /// (0 English, 1 Russian), whatever layout is active.
        func type(_ string: String, keysOf: Int) {
            for character in string {
                let press = SwitchSessionTests.press(for: character, layout: keysOf)
                key(press.key, SwitchSession.Modifiers(shift: press.shift))
            }
        }

        func key(_ keyCode: UInt16, _ modifiers: SwitchSession.Modifiers = .init()) {
            now += 0.1
            let outcome = session.keyDown(keyCode: keyCode, modifiers: modifiers, now: now)
            if let asked = outcome.suggestion { self.asked.append(asked.typed); converted.append(asked.converted) }
            if let edit = outcome.edit {
                text.removeLast(edit.deleteCount)
                text += edit.text
                layout = edit.layout
                session.systemLayoutChanged(to: layout)
            }
            guard !outcome.swallow else { return }
            if keyCode == SwitchSession.backspaceKey {
                if !text.isEmpty { text.removeLast() }
            } else if !modifiers.command, !modifiers.control, !modifiers.option {
                text += SwitchSessionTests.layouts[layout].render([LayoutKeyPress(key: keyCode, shift: modifiers.shift)])
            }
        }

        func backspace() { key(SwitchSession.backspaceKey) }
    }

    private static func press(for character: Character, layout: Int) -> LayoutKeyPress {
        if character == " " { return LayoutKeyPress(key: 49, shift: false) }
        let lower = String(character).lowercased()
        let letter = letters.first { (layout == 0 ? $0.en : $0.ru) == lower }!
        return LayoutKeyPress(key: letter.key, shift: String(character) != lower)
    }

    func testRussianWordTypedInEnglishIsRetypedAndTheLayoutFollows() {
        let desk = Desk(layout: 0)
        desk.type("привет ", keysOf: 1)
        XCTAssertEqual(desk.text, "привет ")
        XCTAssertEqual(desk.layout, 1)
        // The next words are already Russian and stay untouched.
        desk.type("как дела ", keysOf: 1)
        XCTAssertEqual(desk.text, "привет как дела ")
    }

    func testEnglishPhraseTypedInRussianIsRetyped() {
        let desk = Desk(layout: 1)
        desk.type("next gen ", keysOf: 0)
        XCTAssertEqual(desk.text, "next gen ")
        XCTAssertEqual(desk.layout, 0)

        let acronym = Desk(layout: 1)
        acronym.type("это ", keysOf: 1)
        acronym.type("llm ", keysOf: 0)
        XCTAssertEqual(acronym.text, "это llm ")
    }

    func testTextInTheRightLayoutIsLeftAlone() {
        let english = Desk(layout: 0)
        english.type("the weather is nice today and we went for a walk ", keysOf: 0)
        XCTAssertEqual(english.text, "the weather is nice today and we went for a walk ")
        XCTAssertEqual(english.layout, 0)

        let russian = Desk(layout: 1)
        russian.type("сегодня хорошая погода и мы пошли гулять ща шт ", keysOf: 1)
        XCTAssertEqual(russian.text, "сегодня хорошая погода и мы пошли гулять ща шт ")
        XCTAssertEqual(russian.layout, 1)
    }

    func testBackspaceRightAfterTakesTheChangeBackAndTheWordThenStays() {
        let desk = Desk(layout: 0)
        desk.type("привет ", keysOf: 1)
        desk.backspace()
        XCTAssertEqual(desk.text, "ghbdtn ")
        XCTAssertEqual(desk.layout, 0)
        // Typed again in the same place it is the person's word.
        desk.type("привет ", keysOf: 1)
        XCTAssertEqual(desk.text, "ghbdtn ghbdtn ")
        // And a Backspace now is an ordinary Backspace.
        desk.backspace()
        XCTAssertEqual(desk.text, "ghbdtn ghbdtn")
    }

    func testBackspaceLaterOnlyDeletes() {
        let desk = Desk(layout: 0)
        desk.type("привет ", keysOf: 1)
        desk.now += SwitchSession.undoWindow + 1
        desk.backspace()
        XCTAssertEqual(desk.text, "привет")
        XCTAssertEqual(desk.layout, 1)
    }

    func testAKeyAfterTheChangeMakesBackspaceOrdinary() {
        let desk = Desk(layout: 0)
        desk.type("привет ", keysOf: 1)
        desk.type("к", keysOf: 1)
        desk.backspace()
        XCTAssertEqual(desk.text, "привет ")
    }

    func testQuestionUsesTheCurrentAnswerWithAllModifiersAndNoRepeat() {
        let desk = Desk(layout: 0)
        let session = desk.session
        session.asking = true
        session.confirmations.accept = .init(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(controlKey), keyTitle: "J")
        session.confirmations.decline = .init(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey | shiftKey), keyTitle: "J")
        func answer(_ flags: SwitchSession.Modifiers) -> Bool? {
            session.keyDown(keyCode: UInt16(kVK_ANSI_J), modifiers: flags, now: 500).answer
        }
        XCTAssertEqual(answer(.init(control: true)), true)
        XCTAssertEqual(answer(.init(shift: true, command: true)), false)
        XCTAssertNil(answer(.init(control: true, repeated: true)))
        XCTAssertNil(answer(.init(control: true, function: true)))
        XCTAssertNil(answer(.init(command: true)))
        XCTAssertNil(session.keyDown(keyCode: SwitchSession.yesKey, modifiers: .init(option: true), now: 500).answer)
        session.asking = false
        XCTAssertNil(answer(.init(control: true)))
    }

    func testTakingTheSameWordBackTwiceAsksAboutAnException() {
        let desk = Desk(layout: 0)
        desk.type("привет ", keysOf: 1)
        desk.backspace()
        XCTAssertEqual(desk.asked, [])
        // Elsewhere (a click) the word is judged again.
        desk.session.forget()
        desk.type("привет ", keysOf: 1)
        XCTAssertEqual(desk.text, "ghbdtn привет ")
        desk.backspace()
        XCTAssertEqual(desk.asked, ["ghbdtn"])
        XCTAssertEqual(desk.converted, ["привет"])
        // While the question is shown, Option-Y and Option-N are its answers and reach no app.
        XCTAssertEqual(desk.session.keyDown(keyCode: 16, modifiers: .init(option: true), now: 500), .pass)
        desk.session.asking = true
        XCTAssertEqual(desk.session.keyDown(keyCode: 16, modifiers: .init(option: true), now: 500),
                       SwitchKeyOutcome(swallow: true, answer: true))
        XCTAssertEqual(desk.session.keyDown(keyCode: 45, modifiers: .init(option: true), now: 500),
                       SwitchKeyOutcome(swallow: true, answer: false))
        // A plain letter on those keys is still the person's text.
        XCTAssertFalse(desk.session.keyDown(keyCode: 16, modifiers: .init(), now: 500).swallow)
        XCTAssertEqual(desk.text, "ghbdtn ghbdtn ")
    }

    func testUnusedFlipPassesThrough() {
        let desk = Desk(layout: 0)
        XCTAssertEqual(desk.session.keyDown(keyCode: 6, modifiers: .init(option: true), now: 500), .pass)
    }

    func testASavedExceptionIsNeverRetyped() {
        let desk = Desk(layout: 0, exceptions: ["ghbdtn"])
        desk.type("привет ", keysOf: 1)
        XCTAssertEqual(desk.text, "ghbdtn ")
        XCTAssertEqual(desk.layout, 0)
    }

    func testManualShortcutNeedsBothALayoutPairAndAFreeBindingEvenWithAutomaticSwitchingOff() {
        for hasPair in [false, true] {
            for free in [false, true] {
                let switcher = LayoutSwitcher(layouts: Self.layouts, models: Self.models, active: 0)
                let session = SwitchSession(switcher: switcher, hasSecondLayout: hasPair)
                session.automaticLayout = false
                session.flipEnabled = free
                _ = session.keyDown(keyCode: 5, modifiers: .init(), now: 0)
                let result = session.keyDown(keyCode: 6, modifiers: .init(option: true), now: 1)
                if hasPair && free {
                    XCTAssertEqual(result.edit?.text, "п")
                    XCTAssertTrue(result.swallow)
                } else {
                    XCTAssertEqual(result, .pass)
                }
            }
        }
    }

    func testTheShortcutTurnsTheLastWordByHand() {
        let desk = Desk(layout: 0, exceptions: ["ghbdtn"])
        desk.type("привет ", keysOf: 1)
        desk.key(6, SwitchSession.Modifiers(option: true))
        XCTAssertEqual(desk.text, "привет ")
        XCTAssertEqual(desk.layout, 1)
    }

    /// Taking a change back is Backspace only: the shortcut leaves it alone.
    func testTheShortcutDoesNotTakeAChangeBack() {
        let desk = Desk(layout: 0)
        desk.type("привет ", keysOf: 1)
        desk.now += 1
        desk.key(6, SwitchSession.Modifiers(option: true))
        XCTAssertEqual(desk.text, "привет ")
        XCTAssertEqual(desk.layout, 1)
    }

    func testTheFirstWordAfterSwitchingByHandIsThePersonsOwn() {
        let desk = Desk(layout: 0)
        desk.type("hello ", keysOf: 0)
        desk.layout = 1
        desk.session.systemLayoutChanged(to: 1)
        desk.type("ghbdtn ", keysOf: 0)
        XCTAssertEqual(desk.text, "hello привет ", "typed on purpose in the layout just chosen")
        XCTAssertEqual(desk.layout, 1)
    }

    /// The owner's first try: he switched to English by hand and typed Russian.
    func testAWrongWordRightAfterSwitchingByHandIsStillRetyped() {
        let desk = Desk(layout: 1)
        desk.type("привет ", keysOf: 1)
        desk.layout = 0
        desk.session.systemLayoutChanged(to: 0)
        desk.type("привет как дела ", keysOf: 1)
        XCTAssertEqual(desk.text, "привет привет как дела ")
        XCTAssertEqual(desk.layout, 1)

        // A real English word after the manual switch stays.
        let calm = Desk(layout: 1)
        calm.type("привет ", keysOf: 1)
        calm.layout = 0
        calm.session.systemLayoutChanged(to: 0)
        calm.type("hello there my friend ", keysOf: 0)
        XCTAssertEqual(calm.text, "привет hello there my friend ")
    }

    /// The owner's case: the layout had just changed (macOS switched it with
    /// the app) and the keys of "мне" stayed Latin until a second word came.
    func testAThreeLetterWordRightAfterTheLayoutChangedIsRetyped() {
        let desk = Desk(layout: 1)
        desk.type("привет ", keysOf: 1)
        desk.layout = 0
        desk.session.systemLayoutChanged(to: 0)
        desk.type("мне ", keysOf: 1)
        XCTAssertEqual(desk.text, "привет мне ")
        XCTAssertEqual(desk.layout, 1)

        // Two letters typed in the layout just chosen stay the person's own.
        let short = Desk(layout: 1)
        short.type("привет ", keysOf: 1)
        short.layout = 0
        short.session.systemLayoutChanged(to: 0)
        short.type("gj ", keysOf: 0)
        XCTAssertEqual(short.text, "привет gj ")
        XCTAssertEqual(short.layout, 0)

        // A real three-letter word of the layout just chosen stays.
        let real = Desk(layout: 1)
        real.type("привет ", keysOf: 1)
        real.layout = 0
        real.session.systemLayoutChanged(to: 0)
        real.type("the ", keysOf: 0)
        XCTAssertEqual(real.text, "привет the ")
        let russian = Desk(layout: 0)
        russian.type("hello ", keysOf: 0)
        russian.layout = 1
        russian.session.systemLayoutChanged(to: 1)
        russian.type("мир ", keysOf: 1)
        XCTAssertEqual(russian.text, "hello мир ")
    }

    /// The owner's case: Russian letters that sit on punctuation keys. The
    /// keys of "я хз" print "z [p" and those of "же" print ";t".
    func testAShortWordWithALetterOnAPunctuationKeyIsRetyped() {
        for keys in ["я хз ", "хз ", "же ", "я же "] {
            let desk = Desk(layout: 0)
            desk.type(keys, keysOf: 1)
            XCTAssertEqual(desk.text, keys)
            XCTAssertEqual(desk.layout, 1, keys)
        }
        // English with punctuation around a letter stays: a label and a comma,
        // a word and a full stop.
        for text in ["option c, then ", "plan b. ", "see p. "] {
            let desk = Desk(layout: 0)
            desk.type(text, keysOf: 0)
            XCTAssertEqual(desk.text, text)
            XCTAssertEqual(desk.layout, 0, text)
        }
    }

    /// The owner's case: macOS switched the layout with the app and said so
    /// a moment late, after the first key of the next word. The key typed
    /// before the notice belongs to the word: the owner got "jк норм", the
    /// first letter left behind and the rest turned without it.
    func testAKeyTypedBeforeTheLateLayoutNoticeStaysInItsWord() {
        let desk = Desk(layout: 1)
        desk.type("привет ", keysOf: 1)
        // Another app comes to the front: the field already prints Latin,
        // the session still believes Russian.
        desk.session.forget()
        desk.text = ""
        desk.layout = 0
        desk.type("о", keysOf: 1)
        desk.session.systemLayoutChanged(to: 0)
        desk.type("к норм ", keysOf: 1)
        XCTAssertEqual(desk.text, "ок норм ")
        XCTAssertEqual(desk.layout, 1)

        // The same with a word that is fine as typed: nothing is touched.
        let calm = Desk(layout: 1)
        calm.type("привет ", keysOf: 1)
        calm.session.forget()
        calm.text = ""
        calm.layout = 0
        calm.type("h", keysOf: 0)
        calm.session.systemLayoutChanged(to: 0)
        calm.type("ello there ", keysOf: 0)
        XCTAssertEqual(calm.text, "hello there ")
        XCTAssertEqual(calm.layout, 0)

        // A change by hand in the middle of a token, after words typed here,
        // starts the word anew: the Russian key before it is not read as Latin.
        let byHand = Desk(layout: 1)
        byHand.type("привет э", keysOf: 1)
        byHand.layout = 0
        byHand.session.systemLayoutChanged(to: 0)
        byHand.type("hello there ", keysOf: 0)
        XCTAssertEqual(byHand.text, "привет эhello there ")
        XCTAssertEqual(byHand.layout, 0)
    }

    /// Review finding: one letter and a semicolon or a bracket end a statement
    /// in English code and prose. After a word typed here confirmed the
    /// layout, such a token is not a Russian word typed in the wrong layout.
    func testALetterAndASemicolonAfterEnglishWordsStay() {
        for text in ["throw e; ", "float f; ", "return a[i]; ", "set [f x] "] {
            let desk = Desk(layout: 0)
            desk.type(text, keysOf: 0)
            XCTAssertEqual(desk.text, text)
            XCTAssertEqual(desk.layout, 0, text)
        }
    }

    /// Review finding: macOS switches the layout with the app, and the first
    /// thing typed there is often a lone "ок" or "хз".
    func testAShortRussianWordRightAfterTheLayoutNoticeIsRetyped() {
        for keys in ["ок ", "хз ", "же "] {
            let desk = Desk(layout: 1)
            desk.type("привет ", keysOf: 1)
            desk.layout = 0
            desk.session.systemLayoutChanged(to: 0)
            desk.type(keys, keysOf: 1)
            XCTAssertEqual(desk.text, "привет " + keys)
            XCTAssertEqual(desk.layout, 1, keys)
        }
    }

    /// The owner: "ок" is often the whole message. Its keys print "jr", a
    /// token of English text, so frequency alone leaves it.
    func testTheRussianOkTypedAloneIsRetyped() {
        let desk = Desk(layout: 0)
        desk.type("ок ", keysOf: 1)
        XCTAssertEqual(desk.text, "ок ")
        XCTAssertEqual(desk.layout, 1)

        // After English words the same keys stay: a name and "jr".
        let english = Desk(layout: 0)
        english.type("john smith jr ", keysOf: 0)
        XCTAssertEqual(english.text, "john smith jr ")
        XCTAssertEqual(english.layout, 0)

        // Backspace gives it back, and it is then left alone here.
        desk.backspace()
        XCTAssertEqual(desk.text, "jr ")
        XCTAssertEqual(desk.layout, 0)
    }

    func testAShortWordAloneIsRetyped() {
        let desk = Desk(layout: 0)
        desk.type("как ", keysOf: 1)
        XCTAssertEqual(desk.text, "как ")
    }

    /// The owner's second report: macOS was on English, Switch still believed
    /// Russian. The layout macOS reports when asked puts the core right; the
    /// character inside a key event is not trusted (it lagged in his trial).
    func testAskingMacOSCorrectsAStaleLayoutAndTheEventCharacterDoesNot() {
        let desk = Desk(layout: 1)
        desk.layout = 0 // macOS changed it; no notification came
        desk.session.syncSystemLayout(0)
        desk.type("я бы хотел что то сделать ", keysOf: 1)
        XCTAssertEqual(desk.text, "я бы хотел что то сделать ")
        XCTAssertEqual(desk.layout, 1)
        // Agreeing answers change nothing: the word in progress survives the poll.
        let steady = Desk(layout: 0)
        steady.type("прив", keysOf: 1)
        steady.session.syncSystemLayout(0)
        steady.type("ет ", keysOf: 1)
        XCTAssertEqual(steady.text, "привет ")

        // A lagging character in the event must not move the core.
        let lagging = Desk(layout: 0)
        for character in "привет " {
            let press = SwitchSessionTests.press(for: character, layout: 1)
            let outcome = lagging.session.keyDown(keyCode: press.key, modifiers: .init(shift: press.shift),
                                                  printed: SwitchSessionTests.layouts[1].render([press]), now: 1)
            if let edit = outcome.edit { XCTAssertEqual(edit.text, "привет ") }
        }
        XCTAssertEqual(lagging.session.activeLayout, 1, "replaced as usual, by the core's own layout")
    }

    func testAWordFromAlwaysReplaceIsTurnedWhateverTheModelsSay() {
        let desk = Desk(layout: 1)
        desk.session.forced = ["ддь"]
        desk.type("ддь ", keysOf: 1)
        XCTAssertEqual(desk.text, "llm ")
        XCTAssertEqual(desk.layout, 0)
        // A real word of the layout is turned too if the person listed it.
        let own = Desk(layout: 0)
        own.session.forced = ["hello"]
        own.type("hello ", keysOf: 0)
        XCTAssertEqual(own.text, "руддщ ")
    }

    func testAnUnansweredQuestionIsAskedAgainAndANoIsFinal() {
        func undoOnce(_ desk: Desk) {
            desk.session.forget()
            desk.type("привет ", keysOf: 1)
            desk.backspace()
        }
        let silent = Desk(layout: 0)
        undoOnce(silent); undoOnce(silent)
        XCTAssertEqual(silent.asked, ["ghbdtn"])
        silent.session.questionEnded(typed: "ghbdtn", declined: false)
        undoOnce(silent)
        XCTAssertEqual(silent.asked, ["ghbdtn", "ghbdtn"], "not seen: asked again at the next undo")
        silent.session.questionEnded(typed: "ghbdtn", declined: false)
        undoOnce(silent)
        XCTAssertEqual(silent.asked.count, 2, "two unanswered questions are enough")

        let refused = Desk(layout: 0)
        undoOnce(refused); undoOnce(refused)
        refused.session.questionEnded(typed: "ghbdtn", declined: true)
        undoOnce(refused)
        XCTAssertEqual(refused.asked, ["ghbdtn"], "a No is not asked about again")
    }

    func testAWordShowsWhatItBecomesInTheOtherLayout() {
        let layouts = SwitchSessionTests.layouts
        XCTAssertEqual(LayoutSwitchController.counterpart(of: "ддь", layouts: layouts), "llm")
        XCTAssertEqual(LayoutSwitchController.counterpart(of: "ghbdtn", layouts: layouts), "привет")
        XCTAssertEqual(LayoutSwitchController.counterpart(of: "Next", layouts: layouts), "Туче")
        XCTAssertNil(LayoutSwitchController.counterpart(of: "   ", layouts: layouts))
        XCTAssertNil(LayoutSwitchController.counterpart(of: "日本", layouts: layouts))
    }

    func testPausedOrOutsideThePairNothingHappens() {
        let paused = Desk(layout: 0)
        paused.session.destination = .paused
        paused.type("привет ", keysOf: 1)
        XCTAssertEqual(paused.text, "ghbdtn ")

        let other = Desk(layout: 0)
        other.session.systemLayoutChanged(to: nil)
        other.type("привет ", keysOf: 1)
        XCTAssertEqual(other.text, "ghbdtn ")
    }

    @MainActor
    func testBackgroundAppLaunchAndExitKeepTheWordAndItsUndo() {
        let desk = Desk(layout: 0)
        let controller = makeController(for: desk)
        controller.updateDestination(.external, frontPID: 11, for: nil)
        desk.type("прив", keysOf: 1)
        let revision = desk.session.focusRevision
        controller.updateDestination(.external, frontPID: 11, for: NSWorkspace.didLaunchApplicationNotification)
        desk.session.syncSystemLayout(0)
        desk.type("ет ", keysOf: 1)
        XCTAssertEqual(desk.text, "привет ")
        XCTAssertEqual(desk.layout, 1)
        controller.updateDestination(.external, frontPID: 11, for: NSWorkspace.didTerminateApplicationNotification)
        XCTAssertEqual(desk.session.focusRevision, revision)
        desk.backspace()
        XCTAssertEqual(desk.text, "ghbdtn ")
        XCTAssertEqual(desk.layout, 0)
    }

    @MainActor
    func testBackgroundExitCannotRestoreAnUnavailableLayout() {
        let desk = Desk(layout: 0)
        let controller = makeController(for: desk)
        controller.updateDestination(.external, frontPID: 11, for: nil)
        desk.type("прив", keysOf: 1)
        desk.session.syncSystemLayout(nil)
        controller.updateDestination(.external, frontPID: 11, for: NSWorkspace.didTerminateApplicationNotification)
        desk.type("ет ", keysOf: 1)
        XCTAssertEqual(desk.text, "ghbdtn ")
        desk.session.syncSystemLayout(0)
        desk.type("привет ", keysOf: 1)
        XCTAssertEqual(desk.text, "ghbdtn привет ")
    }

    @MainActor
    func testBackgroundSwitcherPausesAndResumesOnlyAfterTheLastOneQuits() {
        let desk = Desk(layout: 0)
        let controller = makeController(for: desk)
        controller.updateDestination(.external, frontPID: 11, for: nil)
        controller.updateDestination(.paused, frontPID: 11, other: "Punto Switcher",
                                     for: NSWorkspace.didLaunchApplicationNotification)
        XCTAssertEqual(controller.state, .pausedBy("Punto Switcher"))
        XCTAssertEqual(desk.session.destination, .paused)
        controller.updateDestination(.paused, frontPID: 11, other: "Caramba Switcher",
                                     for: NSWorkspace.didTerminateApplicationNotification)
        XCTAssertEqual(controller.state, .pausedBy("Caramba Switcher"))
        controller.updateDestination(.external, frontPID: 11, for: NSWorkspace.didTerminateApplicationNotification)
        XCTAssertEqual(controller.state, .working)
        XCTAssertEqual(desk.session.destination, .external)
    }

    @MainActor
    func testAppOrKeyboardFocusChangesStillForgetTheWord() {
        let changes: [(Notification.Name, pid_t?, SwitchSession.Destination)] = [
            (NSWorkspace.didActivateApplicationNotification, 12, .external),
            (NSWorkspace.didActivateApplicationNotification, 11, .external),
            (NSWorkspace.didLaunchApplicationNotification, 12, .external),
            (NSWorkspace.didTerminateApplicationNotification, nil, .external),
            (NSWorkspace.didLaunchApplicationNotification, 11, .paused),
            (NSWindow.didBecomeKeyNotification, 11, .local),
            (NSWindow.didResignKeyNotification, 11, .external),
        ]
        for (notification, pid, destination) in changes {
            let desk = Desk(layout: 0)
            let controller = makeController(for: desk)
            controller.updateDestination(.external, frontPID: 11, for: nil)
            desk.type("прив", keysOf: 1)
            let revision = desk.session.focusRevision
            controller.updateDestination(destination, frontPID: pid, for: notification)
            XCTAssertEqual(desk.session.destination, destination)
            XCTAssertNotEqual(desk.session.focusRevision, revision)
            desk.type("ет ", keysOf: 1)
            XCTAssertEqual(desk.text, "ghbdtn ", notification.rawValue)
        }
    }

    @MainActor
    private func makeController(for desk: Desk) -> LayoutSwitchController {
        let tap = NoTap()
        tap.session = desk.session
        return LayoutSwitchController(defaults: UserDefaults(suiteName: "switch-focus-\(UUID().uuidString)")!, tap: tap)
    }

    func testAShortcutOrAnArrowForgetsTheWordInProgress() {
        let desk = Desk(layout: 0)
        desk.type("прив", keysOf: 1)
        desk.key(123) // left arrow: the cursor is elsewhere
        desk.type("ет ", keysOf: 1)
        XCTAssertEqual(desk.text, "ghbdtn ", "the halves are not one word any more")

        let shortcut = Desk(layout: 0)
        shortcut.type("прив", keysOf: 1)
        shortcut.key(0, SwitchSession.Modifiers(command: true))
        shortcut.type("ет ", keysOf: 1)
        XCTAssertEqual(shortcut.text, "ghbdtn ")
    }

    @MainActor
    func testSwitchYieldsAnswerKeysToPromptsInEitherOrder() {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        let tap = NoTap()
        let desk = Desk(layout: 0)
        tap.session = desk.session
        let state = AppState.shared
        let controller = LayoutSwitchController(defaults: defaults, tap: tap)
        defer {
            controller.stop()
            state.agentApprovalActive = false
            state.caseApprovalActive = false
            defaults.removePersistentDomain(forName: name)
        }
        controller.start(showStatus: { _ in })
        let question = SwitchSuggestion(typed: "ghbdtn", converted: "привет")
        func undoWord() {
            desk.session.forget()
            desk.type("привет ", keysOf: 1)
            desk.backspace()
        }
        undoWord()
        for keyPath in [\AppState.agentApprovalActive, \AppState.caseApprovalActive] {
            undoWord()
            controller.ask(question)
            XCTAssertTrue(desk.session.asking)
            state[keyPath: keyPath] = true
            XCTAssertNil(controller.suggestion)
            XCTAssertFalse(desk.session.asking)
            controller.ask(question)
            XCTAssertNil(controller.suggestion)
            for key in [SwitchSession.yesKey, SwitchSession.noKey] {
                XCTAssertEqual(desk.session.keyDown(keyCode: key, modifiers: .init(option: true), now: 100), .pass)
            }
            state[keyPath: keyPath] = false
        }
        XCTAssertEqual(desk.asked.count, 2)
        undoWord()
        XCTAssertEqual(desk.asked.count, 3, "Interruptions must not count as unanswered questions")
        XCTAssertEqual(desk.text, String(repeating: "ghbdtn ", count: 4))
        for _ in 0..<2 {
            controller.ask(question)
            controller.answerSuggestion(false, timedOut: true)
            undoWord()
        }
        XCTAssertEqual(desk.asked.count, 4, "Two actual timeouts still silence the question")
        XCTAssertEqual(controller.exceptions, [])
    }

    @MainActor
    func testSwitchConflictChecksWorkInBothDirections() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = HotkeyPreferences(defaults: defaults)
        var draft = preferences.configuration
        draft.meetingRecordShortcut = .combo(SwitchShortcut.standard.combo)
        XCTAssertTrue(draft.conflicts.isEmpty)
        defaults.set(true, forKey: LayoutSwitchController.defaultsKey)
        XCTAssertThrowsError(try preferences.apply(draft), "A stale draft must recheck Switch")
        var current = preferences.configuration
        current.meetingRecordShortcut = .combo(SwitchShortcut.standard.combo)
        XCTAssertEqual(current.conflicts.first?.actionTitles, ["Meeting record", "Type Helper"])
        preferences.typeHelperHasLayoutPair = false
        XCTAssertNil(preferences.configuration.switchFlipShortcut)
        preferences.typeHelperHasLayoutPair = true
        let controller = LayoutSwitchController(defaults: defaults, tap: NoTap())
        XCTAssertFalse(controller.setFlipShortcut(SwitchShortcut(keyCode: 46, option: true)))
        let replacement = SwitchShortcut(keyCode: 47, option: true)
        XCTAssertTrue(controller.setFlipShortcut(replacement))
        XCTAssertEqual(SwitchShortcut(shortcut: .combo(replacement.combo)), replacement)
        XCTAssertNoThrow(try preferences.apply(draft))
    }

    func testControllerWithoutLayoutsOrTapStaysOffAndKeepsExceptions() async {
        let suite = "switch-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        await MainActor.run {
            let controller = LayoutSwitchController(defaults: defaults, tap: NoTap(), loadModels: { _ in nil })
            XCTAssertFalse(controller.isEnabled, "off until the person turns it on")
            XCTAssertEqual(controller.state, .off)
            controller.addException(" Ghbdtn  rfr ")
            controller.addException("ghbdtn")
            XCTAssertEqual(controller.exceptions, ["ghbdtn", "rfr"])
            controller.removeException("rfr")
            XCTAssertEqual(defaults.stringArray(forKey: LayoutSwitchController.exceptionsKey), ["ghbdtn"])
            XCTAssertNil(LayoutSwitchSettings.problem(.working))
            // The two lists: a word lives in one of them only (needs this Mac's two layouts).
            if controller.addAlways("Ghbdtn") {
                XCTAssertEqual(controller.always, ["ghbdtn"])
                XCTAssertEqual(controller.exceptions, [])
                controller.addException("ghbdtn")
                XCTAssertEqual(controller.always, [])
                XCTAssertEqual(controller.exceptions, ["ghbdtn"])
            }
            // The hand-flip shortcut: Option-Z by default, saved, never a bare key or the question's keys.
            XCTAssertEqual(controller.flipShortcut, .standard)
            XCTAssertFalse(controller.setFlipShortcut(SwitchShortcut(keyCode: 46, option: true)))
            XCTAssertFalse(controller.setFlipShortcut(SwitchShortcut(keyCode: 6)))
            XCTAssertFalse(controller.setFlipShortcut(SwitchShortcut(keyCode: 6, shift: true)))
            XCTAssertFalse(controller.setFlipShortcut(SwitchShortcut(keyCode: 16, option: true)))
            XCTAssertTrue(controller.setFlipShortcut(SwitchShortcut(keyCode: 49, shift: true, option: true)))
            XCTAssertEqual(LayoutSwitchController(defaults: defaults, tap: NoTap(), loadModels: { _ in nil }).flipShortcut,
                           SwitchShortcut(keyCode: 49, shift: true, option: true))
            XCTAssertEqual(SwitchShortcut.standard.keycaps(key: "Z"), ["\u{2325}", "Z"])
            XCTAssertNotNil(LayoutSwitchSettings.problem(.pausedBy("Punto Switcher")))
        }
    }
}

@MainActor
private final class NoTap: SwitchKeyTapping {
    var session: SwitchSession?
    func start(session: SwitchSession, select: @escaping @MainActor (Int) -> Void,
               applied: @escaping @MainActor (SwitchKeyOutcome) -> Void,
               onFailure: @escaping @MainActor () -> Void) -> Bool { false }
    func stop() {}
    func withSession(_ body: (SwitchSession) -> Void) { if let session { body(session) } }
    var eventCount: Int { -1 }
}
