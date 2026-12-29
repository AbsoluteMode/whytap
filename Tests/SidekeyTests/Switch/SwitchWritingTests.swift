import Carbon.HIToolbox
import CoreGraphics
import XCTest
@testable import Sidekey

/// A simulated external editor using the same physical keys and shortened
/// edits as the global tap. Never posts keys or changes the system layout.
final class SwitchWritingTests: XCTestCase {
    private static let layouts = SwitchSessionTests.layouts.enumerated().map { index, base in
        var table: [LayoutKeyPress: String] = [:]
        for key in UInt16(0)...50 {
            for shift in [false, true] {
                let press = LayoutKeyPress(key: key, shift: shift)
                if base.prints(press) { table[press] = base.render([press]) }
            }
        }
        // US and Russian (Apple) punctuation, including Б and Ю.
        let symbols: [(UInt16, String, String)] = [
            (18, "1!", "1!"), (19, "2@", "2\""), (20, "3#", "3№"), (22, "6^", "6,"),
            (21, "4$", "4%"), (23, "5%", "5:"), (28, "8*", "8;"),
            (25, "9(", "9("), (29, "0)", "0)"),
            (26, "7&", "7."), (27, "-_", "-_"), (39, "'\"", "эЭ"), (41, ";:", "жЖ"),
            (42, "\\|", "ёЁ"), (43, ",<", "бБ"), (44, "/?", "/?"), (47, ".>", "юЮ"),
        ]
        for (key, en, ru) in symbols {
            let pair = index == 0 ? en : ru
            table[.init(key: key, shift: false)] = String(pair.prefix(1))
            table[.init(key: key, shift: true)] = String(pair.suffix(1))
        }
        return KeyboardLayout(name: base.name, table: table, compositions: [])
    }

    final class Desk {
        let session: SwitchSession
        var text = ""
        var time = 1.0
        var edits: [SwitchEdit] = []
        var selections: [Int] = []
        var suggestions: [SwitchSuggestion] = []
        private var feedback = TypeHelperFeedback()
        var statuses: [LayoutSwitchIslandStatus] = []

        init(_ active: Int, typos: Bool = true, punctuation: Bool = true, language: String = "ru",
             predictor: WritingPredictor? = nil) {
            let core = LayoutSwitcher(layouts: layouts, models: SwitchSessionTests.models, active: active,
                                      nativeLanguage: language)
            core.writingPredictor = predictor
            session = SwitchSession(switcher: core)
            session.writing = LayoutWriting(typos: typos, punctuation: punctuation)
        }

        func type(_ string: String, keys: Int? = nil) throws {
            let layout = layouts[keys ?? session.activeLayout]
            for press in try XCTUnwrap(layout.presses(typing: string), string) { key(press.key, shift: press.shift) }
        }

        func key(_ code: UInt16, shift: Bool = false, option: Bool = false) {
            time += 0.1
            let outcome = session.keyDown(keyCode: code, modifiers: .init(shift: shift, option: option), now: time)
            if let status = feedback.receive(outcome, languages: ["en", "ru"], now: time) {
                statuses.append(status)
            }
            if let suggestion = outcome.suggestion { suggestions.append(suggestion) }
            if let full = outcome.edit {
                XCTAssertTrue(outcome.swallow)
                XCTAssertTrue(text.hasSuffix(full.original), "\(text) vs \(full.original)")
                let edit = outcome.keepsLayout ? full.changedSuffix : full
                edits.append(edit)
                guard text.hasSuffix(edit.original) else { return XCTFail("Invalid suffix") }
                text.removeLast(edit.deleteCount)
                text += edit.text
                if !outcome.keepsLayout { selections.append(edit.layout) }
            } else if !outcome.swallow {
                if code == SwitchSession.backspaceKey {
                    if !text.isEmpty { text.removeLast() }
                } else {
                    text += layouts[session.activeLayout].render([.init(key: code, shift: shift)])
                }
            }
        }
    }

    func testIslandShowsOnlyWhatChangedEvenWithAllOptionsOn() throws {
        for (active, keys, typed, actions, language) in [
            (0, 0, "ghbdtn ", TypeHelperOptions.layout, "RU" as String?),
            (1, 0, "hello ", .layout, "EN"),
            (1, 1, "Првет ", .typos, nil),
            (0, 0, "teh ", .typos, nil),
            (1, 1, "вродебесполезен ", .typos, nil),
            (1, 1, "ответ ?", .punctuation, nil),
            (0, 0, "Switcher !", .punctuation, nil),
            (1, 1, "привет как ", .punctuation, nil),
            (0, 1, "првет ", [.layout, .typos], "RU"),
            (0, 1, "приветбкак ", [.layout, .punctuation], "RU"),
            (1, 1, "приветмир ", [.typos, .punctuation], nil),
            (1, 1, "привет чт ", [.typos, .punctuation], nil),
            (1, 1, "Првиет,как? ", [.typos, .punctuation], nil),
            (0, 1, "приветмир ", .all, "RU"),
        ] {
            let desk = Desk(active)
            try desk.type(typed, keys: keys)
            let badge = try XCTUnwrap(desk.statuses.last, typed)
            XCTAssertEqual(badge.action, .correction(actions), typed)
            XCTAssertEqual(badge.label, language, typed)
            XCTAssertTrue(badge.undoable, typed)
            XCTAssertEqual(badge.accessibilityLabel.contains("Layout"), language != nil, typed)
            XCTAssertEqual(badge.accessibilityLabel.contains("Typo"), actions.contains(.typos), typed)
            XCTAssertEqual(badge.accessibilityLabel.contains("Punctuation"), actions.contains(.punctuation), typed)
            desk.key(51)
            let undo = try XCTUnwrap(desk.statuses.last, typed)
            XCTAssertEqual(undo.action, .undo, typed)
            XCTAssertEqual(undo.label, language == nil ? nil : (active == 1 ? "RU" : "EN"), typed)
            XCTAssertFalse(undo.undoable, typed)
        }
    }

    func testNextKeyDropsOnlyTheHintAndLateKeysDoNotReviveTheIsland() throws {
        let desk = Desk(1)
        try desk.type("ответ ")
        XCTAssertTrue(desk.statuses.isEmpty)
        try desk.type("?")
        let mark = try XCTUnwrap(desk.statuses.last)
        try desk.type(" да ")
        let faded = try XCTUnwrap(desk.statuses.last)
        XCTAssertEqual(desk.statuses.count, 2)
        XCTAssertEqual(faded.action, .correction(.punctuation))
        XCTAssertNil(faded.label)
        XCTAssertFalse(faded.undoable)
        XCTAssertNotEqual(faded.token, mark.token)
        try desk.type("првет ")
        let last = try XCTUnwrap(desk.statuses.last)
        XCTAssertEqual(last.action, .correction(.typos))
        desk.time += SwitchSession.undoWindow
        try desk.type("мир")
        XCTAssertEqual(desk.statuses.last, last)
        desk.key(49)
        XCTAssertEqual(desk.statuses.last?.action, .correction(.punctuation))
        XCTAssertEqual(desk.text, "ответ? да привет, мир ")
    }

    func testManualFlipAndPunctuationImmediatelyAfterSwitchHaveDifferentIndicators() throws {
        let desk = Desk(0)
        try desk.type("ghbdtn ")
        XCTAssertEqual(desk.statuses.last?.label, "RU")
        try desk.type("?")
        XCTAssertEqual(desk.statuses.last?.action, .correction(.punctuation))
        XCTAssertNil(desk.statuses.last?.label)
        XCTAssertEqual(desk.text, "привет?")
        desk.key(51)
        XCTAssertEqual(desk.text, "привет ?")
        XCTAssertNil(desk.statuses.last?.label)
        let manual = Desk(0)
        try manual.type("ghbdtn")
        manual.key(6, option: true)
        XCTAssertEqual(manual.statuses, [.init(label: "RU", undoable: false, token: 1)])
    }

    func testLayoutKeepsMarksAndRecognizesShortAnswersWithoutWritingHelp() throws {
        for (keys, result) in [
            ("ghbdtn...", "привет..."), ("Ghbdtn?!", "Привет?!"), ("\"ghbdtn\"", "\"привет\""),
            ("@ghbdtn@", "\"привет\""), ("@ghbdtn", "\"привет"),
            ("rfr,", "как,"), ("ytn...", "нет..."), ("lf?", "да?"), ("[kt,", "хлеб"),
            ("[kt,...", "хлеб..."), ("k.,k.", "люблю"), ("levf.", "думаю"), ("vj;tn", "может"),
        ] {
            let desk = Desk(0)
            desk.session.writing = nil
            try desk.type(keys + " ")
            XCTAssertEqual(desk.text, result + " ", keys)
            XCTAssertEqual(desk.selections, [1], keys)
            desk.key(51)
            XCTAssertEqual(desk.text, keys + " ", keys)
        }
    }

    func testInitialismsAndWeakLatinGuesses() throws {
        for acronym in ["vps", "VPS", "rnd", "rdp", "ssh"] {
            let desk = Desk(1)
            try desk.type(acronym + " ", keys: 0)
            XCTAssertEqual(desk.text, acronym + " ")
            XCTAssertEqual(desk.selections, [0])
        }
        let desk = Desk(1)
        try desk.type("впн ")
        try desk.type("test ", keys: 0)
        XCTAssertEqual(desk.text, "впн test ")
        desk.key(51)
        XCTAssertEqual(desk.text, "впн еуые ")
    }

    func testTyposAndMarksUseOneSpaceAndKeepCaseAndLayout() throws {
        for (active, typed, expected) in [
            (1, "Првиет", "Привет"), (1, "спсибо", "спасибо"), (1, "пожалуста!", "пожалуйста!"),
            (1, "слушайно", "случайно"), (1, "приветб", "привет,"), (1, "приветю", "привет."),
            (1, "историию", "историю"), (1, "приветююю", "привет..."), (1, "спасбо", "спасибо"),
            (1, "приветбкак", "привет, как"), (1, "Првиет,как?", "Привет, как?"),
            (0, "Teh", "The"), (0, "wrold!", "world!"), (0, "thier", "their"), (0, "keeys", "keys"),
            (0, "helllo,world!", "hello, world!"), (0, "betwween", "between"),
            (0, "jsut", "just"), (0, "Waht?", "What?"), (0, "dont", "don't"),
            (1, "незнаю", "не знаю"), (1, "Вообщем", "В общем"), (1, "чтото", "что-то"),
            (1, "лкчше", "лучше"), (1, "длаю", "делаю"), (1, "деьн", "день"),
            (1, "мнея", "меня"), (1, "дкнь", "день"), (1, "дрвг", "друг"),
        ] {
            let desk = Desk(active)
            try desk.type(typed)
            XCTAssertEqual(desk.text, typed)
            desk.key(49)
            XCTAssertEqual(desk.text, expected + " ", typed)
            XCTAssertEqual(desk.edits.count, 1, typed)
            desk.key(51)
            XCTAssertEqual(desk.text, typed + " ", typed)
            XCTAssertEqual(desk.selections, [])
            XCTAssertEqual(desk.session.activeLayout, active)
        }
    }

    func testRussianInflectionsAndKeyboardSlipsUseOneEditInEitherLayout() throws {
        for (typed, expected) in [
            ("Обаснованная", "Обоснованная"), ("присина", "причина"),
            ("исправлеяет", "исправляет"), ("опечтака", "опечатка"),
            ("непредвиденая", "непредвиденная"), ("одновремено", "одновременно"),
            ("лкчше", "лучше"), ("незнаю", "не знаю"), ("чтото", "что-то"),
            ("програма", "программа"), ("интерсная", "интересная"),
            ("берёзавый", "берёзовый"), ("провирка", "проверка"),
            ("правельную", "правильную"), ("неправельная", "неправильная")
        ] {
            for active in [0, 1] {
                let desk = Desk(active, punctuation: false)
                try desk.type(typed, keys: 1)
                let original = desk.text
                XCTAssertTrue(desk.edits.isEmpty)
                desk.key(49)
                XCTAssertEqual(desk.text, expected + " ", typed)
                XCTAssertEqual(desk.statuses.last?.action, .correction(active == 0 ? [.layout, .typos] : .typos), typed)
                XCTAssertEqual(desk.edits.count, 1, typed)
                desk.key(51)
                XCTAssertEqual(desk.text, original + " ", typed)
                XCTAssertEqual(desk.selections, active == 0 ? [1, 0] : [], typed)
            }
        }
    }

    func testRussianCorrectionsRespectOptionsExceptionsAndRejection() throws {
        for active in [0, 1] {
            let desk = Desk(active)
            try desk.type("обаснованная присина ", keys: 1)
            XCTAssertEqual(desk.text, "обоснованная причина ")
            desk.key(51)
            XCTAssertEqual(desk.text, "обоснованная присина ")
            try desk.type("присина ")
            XCTAssertEqual(desk.text, "обоснованная присина присина ")
        }
        let off = Desk(1, typos: false)
        try off.type("Обаснованная присина исправлеяет ?")
        XCTAssertEqual(off.text, "Обаснованная присина исправлеяет?")
        let excluded = Desk(1)
        excluded.session.exceptions = ["обаснованная", "исправлеяет"]
        try excluded.type("Обаснованная присина исправлеяет ")
        XCTAssertEqual(excluded.text, "Обаснованная причина исправлеяет ")
    }

    func testTypoAndCommaBetweenWordsRespectIndependentOptions() throws {
        for (typos, punctuation, expected, changes) in [
            (true, true, "Обоснованная, причина?", TypeHelperOptions([.typos, .punctuation])),
            (true, false, "Обоснованная,причина?", .typos),
            (false, true, "Обаснованная,присина?", []),
            (false, false, "Обаснованная,присина?", [])
        ] {
            let desk = Desk(1, typos: typos, punctuation: punctuation)
            let typed = "Обаснованная,присина? "
            try desk.type(typed)
            XCTAssertEqual(desk.text, expected + " ")
            if changes.isEmpty {
                XCTAssertTrue(desk.edits.isEmpty)
            } else {
                XCTAssertEqual(desk.statuses.last?.action, .correction(changes))
                desk.key(51)
                XCTAssertEqual(desk.text, typed)
            }
        }
        let punct = Desk(1, typos: false)
        try punct.type("исправляет,спасибо ")
        XCTAssertEqual(punct.text, "исправляет, спасибо ")
        XCTAssertEqual(punct.statuses.last?.action, .correction(.punctuation))
    }

    func testPreserveValidInflectionsNamesChatAndAmbiguousEdits() throws {
        for word in ["стихию", "фондю", "самою", "отрыт", "невесомостью", "берёзы", "березы",
                     "чет", "разрулил", "разрулить", "зазияла", "плоскостопых", "постите", "хотишь",
                     "нравится", "нравиться", "учится", "учиться", "видиться", "определяеться",
                     "очееень", "исправлят", "исправляте", "подреддит", "одеялко", "психологиня", "собралися",
                     "Дургу", "Кармапы", "Громеки", "Бьельке", "Шэратон", "Истрии"] {
            let desk = Desk(1)
            try desk.type(word + " ")
            XCTAssertEqual(desk.text, word + " ", word)
            XCTAssertTrue(desk.edits.isEmpty, word)
        }
    }

    func testRussianSpellingPatternsAndCommonNameRemainUndoable() throws {
        for (input, expected) in [
            ("Алекснадр", "Александр"), ("сдесь", "здесь"), ("зделать", "сделать"),
            ("хочеться", "хочется"), ("знаеш", "знаешь"), ("возьмёш", "возьмёшь"), ("нашол", "нашёл"),
            ("Определяешся", "Определяешься"), ("вобщем", "в общем"), ("стобой", "с тобой")
        ] {
            let desk = Desk(1)
            try desk.type(input + " ")
            XCTAssertEqual(desk.text, expected + " ", input)
            desk.key(51)
            XCTAssertEqual(desk.text, input + " ", input)
        }
    }

    func testPhrasesAndOneStepUndoOfOnlyTheLastBoundary() throws {
        for (active, input, result, undone) in [
            (1, "Привет как", "Привет, как", "Привет как"),
            (1, "Я думаю что", "Я думаю, что", "Я думаю что"),
            (1, "Я хотел бы чтобы", "Я хотел бы, чтобы", "Я хотел бы чтобы"),
            (1, "привет ,как", "привет, как", "привет ,как"),
            (1, "Скажи пожалуста как", "Скажи, пожалуйста, как", "Скажи, пожалуйста как"),
            (0, "Hi how", "Hi, how", "Hi how"),
            (0, "evry day", "every day", "evry day"), (0, "Evry good", "Very good", "Evry good"),
        ] {
            let desk = Desk(active)
            try desk.type(input + " ")
            XCTAssertEqual(desk.text, result + " ")
            desk.key(51)
            XCTAssertEqual(desk.text, undone + " ")
            XCTAssertEqual(desk.selections, [])
        }
    }

    func testMarkRemovesOnlyTheSpaceImmediatelyAndUndoKeepsTheMark() throws {
        for (lang, word, marks) in [(0, "Switcher", "?!"), (1, "ответ", "?!"), (0, "Whytap", "?")] {
            for mark in marks {
                let desk = Desk(lang, typos: false)
                try desk.type(word + " ")
                try desk.type(String(mark))
                XCTAssertEqual(desk.text, word + String(mark))
                XCTAssertEqual(desk.edits.last?.original, " ")
                XCTAssertEqual(desk.edits.last?.text, String(mark))
                XCTAssertTrue(desk.session.canTakeBack)
                desk.key(51)
                XCTAssertEqual(desk.text, word + " " + String(mark))
                XCTAssertFalse(desk.session.canTakeBack)
                XCTAssertTrue(desk.selections.isEmpty)
                XCTAssertTrue(desk.suggestions.isEmpty)
            }
        }
    }

    func testAmbiguousMarksWaitForABoundaryAndPreserveFacesAndFiles() throws {
        for text in ["great :)", "great :D", "hello :-)", "yes ;)", "yes ;-)", "sad :(",
                     "the .env file", "my .gitignore", "the .env.local file", "the .config/dir",
                     "hello :smile:", "he outruns everyone"] {
            let desk = Desk(0)
            try desk.type(text + " ")
            XCTAssertEqual(desk.text, text + " ", text)
            XCTAssertTrue(desk.edits.isEmpty, text)
        }
        for (layout, word, mark) in [(0, "Switcher", "."), (1, "ответ", "."), (0, "hello", ":"),
                                     (0, "great", ";"), (0, "wait", "..."), (0, "Switcher", ","), (1, "ответ", ",")] {
            let desk = Desk(layout, typos: false)
            let original = word + " " + mark
            try desk.type(original)
            XCTAssertEqual(desk.text, original)
            XCTAssertTrue(desk.edits.isEmpty)
            desk.key(49)
            XCTAssertEqual(desk.text, word + mark + " ")
            XCTAssertEqual(desk.statuses.last?.action, .correction(.punctuation))
            desk.key(51)
            XCTAssertEqual(desk.text, original + " ")
            XCTAssertTrue(desk.selections.isEmpty)
        }
    }

    func testHyphenOnlyRetractsOurOwnCommaAfterAnObjectVerb() throws {
        let desk = Desk(1)
        try desk.type("он сказал что то странное ")
        XCTAssertEqual(desk.text, "он сказал что-то странное ")
        XCTAssertEqual(desk.statuses.last?.action, .correction([.typos, .punctuation]))
        desk.key(51)
        XCTAssertEqual(desk.text, "он сказал, что то странное ")
        for (typed, result) in [
            ("он сказал, что то странное", "он сказал, что-то странное"),
            ("он сказал чтото странное", "он сказал что-то странное"),
            ("он сказал чтонибудь", "он сказал что-нибудь"),
            ("она сказала чтолибо", "она сказала что-либо"),
            ("она сказала что то новое", "она сказала что-то новое"),
            ("он сказал что то, что", "он сказал, что то, что"),
            ("привет что то случилось?", "привет, что-то случилось?"),
            ("я думаю что то пошло", "я думаю, что-то пошло"),
        ] {
            let example = Desk(1)
            try example.type(typed + " ")
            XCTAssertEqual(example.text, result + " ", typed)
        }
    }

    func testMarkBeforeReturnAfterLayoutOrTypoAndRepeatedMarks() throws {
        let changed = Desk(0)
        try changed.type("ghbdtn ")
        try changed.type("?")
        XCTAssertEqual(changed.text, "привет?")
        XCTAssertEqual(changed.selections, [1])
        changed.key(36)
        XCTAssertEqual(changed.text, "привет?")
        XCTAssertFalse(changed.session.canTakeBack)
        for (typed, result) in [("hello ?!", "hello?!"), ("teh ... ", "the... "),
                                ("hello , world", "hello, world"), ("hello ,world ", "hello, world "),
                                ("hello ! ", "hello! ")] {
            let desk = Desk(0)
            try desk.type(typed)
            XCTAssertEqual(desk.text, result, typed)
            XCTAssertTrue(desk.selections.isEmpty)
        }
        let ended = Desk(1)
        try ended.type("спасибо ! ")
        XCTAssertEqual(ended.text, "спасибо! ")
        ended.key(51)
        XCTAssertEqual(ended.text, "спасибо!")
    }

    func testMarksNeedAnObservedSpaceAndTheSameUninterruptedField() throws {
        let disabled = Desk(0, punctuation: false)
        try disabled.type("Switcher ?")
        XCTAssertEqual(disabled.text, "Switcher ?")
        for action in 0...6 {
            let desk = Desk(0)
            try desk.type("hello ")
            switch action {
            case 0: desk.session.forget()
            case 1: desk.key(36)
            case 2: desk.key(49)
            case 3: desk.key(51)
            case 4: desk.session.writing?.typos = false
            case 5: desk.key(123)
            default: desk.session.systemLayoutChanged(to: 1)
            }
            try desk.type("?")
            XCTAssertTrue(desk.edits.isEmpty, "\(action)")
        }
        let unknown = Desk(0)
        try unknown.type(" ?")
        XCTAssertTrue(unknown.edits.isEmpty)
    }

    func testLetterOnACommaKeyCanStillStartTheNextRussianWord() throws {
        let desk = Desk(0)
        try desk.type("test ,eltn ")
        XCTAssertEqual(desk.text, "test будет ")
        XCTAssertEqual(desk.selections, [1])
        desk.key(51)
        XCTAssertEqual(desk.text, "test ,eltn ")
    }

    func testDelayedLayoutOnCommaAndPeriodKeysKeepsOriginalSpaceOnUndo() throws {
        for (typed, expected) in [("test ,s gjcvjnhtk", "test бы посмотрел"), ("test .u hjccbb", "test юг россии"),
                                  ("' njve", "этому")] {
            let desk = Desk(0)
            try desk.type(typed + " ")
            XCTAssertEqual(desk.text, expected + " ", typed)
            desk.key(51)
            if desk.session.canTakeBack { desk.key(51) }
            XCTAssertEqual(desk.text, typed + " ", typed)
        }
    }

    func testCommaSpacingAllowsNamesAndSingleLetterWordsAndUndoesExactly() throws {
        for (layout, typed, expected) in [
            (0, "hello ,world", "hello, world"), (0, "Hello ,Whytap", "Hello, Whytap"),
            (1, "Привет ,Максим", "Привет, Максим"), (1, "Привет ,Вайтап", "Привет, Вайтап"),
            (1, "привет,я", "привет, я"), (1, "а,понял", "а, понял"), (1, "хорошо,а", "хорошо, а"),
            (0, "hello,I", "hello, I")
        ] {
            let desk = Desk(layout)
            try desk.type(typed + " ")
            XCTAssertEqual(desk.text, expected + " ", typed)
            XCTAssertEqual(desk.edits.count, 1)
            desk.key(51)
            XCTAssertEqual(desk.text, typed + " ", typed)
        }
    }

    func testSpellingAndCyrillicPunctuationCanBeFixedAtOnce() throws {
        for (typed, result) in [("прветбкак", "привет, как"), ("скажибпожалуста", "скажи, пожалуйста"),
                                ("прветб", "привет,"), ("пожалустаб", "пожалуйста,"), ("прветю", "привет.")] {
            let desk = Desk(1)
            try desk.type(typed + " ")
            XCTAssertEqual(desk.text, result + " ", typed)
            XCTAssertEqual(desk.statuses.last?.action, .correction([.typos, .punctuation]), typed)
            desk.key(51)
            XCTAssertEqual(desk.text, typed + " ", typed)
        }
        for typed in ["ghbdtn^rfr", "ghbdtn,rfr"] {
            let desk = Desk(1)
            desk.session.systemLayoutChanged(to: 0)
            try desk.type(typed + " ")
            XCTAssertEqual(desk.text, "привет, как ", typed)
            XCTAssertEqual(desk.statuses.last?.action, .correction([.layout, .punctuation]))
            desk.key(51)
            XCTAssertEqual(desk.text, typed + " ", typed)
        }
    }

    func testRussianInflectionKeepsItsFinalLetterAfterAnInteriorSlip() throws {
        for (typed, fixed) in [("стптью", "статью"), ("дуерью", "дверью")] {
            for active in [0, 1] {
                for punctuation in [true, false] {
                    let desk = Desk(active, punctuation: punctuation)
                    try desk.type(typed, keys: 1)
                    let original = desk.text
                    desk.key(49)
                    XCTAssertEqual(desk.text, fixed + " ", typed)
                    XCTAssertEqual(desk.statuses.last?.action,
                                   .correction(active == 1 ? .typos : [.layout, .typos]), typed)
                    desk.key(51)
                    XCTAssertEqual(desk.text, original + " ", typed)
                    XCTAssertEqual(desk.session.activeLayout, active)
                }
            }
        }
        // Replacing «скмью» with «семь.» would discard an ambiguous
        // ending («семью» or «скамью»). A Latin guess is no better.
        for typed in ["скмью", "сеаью", "дчерью", "тайпы", "дверью", "статью"] {
            let desk = Desk(1)
            try desk.type(typed + " ")
            XCTAssertEqual(desk.text, typed + " ", typed)
            XCTAssertTrue(desk.edits.isEmpty, typed)
            XCTAssertTrue(desk.selections.isEmpty, typed)
        }
        for typed in ["crvm.", "wtim.", "wtom."] {
            let desk = Desk(0)
            try desk.type(typed + " ")
            XCTAssertEqual(desk.text, typed + " ", typed)
            XCTAssertTrue(desk.edits.isEmpty, typed)
        }
    }

    func testDraggedWordSuggestionExcludesTheAutomaticComma() throws {
        let desk = Desk(1)
        for _ in 0..<2 {
            desk.session.forget()
            desk.text = ""
            try desk.type("ок рш рщц ")
            XCTAssertEqual(desk.text, "ок hi, how ")
            desk.key(51)
            XCTAssertEqual(desk.text, "ок рш how ")
            desk.key(51)
            XCTAssertEqual(desk.text, "ок рш рщц ")
        }
        XCTAssertTrue(desk.suggestions.contains(.init(typed: "рш", converted: "hi")))
        XCTAssertFalse(desk.suggestions.contains(.init(typed: "рш", converted: "hi,")))
    }

    func testHyphenatedParticlesPrecedeMissingSpaces() throws {
        for particle in ["что-нибудь", "как-нибудь", "где-нибудь", "когда-нибудь", "куда-нибудь", "какой-нибудь",
                         "какая-нибудь", "какие-нибудь", "кого-нибудь", "кому-нибудь", "что-либо", "как-либо",
                         "где-либо", "какой-либо", "кое-что", "кое-как", "почему-то", "кто-то", "где-то", "откуда-то"] {
            let typed = particle.replacingOccurrences(of: "-", with: "")
            let desk = Desk(1, punctuation: false)
            try desk.type(typed + " ")
            XCTAssertEqual(desk.text, particle + " ", typed)
            desk.key(51)
            XCTAssertEqual(desk.text, typed + " ", typed)
        }
        for token in ["либо", "будто", "зато", "чтобы", "что-либо", "кое с кем", "кое о чём"] {
            let desk = Desk(1)
            try desk.type(token + " ")
            XCTAssertEqual(desk.text, token + " ", token)
        }
    }

    func testCommonSpellingAndShiftSlipsKeepCaseAndOnlyFixClearWords() throws {
        for (layout, typed, expected) in [
            (0, "HEllo", "Hello"), (0, "THanks", "Thanks"), (0, "seperate", "separate"),
            (0, "untill", "until"), (0, "occured", "occurred"), (0, "enviroment", "environment"),
            (0, "realy", "really"), (1, "ПРивет", "Привет"), (1, "СПасибо", "Спасибо"), (1, "ЧТо", "Что"),
            (1, "немогу", "не могу"), (1, "нехочу", "не хочу"), (1, "небуду", "не буду"), (1, "ненадо", "не надо"),
            (1, "ушол", "ушёл"), (1, "идеш", "идешь"), (1, "ждеш", "ждешь"), (1, "спиш", "спишь"),
            (1, "вижение", "движение")
        ] {
            let desk = Desk(layout)
            try desk.type(typed + " ")
            XCTAssertEqual(desk.text, expected + " ", typed)
            desk.key(51)
            XCTAssertEqual(desk.text, typed + " ", typed)
        }
        for (layout, typed, expected) in [(0, "yuo", "you"), (1, "кка", "как"), (1, "ПРивет", "Привет")] {
            let desk = Desk(1 - layout)
            try desk.type(typed + " ", keys: layout)
            XCTAssertEqual(desk.text, expected + " ", typed)
        }
    }

    func testFirstSpaceCanCorrectLayoutAndSpellingTogetherAfterSwitchingByHand() throws {
        for (target, typo, result) in [
            (1, "првет", "привет"), (1, "Привт", "Привет"), (1, "првиет", "привет"),
            (1, "приевт", "привет"), (1, "спасбо", "спасибо"), (1, "пожалуста", "пожалуйста"),
            (1, "опечтка!", "опечатка!"), (1, "пршу", "прошу"), (0, "wrold", "world"),
        ] {
            let desk = Desk(target)
            desk.session.systemLayoutChanged(to: 1 - target)
            try desk.type(typo, keys: target)
            let original = desk.text
            XCTAssertTrue(desk.edits.isEmpty)
            desk.key(49)
            XCTAssertEqual(desk.text, result + " ", typo)
            XCTAssertEqual(desk.selections, [target], typo)
            XCTAssertEqual(desk.edits.count, 1)
            desk.key(51)
            XCTAssertEqual(desk.text, original + " ", typo)
            XCTAssertEqual(desk.selections, [target, 1 - target], typo)
        }
    }

    func testCorrectedLayoutEvidenceRequiresBothOptionsAndRespectsExceptions() throws {
        for (automatic, typos) in [(true, false), (false, true), (false, false)] {
            let desk = Desk(1, typos: typos)
            desk.session.automaticLayout = automatic
            desk.session.systemLayoutChanged(to: 0)
            try desk.type("ghdtn ")
            XCTAssertEqual(desk.text, "ghdtn ")
            XCTAssertTrue(desk.selections.isEmpty)
        }
        for word in ["ghdtn", "првет"] {
            let desk = Desk(1)
            desk.session.exceptions = [word]
            desk.session.systemLayoutChanged(to: 0)
            try desk.type("ghdtn ")
            XCTAssertEqual(desk.text, "ghdtn ")
        }
    }

    func testManualSwitchLeavesConfirmedFirstKeysAloneEvenOnUndo() throws {
        let desk = Desk(0)
        try desk.type("x")
        desk.session.syncSystemLayout(0)
        desk.session.systemLayoutChanged(to: 1)
        try desk.type("привт ")
        XCTAssertEqual(desk.text, "xпривет ")
        desk.key(51)
        XCTAssertEqual(desk.text, "xпривт ")
    }

    func testOnlyLayoutModifiersProtectFirstKeysBeforeTheFirstPoll() throws {
        for code in [kVK_Function, kVK_CapsLock, kVK_Shift, kVK_Option, kVK_Command, kVK_Control] {
            let event = try XCTUnwrap(CGEvent(source: nil))
            event.type = .flagsChanged
            event.setIntegerValueField(.keyboardEventKeycode, value: Int64(code))
            let manual = code == kVK_Function || code == kVK_CapsLock
            XCTAssertEqual(SwitchKeyTap.canSwitchLayout(event), manual)
            event.setIntegerValueField(.eventSourceUserData, value: SpaceHoldMonitor.syntheticEventTag)
            XCTAssertFalse(SwitchKeyTap.canSwitchLayout(event))
        }
        let desk = Desk(0)
        try desk.type("x")
        desk.session.preserveTypedPrefixOnLayoutChange()
        desk.session.systemLayoutChanged(to: 1)
        try desk.type("привт ")
        XCTAssertEqual(desk.text, "xпривет ")
        desk.key(51)
        XCTAssertEqual(desk.text, "xпривт ")
    }

    func testModifierAloneNeverDiscardsAWordOrUndo() throws {
        let desk = Desk(0)
        try desk.type("gh")
        desk.session.preserveTypedPrefixOnLayoutChange()
        try desk.type("bdtn ")
        XCTAssertEqual(desk.text, "привет ")
        desk.session.preserveTypedPrefixOnLayoutChange()
        desk.key(51)
        XCTAssertEqual(desk.text, "ghbdtn ")
    }

    func testTypoInOtherLayoutKeepsTheTypedMarkOrRealFinalLetter() throws {
        for (keys, result) in [
            ("ghdtn.", "привет."), ("ghbdn...", "привет..."), ("ghdtn?", "привет?"),
            ("ghbdn,", "привет,"), ("k.,k.", "люблю"), ("[kt,", "хлеб"),
            ("k.,k.?", "люблю?"), ("cggjcj,", "способ"),
            ("dhjlt,tcgjktpty.", "вроде бесполезен."),
        ] {
            let desk = Desk(1)
            desk.session.systemLayoutChanged(to: 0)
            try desk.type(keys + " ")
            XCTAssertEqual(desk.text, result + " ", keys)
            desk.key(51)
            XCTAssertEqual(desk.text, keys + " ", keys)
        }
    }

    func testFirstWordAndDelayedContextBothHonorTheWritingOptions() throws {
        for (typos, punctuation, result) in [
            (true, true, "привет, что делаешь "), (false, true, "првет чт делаешь "),
            (true, false, "привет что делаешь "), (false, false, "првет чт делаешь "),
        ] {
            let desk = Desk(1, typos: typos, punctuation: punctuation)
            desk.session.systemLayoutChanged(to: 0)
            try desk.type("првет ", keys: 1)
            XCTAssertEqual(desk.text, typos ? "привет " : "ghdtn ")
            try desk.type("чт делаешь ", keys: 1)
            XCTAssertEqual(desk.text, result)
            XCTAssertEqual(desk.selections, [1])
        }
        let undo = Desk(1)
        undo.session.systemLayoutChanged(to: 0)
        try undo.type("чт ", keys: 1)
        XCTAssertTrue(undo.edits.isEmpty)
        try undo.type("делаешь", keys: 1)
        let actualKeys = undo.text
        undo.key(49)
        XCTAssertEqual(undo.text, "что делаешь ")
        XCTAssertEqual(undo.statuses.last?.action, .correction([.layout, .typos]))
        undo.key(51)
        XCTAssertEqual(undo.text, "xn делаешь ")
        XCTAssertEqual(undo.statuses.last?.action, .undoEarlier)
        XCTAssertNil(undo.statuses.last?.label)
        XCTAssertEqual(undo.statuses.last?.undoable, true)
        undo.key(51)
        XCTAssertEqual(undo.text, actualKeys + " ")
        XCTAssertEqual(undo.statuses.last?.action, .undo)
        XCTAssertEqual(undo.statuses.last?.label, "EN")
        XCTAssertEqual(undo.selections, [1, 1, 0])
    }

    func testQuestionCorrectionsWorkInPlaceAndAfterSwitchingFromEnglish() throws {
        for layout in [0, 1] {
            for (typos, punctuation, expected) in [
                (true, true, "что ты думаешь по этому поводу как дела, а? "),
                (true, false, "что ты думаешь по этому поводу как дела а? "),
                (false, true, "что ты дмаешь по э тому воводу кк дела, а? "),
                (false, false, "что ты дмаешь по э тому воводу кк дела а? "),
            ] {
                let desk = Desk(layout, typos: typos, punctuation: punctuation)
                try desk.type("что ты дмаешь по э тому воводу кк дела а? ", keys: 1)
                XCTAssertEqual(desk.text, expected)
                XCTAssertEqual(desk.selections, layout == 0 ? [1] : [])
                let changes = desk.statuses.filter(\.undoable)
                XCTAssertEqual(changes.filter { $0.action == .correction(.typos) }.count, typos ? 4 : 0)
                XCTAssertEqual(changes.filter { $0.action == .correction(.punctuation) }.count, punctuation ? 1 : 0)
            }
        }
    }

    func testContextRepairsKeepCaseAndUndoExactlyOneBoundary() throws {
        for (input, output) in [
            ("Дмаешь?", "Думаешь?"), ("чт дмаешь?", "что думаешь?"),
            ("Кк дела?", "Как дела?"), ("кк работает", "как работает"),
            ("э тому", "этому"), ("Э тот", "Этот"), ("э том", "этом"),
            ("такому воводу", "такому поводу"), ("по воводу", "по поводу"),
            ("Что то пошло", "Что-то пошло"), ("что то вообще", "что-то вообще"),
            ("что то случилось?", "что-то случилось?"), ("чотбы", "чтобы"), ("нарвится", "нравится")
        ] {
            let desk = Desk(1, punctuation: false)
            try desk.type(input + " ")
            XCTAssertEqual(desk.text, output + " ", input)
            XCTAssertEqual(desk.edits.count, 1, input)
            XCTAssertEqual(desk.statuses.last?.action, .correction(.typos), input)
            desk.key(51)
            XCTAssertEqual(desk.text, input + " ", input)
            XCTAssertTrue(desk.selections.isEmpty)
            try desk.type(input + " ")
            XCTAssertEqual(desk.text, input + " " + input + " ", input)
        }
    }

    func testDictionaryRepairsPreserveCaseAndUndoOnlyTheLastWord() throws {
        for (layout, prefix, typed, expected) in [
            (1, "вообще ", "ткие", "такие"), (1, "такие ", "алгоритмя", "алгоритмы"),
            (1, "именно ", "исправленич", "исправления"), (1, "в ", "огента", "агента"),
            (1, "мне ", "нжно", "нужно"), (1, "", "ихсодя", "исходя"),
            (0, "I ", "thnk", "think"), (0, "good ", "mornign", "morning"),
            (0, "you ", "doign?", "doing?"), (0, "are ", "yoi", "you"),
            (0, "the ", "mesage", "message"), (0, "a ", "problen", "problem"),
            (0, "", "Differnet", "Different")
        ] {
            let desk = Desk(layout, punctuation: false)
            try desk.type(prefix + typed + " ")
            XCTAssertEqual(desk.text, prefix + expected + " ", typed)
            XCTAssertEqual(desk.statuses.last?.action, .correction(.typos), typed)
            XCTAssertTrue(desk.selections.isEmpty, typed)
            desk.key(51)
            XCTAssertEqual(desk.text, prefix + typed + " ", typed)
        }
    }

    func testWordPairsUseOnlyTheCurrentFieldAndRespectExceptions() throws {
        let thank = Desk(0)
        try thank.type("thnk ")
        XCTAssertEqual(thank.text, "thnk ")
        try thank.type("you ")
        XCTAssertEqual(thank.text, "thank you ")
        thank.key(51)
        XCTAssertEqual(thank.text, "thnk you ")
        let reset = Desk(0)
        try reset.type("I ")
        reset.session.forget()
        try reset.type("thnk ")
        XCTAssertEqual(reset.text, "I thnk ")
        for (layout, input) in [(1, "встрот нудно в"), (1, "именно исправленич"),
                                (0, "thnk you"), (0, "I thnk")] {
            let disabled = Desk(layout, typos: false)
            try disabled.type(input + " ")
            XCTAssertEqual(disabled.text, input + " ")
            let protected = Desk(layout)
            protected.session.exceptions = Set(input.lowercased().split(separator: " ").map(String.init))
            try protected.type(input + " ")
            XCTAssertEqual(protected.text, input + " ")
        }
    }

    func testWaitForTheNextWordAndUndoExactlyThatBoundary() throws {
        for (layout, fragment, next, expected) in [
            (0, "I ned", "to", "I need to"), (0, "we nee", "to", "we need to"),
            (0, "how ar", "you", "how are you"), (0, "read th", "book", "read the book"),
            (1, "я теб", "люблю", "я тебя люблю"), (1, "я очен", "рад", "я очень рад"),
            (1, "как тои", "дела", "как твои дела"),
            (1, "как идту", "дела", "как идут дела"),
            (0, "please review ghis", "change", "please review this change"),
            (0, "this is thi", "way", "this is the way"),
            (0, "I need thi", "money", "I need the money"),
            (0, "I need thi", "one", "I need this one"),
            (0, "thank you for thi", "help", "thank you for the help"),
            (0, "is thi", "true", "is this true")
        ] {
            let desk = Desk(layout, punctuation: false)
            try desk.type(fragment + " ")
            XCTAssertEqual(desk.text, fragment + " ", fragment)
            try desk.type(next + " ")
            XCTAssertEqual(desk.text, expected + " ", fragment)
            XCTAssertEqual(desk.statuses.last?.action, .correction(.typos), fragment)
            XCTAssertEqual(desk.edits.count, 1)
            XCTAssertTrue(desk.selections.isEmpty)
            desk.key(51)
            XCTAssertEqual(desk.text, fragment + " " + next + " ", fragment)
        }
    }

    func testShortCompletionsContractionsAndPunctuationInContext() throws {
        for (layout, input, expected) in [
            (1, "спаибо теб", "спасибо тебе"), (1, "как эт работает", "как это работает"),
            (1, "сколко это стот", "сколько это стоит"), (1, "ривет как дла", "привет, как дела"),
            (1, "первый рза", "первый раз"), (1, "хорошего днч", "хорошего дня"),
            (1, "все хоршо", "все хорошо"), (1, "всё хоршо", "всё хорошо"),
            (0, "I cnat beleive it", "I can't believe it"), (0, "it doens't work", "it doesn't work"),
            (0, "it dosn't work", "it doesn't work"), (0, "I anm happy", "I am happy"),
            (0, "thank yu", "thank you"), (0, "thanks fo your help", "thanks for your help"),
            (0, "what is ths?", "what is this?"), (0, "is ths true", "is this true"),
            (0, "how was ths possible?", "how was this possible?"), (0, "this is ths way", "this is the way"),
            (0, "I realy like ths.", "I really like this."), (0, "I like ths book", "I like this book")
        ] {
            let desk = Desk(layout)
            try desk.type(input + " ")
            XCTAssertEqual(desk.text, expected + " ", input)
            XCTAssertTrue(desk.selections.isEmpty, input)
        }
        for punctuation in [false, true] {
            let desk = Desk(1, punctuation: punctuation)
            try desk.type("ривет как ")
            XCTAssertEqual(desk.text, punctuation ? "привет, как " : "привет как ")
            XCTAssertEqual(desk.statuses.last?.action, .correction(punctuation ? [.typos, .punctuation] : .typos))
            desk.key(51)
            XCTAssertEqual(desk.text, "ривет как ")
        }
    }

    func testContextAfterChangingLayoutsAndWithOnlyTyposEnabled() throws {
        for (target, opening, fragment, expected) in [
            (1, "спасибо", "теб", "тебе"), (0, "thank", "yu", "you")
        ] {
            for switchFirst in [false, true] {
                let desk = Desk(switchFirst ? 1 - target : target, punctuation: false)
                desk.session.automaticLayout = switchFirst
                try desk.type(opening + " ", keys: target)
                XCTAssertEqual(desk.session.activeLayout, target, opening)
                try desk.type(fragment + " ", keys: target)
                XCTAssertEqual(desk.text, opening + " " + expected + " ")
                XCTAssertEqual(desk.statuses.last?.action, .correction(.typos))
                desk.key(51)
                XCTAssertEqual(desk.text, opening + " " + fragment + " ")
                XCTAssertEqual(desk.selections, switchFirst ? [target] : [])
            }
        }
    }

    func testPhraseContextRespectsCaseRealWordsSettingsAndFocus() throws {
        for (layout, input) in [
            (0, "thank Yu"), (0, "my name is Ned"), (0, "I Ned to"), (0, "I wrte code"),
            (0, "I can believe it"), (0, "I cant believe it"), (0, "how r u"),
            (0, "let's see"), (0, "it's a user's file"), (0, "read TH book"),
            (0, "see you on th st"), (0, "I like ths"), (0, "windows nt is old"),
            (1, "в чт встреча в пт"), (1, "хоткей скрейпить чиллить"), (1, "это н работает")
        ] {
            let desk = Desk(layout)
            try desk.type(input + " ")
            XCTAssertEqual(desk.text, input + " ", input)
        }
        for action in 0...7 {
            let desk = Desk(0, typos: action != 0)
            if action == 1 { desk.session.exceptions = ["ned"] }
            try desk.type("I ned ")
            switch action {
            case 2: desk.session.forget()
            case 3: desk.key(49)
            case 4: desk.session.writing?.typos = false
            case 5: desk.key(123)
            case 6:
                desk.session.systemLayoutChanged(to: 1)
                desk.session.systemLayoutChanged(to: 0)
            case 7: desk.session.exceptions = ["ned"]
            default: break
            }
            try desk.type("to ")
            XCTAssertTrue(desk.edits.isEmpty, "\(action)")
        }
    }

    func testPhraseAtSubmitKeepsTheRealReturnAndNoSpace() throws {
        for (layout, typed, expected) in [
            (0, "I ned to", "I need to"), (0, "I like ths", "I like this"),
            (0, "it doens't", "it doesn't"), (1, "как дла?", "как дела?"),
            (1, "спасибо теб", "спасибо тебе"), (1, "я теб люблю", "я тебя люблю"),
            (1, "давай обсдим", "давай обсудим"), (0, "I want to understagd", "I want to understand"),
            (0, "this is thi way", "this is the way"),
            (0, "I need thi", "I need this"), (0, "thank you for thi", "thank you for this")
        ] {
            for key in [SwitchSession.returnKey, SwitchSession.keypadEnter] {
                let desk = Desk(layout)
                try desk.type(typed)
                let outcome = desk.session.keyDown(keyCode: key, modifiers: .init(), now: desk.time)
                XCTAssertFalse(outcome.swallow)
                let edit = try XCTUnwrap(outcome.edit, typed)
                XCTAssertTrue(desk.text.hasSuffix(edit.original))
                XCTAssertEqual(String(desk.text.dropLast(edit.original.count)) + edit.text, expected, typed)
                XCTAssertEqual(outcome.action, .correction(.typos))
                XCTAssertFalse(edit.undoable)
                XCTAssertFalse(desk.session.canTakeBack)
            }
        }
    }

    func testAmbiguousAdverbNeedsBothAnIncompleteVerbAndTheNextWord() throws {
        let desk = Desk(1)
        try desk.type("встрот нудно ")
        XCTAssertEqual(desk.text, "встрот нудно ")
        try desk.type("в ")
        XCTAssertEqual(desk.text, "встроить нужно в ")
        desk.key(51)
        XCTAssertEqual(desk.text, "встрот нудно в ")
        for (layout, input, output) in [
            (1, "встрот нудно в огента", "встроить нужно в агента"),
            (1, "а как вообще ткие алгоритмя работают?", "а как вообще такие алгоритмы работают?"),
            (1, "именно исправленич работают так себе", "именно исправления работают так себе"),
            (0, "I thnk this is gret", "I think this is great"),
            (0, "could yuo hlp me", "could you help me")
        ] {
            let editor = Desk(layout)
            try editor.type(input + " ")
            XCTAssertEqual(editor.text, output + " ")
        }
        for (layout, input) in [
            (1, "нудно"), (1, "мне нудно в школе"), (1, "скучно и нудно"),
            (1, "говорить нудно в классе"), (1, "нудно в городе"), (1, "встрот нудно было"),
            (1, "встроит"), (1, "такие алгоритмы"), (1, "хоткей"), (1, "скрейпить"),
            (0, "Ned"), (0, "colour"), (0, "centre"), (0, "check the repo"),
            (0, "GitHub"), (0, "npm install react"), (0, "this works"), (0, "outruns")
        ] {
            let editor = Desk(layout)
            try editor.type(input + " ")
            XCTAssertEqual(editor.text, input + " ", input)
        }
    }

    func testNoGuessingBetweenInflectionsInitialsOrProtectedPairs() throws {
        for input in [
            "воводу", "по этому доводу", "по этому проводу", "по тому", "а том", "э Тому", "э  тому",
            "кк", "КК дела", "кк проекта", "кк  дела", "что то", "что то, что", "что то самое", "что то  вообще",
            "пункт а?", "сказла", "свего", "думла", "стрна", "арфистка", "вдеть", "железой", "покакать"
        ] {
            let desk = Desk(1)
            try desk.type(input + " ")
            XCTAssertEqual(desk.text, input + " ", input)
            XCTAssertTrue(desk.statuses.isEmpty, input)
        }
        for input in ["э тому", "кк дела", "что то вообще"] {
            for word in input.split(separator: " ") {
                let desk = Desk(1)
                desk.session.exceptions = [String(word)]
                try desk.type(input + " ")
                XCTAssertEqual(desk.text, input + " ", "\(word) in \(input)")
            }
        }
    }

    func testAmbiguousPairNeedsBothLayoutAndTypoEvidenceToBringTheFirstWordAlong() throws {
        for excepted in [[], ["кк"], ["rr"]] as [Set<String>] {
            let desk = Desk(0)
            desk.session.exceptions = excepted
            try desk.type("кк дела? ", keys: 1)
            XCTAssertEqual(desk.text, excepted.isEmpty ? "как дела? " : "rr дела? ")
            XCTAssertEqual(desk.statuses.last?.action, .correction(excepted.isEmpty ? [.layout, .typos] : .layout))
            desk.key(51)
            if excepted.isEmpty {
                XCTAssertEqual(desk.text, "rr дела? ")
                desk.key(51)
            }
            XCTAssertEqual(desk.text, "rr ltkf? ")
        }
        let layoutOnly = Desk(0, typos: false)
        try layoutOnly.type("кк дела ", keys: 1)
        XCTAssertEqual(layoutOnly.text, "rr дела ")
    }

    func testMissingSpaceIsASingleTypoWithPreciseUndo() throws {
        for (lang, original, expected) in [
            (1, "вродебесполезен", "вроде бесполезен"), (1, "Вродепомогает!", "Вроде помогает!"),
            (1, "оченьсложно", "очень сложно"), (1, "какдела", "как дела"),
            (1, "чтоделаешь?", "что делаешь?"), (1, "сегодняутром", "сегодня утром"),
            (1, "Япрошу", "Я прошу"), (1, "япишу", "я пишу"), (1, "неработает", "не работает"),
            (1, "сложносделать", "сложно сделать"), (1, "забылпробел", "забыл пробел"),
            (1, "мненравится", "мне нравится"), (1, "всемпривет", "всем привет"),
            (0, "goodmorning", "good morning"), (0, "veryhelpful", "very helpful"),
        ] {
            let desk = Desk(lang, punctuation: false)
            try desk.type(original)
            XCTAssertEqual(desk.text, original)
            desk.key(49)
            XCTAssertEqual(desk.text, expected + " ", original)
            XCTAssertEqual(desk.edits.count, 1)
            desk.key(51)
            XCTAssertEqual(desk.text, original + " ")
            XCTAssertTrue(desk.selections.isEmpty)
            try desk.type(original + " ")
            XCTAssertEqual(desk.text, original + " " + original + " ")
        }
    }

    func testMissingSpaceWithPunctuationAndOtherLayout() throws {
        let desk = Desk(1)
        try desk.type("а вродебесполезен ?")
        XCTAssertEqual(desk.text, "а вроде бесполезен?")
        desk.key(51)
        XCTAssertEqual(desk.text, "а вроде бесполезен ?")
        let changed = Desk(1)
        changed.session.systemLayoutChanged(to: 0)
        try changed.type("вродебесполезен", keys: 1)
        let original = changed.text
        changed.key(49)
        XCTAssertEqual(changed.text, "вроде бесполезен ")
        changed.key(51)
        XCTAssertEqual(changed.text, original + " ")
        XCTAssertEqual(changed.selections, [1, 0])
        let noTypos = Desk(1, typos: false)
        try noTypos.type("вродебесполезен ?")
        XCTAssertEqual(noTypos.text, "вродебесполезен?")
        let exception = Desk(1)
        exception.session.exceptions = ["вродебесполезен"]
        try exception.type("вродебесполезен ")
        XCTAssertEqual(exception.text, "вродебесполезен ")
    }

    func testKeepRealWordsCompoundsAndIdentifiersAfterManualSwitch() throws {
        for (target, words) in [
            (0, "hello what something Whytap whytap GitHub OpenAI MacBook ReactNative someFile https://veryhelpful.com"),
            (0, "Lovegood Allgame quickstart thisIsFine numberseven whytap.com supercomputer"),
            (0, "thereabout linesperson forbad"),
            (1, "привет сначала чтобы потому тоже машина правописание совершенно фотография радиоприёмник"),
            (1, "несмотря многонациональная видеожурнал полседьмого словообразование самоуправление"),
            (1, "делопроизводство словосочетании оооочень лиизы"),
            (1, "Язону неплохо недалеко недостаточно неоднозначно многочисленность стройуправления"),
            (1, "телеграм ВКонтакте впн прив всем чё чт автовыбор автозамена неравенство многопользовательский кусте купчую"),
        ] {
            for word in words.split(separator: " ") {
                let desk = Desk(1 - target)
                desk.session.systemLayoutChanged(to: target)
                try desk.type(String(word) + " ")
                XCTAssertEqual(desk.text, String(word) + " ", String(word))
                XCTAssertTrue(desk.edits.isEmpty, String(word))
            }
        }
    }

    func testQuestionContextAndWeekdayAbbreviation() throws {
        for (input, result) in [("првет чт делаешь ", "привет, что делаешь "),
                                ("Привет что нового ", "Привет, что нового "),
                                ("Чт делаешь ", "Что делаешь "), ("в чт встреча ", "в чт встреча "),
                                ("чт ", "чт "), ("пн вт ср чт ", "пн вт ср чт ")] {
            let desk = Desk(1)
            try desk.type(input)
            XCTAssertEqual(desk.text, result, input)
        }
    }

    func testNoAutomaticLayoutAlsoSkipsAlwaysReplaceAndKeepsManualShortcut() throws {
        let desk = Desk(0)
        desk.session.automaticLayout = false
        desk.session.forced = ["ghbdtn"]
        try desk.type("ghbdtn rfr ltkf teh ?")
        XCTAssertEqual(desk.text, "ghbdtn rfr ltkf the?")
        XCTAssertTrue(desk.selections.isEmpty)
        desk.session.forget()
        try desk.type(" ghbdtn ")
        let manual = desk.session.keyDown(keyCode: 6, modifiers: .init(option: true), now: desk.time)
        XCTAssertEqual(manual.edit?.text, "привет ")
        XCTAssertEqual(manual.edit?.layout, 1)
    }

    func testEveryCombinationAppliesOnlyItsSelectedCorrections() throws {
        for rawValue in UInt8(0)...TypeHelperOptions.all.rawValue {
            let options = TypeHelperOptions(rawValue: rawValue)
            let desk = Desk(0)
            desk.session.automaticLayout = options.contains(.layout)
            desk.session.writing = options.writing
            try desk.type("teh ? ghbdtn ")
            let first = options.contains(.typos) ? "the" : "teh"
            let mark = options.contains(.punctuation) ? "?" : " ?"
            let last = options.contains(.layout) ? "привет" : "ghbdtn"
            XCTAssertEqual(desk.text, first + mark + " " + last + " ", "\(options)")
            XCTAssertEqual(desk.selections, options.contains(.layout) ? [1] : [])
        }
    }

    func testCommaOnlyRetypesTheSuffixAndUndoDoesNotBlacklistEitherWord() throws {
        let desk = Desk(1)
        for _ in 0..<2 {
            desk.session.forget()
            try desk.type("привет как ")
            XCTAssertEqual(desk.edits.last?.original, " как")
            XCTAssertEqual(desk.edits.last?.text, ", как ")
            desk.key(51)
            XCTAssertEqual(desk.edits.last?.original, ", как ")
            XCTAssertEqual(desk.edits.last?.text, " как ")
        }
        XCTAssertTrue(desk.suggestions.isEmpty)
        try desk.type("привет как привет брат ")
        XCTAssertTrue(desk.text.hasSuffix("привет как привет, брат "))
    }

    func testEveryProtectedFormSurvivesWithAllThreeOptionsEnabled() throws {
        let models = SwitchSessionTests.models
        let layouts = Self.layouts
        let protected = RussianProtectedWords.forms
        XCTAssertTrue(protected.isSuperset(of: ["хоткей", "хоткея", "хоткеями", "скрейпить", "скрейпили",
                                               "чиллить", "чиллим", "спавнить", "вебхуками", "эндпоинтами"]))
        XCTAssertFalse(models[1].knows("скрейпить"))
        XCTAssertFalse(models[1].russianForms?.canSuggest("скрейпить") == true)
        for word in protected.sorted() {
            let core = LayoutSwitcher(layouts: layouts, models: models, active: 1, nativeLanguage: "ru")
            core.writing = .init(typos: true, punctuation: true)
            let keys = try XCTUnwrap(layouts[1].presses(typing: word), word)
            XCTAssertNil(LayoutSpelling.corrected(word, model: models[1]), word)
            for key in keys { _ = core.feed(key) }
            XCTAssertNil(core.flush(), word)
        }
    }

    func testNoCorrectionsForRealWordsAcronymsIdentifiersAndUncertainText() throws {
        for (layout, words) in [
            (0, ["kbd", "dlsym", "dSYM"]),
            (1, ["Маркку", "Аютинский", "самоосознание", "видеообзор", "самоорганизация"]),
            (1, ["примерю", "твоею", "золотою", "дергать", "помучить", "нарядный", "токмо", "ммоль",
                 "хоткей", "хоткею", "спавнить", "спавнит", "слака", "уьит", "идуь",
                 "люблю", "хлеб", "работаю", "привет всем", "акк", "впн", "ща", "инет", "спс", "СПАСИБО"]),
            (0, ["OpenAI", "Whytap", "GitHub", "TEH", "reaaaaally", "evry", "evry app", "some.file",
                 "user_name", "key:value", "1,2", "teh@example.com", "https://ghbdtn.com", "/tmp/ghbdtn",
                 "ghbdtn_ghbdtn", "ghbdtn@rfr", "ghbdtn.ru", "hello.js", "11:22"]),
        ] {
            for word in words {
                let desk = Desk(layout)
                try desk.type(word + " ")
                XCTAssertEqual(desk.text, word + " ", word)
                XCTAssertTrue(desk.edits.isEmpty, word)
            }
        }
    }

    func testLayoutAndTypoShareOneUndoAndOriginalKeys() throws {
        for (typed, expected) in [("првиет", "привет"), ("приветбкак", "привет, как")] {
            let desk = Desk(0)
            try desk.type(typed, keys: 1)
            let keys = desk.text
            desk.key(49)
            XCTAssertEqual(desk.text, expected + " ")
            desk.key(51)
            XCTAssertEqual(desk.text, keys + " ")
            XCTAssertEqual(desk.selections, [1, 0])
        }
    }

    func testWritingOptionsAreIndependentAndNativeRulesAreRussianOnly() throws {
        let spell = Desk(1, punctuation: false)
        try spell.type("првиет как ")
        XCTAssertEqual(spell.text, "привет как ")
        let punct = Desk(1, typos: false)
        try punct.type("првиет привет как ")
        XCTAssertEqual(punct.text, "првиет привет, как ")
        let other = Desk(1, language: "uk")
        try other.type("првиет привет как ")
        XCTAssertEqual(other.text, "првиет привет как ")
        let english = Desk(0, language: "uk")
        try english.type("teh ")
        XCTAssertEqual(english.text, "the ")
        let disabled = Desk(0, typos: false, punctuation: false)
        try disabled.type("teh ghbdtn ")
        XCTAssertEqual(disabled.text, "teh привет ")
    }

    func testExplicitChoicesTakePriorityAndNoTypedTextInTrace() throws {
        let desk = Desk(1)
        desk.session.exceptions = ["првиет", "привет"]
        try desk.type("првиет! привет как првиет,как ")
        XCTAssertEqual(desk.text, "првиет! привет как првиет,как ")
        let twoSteps = Desk(0)
        twoSteps.session.exceptions = ["првиет"]
        try twoSteps.type("првиет! ", keys: 1)
        XCTAssertEqual(twoSteps.text, "првиет! ")
        let forced = Desk(0)
        forced.session.forced = ["teh"]
        try forced.type("teh ")
        XCTAssertEqual(forced.text, "еур ")
        let spelling = Desk(0)
        try spelling.type("wrold ")
        XCTAssertEqual(spelling.text, "world ")
        XCTAssertFalse(spelling.session.trace.joined().contains("wrold"))
        XCTAssertFalse(spelling.session.trace.joined().contains("world"))
        spelling.key(51)
        try spelling.type("wrold ")
        XCTAssertEqual(spelling.text, "wrold wrold ")
        spelling.session.forget()
        try spelling.type("wrold ")
        spelling.key(51)
        XCTAssertEqual(spelling.suggestions.map(\.typed), ["wrold"])
    }

    func testContextResetsOnFocusReturnSecondSpaceDeletionAndOptionChanges() throws {
        for action in 0...5 {
            let desk = Desk(1)
            try desk.type("привет ")
            switch action {
            case 0: desk.session.forget()
            case 1: desk.key(36)
            case 2: desk.key(49)
            case 3: desk.key(51)
            case 4: desk.session.writing?.typos = false
            default: desk.key(123)
            }
            try desk.type("как ")
            XCTAssertTrue(desk.edits.isEmpty, "\(action)")
        }
    }

    func testReturnAndKeypadEnterForwardTheRealKeyWithNoExtraSpaceOrUndo() throws {
        for key in [SwitchSession.returnKey, SwitchSession.keypadEnter] {
            for (layout, typed, expected, actions) in [
                (0, "ghbdtn", "привет", TypeHelperOptions.layout),
                (0, "ghdtn", "привет", [.layout, .typos]),
                (0, "ghbdtn!", "привет!", .layout), (1, "привет как?", "привет, как?", .punctuation),
                (1, "Привет ,Вайтап", "Привет, Вайтап", .punctuation),
                (1, "привет,я", "привет, я", .punctuation),
                (1, "вродебесполезен", "вроде бесполезен", .typos),
                (0, "ghbdtnrfr", "привет, как", [.layout, .typos, .punctuation]),
                (1, "ПРивет", "Привет", .typos), (0, "HEllo", "Hello", .typos),
                (1, "исправлеяет", "исправляет", .typos), (1, "обаснованная!", "обоснованная!", .typos),
                (1, "стптью", "статью", .typos), (0, "cngnm.", "статью", [.layout, .typos]),
                (1, "огента", "агента", .typos), (1, "алгоритмя", "алгоритмы", .typos),
                (1, "исправленич", "исправления", .typos), (0, "mornign", "morning", .typos),
                (0, "wrold", "world", .typos), (1, "лкчше", "лучше", .typos),
                (0, "hello .", "hello.", .punctuation), (1, "ответ .", "ответ.", .punctuation),
                (0, "great ;", "great;", .punctuation), (0, "great :", "great:", .punctuation)
            ] {
                let desk = Desk(layout)
                try desk.type(typed)
                let outcome = desk.session.keyDown(keyCode: key, modifiers: .init(), now: desk.time)
                XCTAssertFalse(outcome.swallow)
                XCTAssertEqual(outcome.edit?.original, typed, typed)
                XCTAssertEqual(outcome.edit?.text, expected, typed)
                XCTAssertEqual(outcome.action, .correction(actions), typed)
                XCTAssertEqual(outcome.edit?.undoable, false)
                XCTAssertFalse(desk.session.canTakeBack)
                XCTAssertEqual(desk.session.keyDown(keyCode: 51, modifiers: .init(), now: desk.time), .pass)
            }
        }
    }

    func testReturnSkipsUncertainAndProtectedWordsAndModifiedOrRepeatedKeys() throws {
        for flags in [SwitchSession.Modifiers(shift: true), .init(capsLock: true), .init(command: true),
                      .init(control: true), .init(option: true), .init(repeated: true), .init(function: true)] {
            let desk = Desk(0)
            try desk.type("ghbdtn")
            XCTAssertEqual(desk.session.keyDown(keyCode: 36, modifiers: flags, now: desk.time), .pass)
            desk.key(49)
            XCTAssertTrue(desk.edits.isEmpty)
        }
        for (layout, typed) in [(0, "the .env"), (0, "great ;)"), (0, "ghbdtn"), (0, "id"),
                                (1, "гоща"), (1, "жеан"), (1, "жнна"), (1, "чет"), (1, "привет как"),
                                (1, "клицпера"), (1, "Маркку"), (1, "Пуллман"), (1, "скрейпить")] {
            let desk = Desk(layout)
            desk.session.exceptions = ["ghbdtn"]
            try desk.type(typed)
            XCTAssertEqual(desk.session.keyDown(keyCode: 36, modifiers: .init(), now: desk.time), .pass, typed)
            XCTAssertTrue(desk.edits.isEmpty, typed)
            XCTAssertEqual(desk.session.activeLayout, layout)
        }
    }

    func testBackspaceAfterTheWindowIsOrdinaryDeletion() throws {
        let desk = Desk(0)
        try desk.type("hello how ")
        desk.time += SwitchSession.undoWindow
        desk.key(51)
        XCTAssertEqual(desk.text, "hello, how")
        XCTAssertFalse(desk.session.canTakeBack)
    }

    // WHY: docs/decisions/2026-12-27-type-helper-measured-rules.md
    func testHabitualMisspellingsNeedOneReadingAndKeepUnusualRealWords() throws {
        for (layout, typed, expected) in [
            (1, "интелекта", "интеллекта"), (1, "искуственная", "искусственная"), (1, "поверхносные", "поверхностные"),
            (1, "князями", "князьями"), (1, "ветеренарию", "ветеринарию"), (1, "занимаюшиеся", "занимающиеся"),
            (1, "тысячь", "тысяч"), (1, "нехватает", "не хватает"), (1, "ниодного", "ни одного"),
            (0, "thosands", "thousands"), (0, "guidlines", "guidelines"), (0, "privelege", "privilege"),
            (0, "increadible", "incredible"), (0, "noone", "no one")
        ] {
            let desk = Desk(layout)
            try desk.type(typed + " ")
            XCTAssertEqual(desk.text, expected + " ")
            XCTAssertEqual(desk.statuses.last?.action, .correction(.typos), typed)
            desk.key(51)
            XCTAssertEqual(desk.text, typed + " ")
            let off = Desk(layout, typos: false)
            try off.type(typed + " ")
            XCTAssertEqual(off.text, typed + " ")
            let excepted = Desk(layout)
            excepted.session.exceptions = [typed]
            try excepted.type(typed + " ")
            XCTAssertEqual(excepted.text, typed + " ")
        }
        for (layout, typed) in [
            (1, "степлер"), (1, "истерить"), (1, "беларусам"), (1, "зумеров"), (1, "закусона"), (1, "догадыватся"),
            (0, "merchandize"), (0, "colourise"), (0, "Pateron"), (0, "kubectl"), (0, "hodlers")
        ] {
            let desk = Desk(layout)
            try desk.type(typed + " ")
            XCTAssertEqual(desk.text, typed + " ")
        }
    }

    func testTechnicalTermsStayAsTypedWithoutChangingLayoutDecisions() throws {
        for word in ["abt", "ble", "buf", "cron", "hodl", "merc", "odf", "ofc", "repl", "sed", "ssid", "stans", "toml"] {
            let desk = Desk(0)
            try desk.type("the " + word + " ")
            XCTAssertEqual(desk.text, "the " + word + " ")
        }
        // The same keys spell ordinary Russian words.
        for text in ["я сейчас иду домой ", "давай щас сделаем "] {
            let desk = Desk(0)
            try desk.type(text, keys: 1)
            XCTAssertEqual(desk.text, text)
        }
    }

    func testRankedSpellingRespectsSettingsExceptionsMarksAndUndo() throws {
        for (layout, input, expected, exception) in [
            (1, "покажи рзницу", "покажи разницу", "рзницу"),
            (1, "давай обсдим?", "давай обсудим?", "обсдим"),
            (0, "please revlew!", "please review!", "revlew"),
            (0, "are you avaiable", "are you available", "avaiable"),
            (0, "project managment", "project management", "managment"),
            (0, "my subcription", "my subscription", "subcription"),
            (0, "I want to understagd", "I want to understand", "understagd"),
            (1, "как идту дела", "как идут дела", "идту"),
            (0, "please review ghis change", "please review this change", "ghis")
        ] {
            let desk = Desk(layout)
            try desk.type(input + " ")
            XCTAssertEqual(desk.text, expected + " ", input)
            XCTAssertEqual(desk.statuses.last?.action, .correction(.typos), input)
            XCTAssertTrue(desk.selections.isEmpty)
            desk.key(51)
            XCTAssertEqual(desk.text, input + " ", input)
            let onlyTypos = Desk(layout, punctuation: false)
            onlyTypos.session.automaticLayout = false
            try onlyTypos.type(input + " ")
            XCTAssertEqual(onlyTypos.text, expected + " ", input)
            for disabled in [false, true] {
                let unchanged = Desk(layout, typos: !disabled)
                if !disabled { unchanged.session.exceptions = [exception] }
                try unchanged.type(input + " ")
                XCTAssertEqual(unchanged.text, input + " ", input)
                XCTAssertTrue(unchanged.edits.isEmpty)
            }
        }
    }

    func testRankerNeedsUninterruptedContextAndHonorsTakeBack() throws {
        for (layout, left, fragment, right) in [(1, "как", "идту", "дела"), (0, "please review", "ghis", "change")] {
            for action in 0..<4 {
                let desk = Desk(layout)
                try desk.type(left + " " + fragment + " ")
                switch action {
                case 0: desk.session.forget()
                case 1: desk.key(49)
                case 2: desk.session.writing?.typos = false
                default: desk.session.exceptions = [fragment]
                }
                try desk.type(right + " ")
                XCTAssertTrue(desk.edits.isEmpty, fragment)
            }
        }
        let desk = Desk(1)
        try desk.type("давай обсдим ")
        desk.key(51)
        try desk.type("обсдим ")
        XCTAssertEqual(desk.text, "давай обсдим обсдим ")
    }

    func testPhraseInCurrentLayoutAndOneUndoAfterLayoutConversion() throws {
        for (layout, input, expected) in [
            (0, "I really enjyed", "I really enjoyed"), (1, "я бдуу", "я буду"),
            (1, "нужно нуписать", "нужно написать")
        ] {
            let desk = Desk(layout)
            try desk.type(input + " ")
            XCTAssertEqual(desk.text, expected + " ", input)
            XCTAssertTrue(desk.selections.isEmpty)
            desk.key(51)
            XCTAssertEqual(desk.text, input + " ")
        }
        let switched = Desk(0)
        try switched.type("обсдим", keys: 1)
        let original = switched.text
        switched.key(49)
        XCTAssertEqual(switched.text, "обсудим ")
        XCTAssertEqual(switched.statuses.last?.action, .correction([.layout, .typos]))
        switched.key(51)
        XCTAssertEqual(switched.text, original + " ")
        XCTAssertEqual(switched.selections, [1, 0])
    }

    func testKeepRealWordsNumbersAndNamesAtSpaceAndSubmit() throws {
        for (layout, text) in [
            (1, "через девять минут"), (1, "Вернусь через девять минут"), (1, "встретимся через девять минут"),
            (1, "поставь курсор в конец предложения"), (1, "я иду в конец коридора"), (1, "встреча в чт утром"),
            (1, "дворфа"), (1, "итп"), (1, "мы скоро вернеся"), (1, "Психологиня"), (1, "тайпы"),
            (0, "I fund myself"), (0, "I fund myself through contract work"), (0, "we fine ourselves"),
            (0, "Peter Noone"), (0, "I use ipython"), (0, "I write jscript"),
            (0, "my appbars"), (0, "what is qcircuit"), (0, "the meting"),
            (0, "our health card system"), (0, "okey dokey"), (0, "wetworks"), (0, "fecking"), (0, "vbucks"),
            (0, "subdevelopment"), (0, "realzies"), (0, "talkin"), (0, "frackin"), (0, "wheee")
        ] {
            for key in [SwitchSession.spaceKey, SwitchSession.returnKey] {
                let desk = Desk(layout)
                try desk.type(text)
                XCTAssertEqual(desk.session.keyDown(keyCode: key, modifiers: .init(), now: desk.time), .pass, text)
                XCTAssertTrue(desk.edits.isEmpty, text)
            }
        }
    }
}
