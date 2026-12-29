import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// All keys go straight to a hidden test window. No system events, input
/// source changes, application activation or clipboard operations.
@MainActor
final class SwitchLocalEditorTests: XCTestCase {
    @MainActor
    private final class TestTap: SwitchKeyTapping {
        var session = SwitchSession(switcher: LayoutSwitcher(
            layouts: SwitchSessionTests.layouts, models: SwitchSessionTests.models, active: 0))
        func start(session: SwitchSession, select: @escaping @MainActor (Int) -> Void,
                   applied: @escaping @MainActor (SwitchKeyOutcome) -> Void,
                   onFailure: @escaping @MainActor () -> Void) -> Bool { XCTFail(); return false }
        func stop() {}
        var eventCount: Int { 0 }
        func withSession(_ body: (SwitchSession) -> Void) { body(session) }
    }

    @MainActor
    private final class Desk {
        let tap = TestTap()
        var session: SwitchSession { tap.session }
        var layout: Int? = 0
        var selections: [Int] = []
        private var feedback = TypeHelperFeedback()
        var statuses: [LayoutSwitchIslandStatus] = []
        var blocked = false
        var secure = false
        var event: NSEvent?
        var window: NSWindow
        lazy var router = SwitchLocalEditor(
            tap: tap, keyWindow: { [unowned self] in window },
            currentEvent: { [unowned self] in event },
            secureInput: { [unowned self] in secure }, blocked: { [unowned self] in blocked },
            layout: { [unowned self] in layout },
            select: { [unowned self] in layout = $0; selections.append($0) },
            applied: { [unowned self] outcome in
                if let status = feedback.receive(outcome, languages: ["en", "ru"], now: ProcessInfo.processInfo.systemUptime) {
                    statuses.append(status)
                }
            })

        init(window: NSWindow? = nil) {
            _ = NSApplication.shared
            self.window = window ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 360),
                                             styleMask: [.titled], backing: .buffered, defer: false)
            self.window.isReleasedWhenClosed = false
            session.destination = .local
            SwitchLocalEditor.active = router
        }

        func editors(in view: NSView) -> [NSView] {
            if let field = view as? NSTextField, field.isEditable { return [field] }
            if let view = view as? NSTextView, view.isEditable { return [view] }
            return view.subviews.flatMap(editors)
        }

        func host(_ view: some View) -> [NSView] {
            let root = NSHostingView(rootView: view)
            window.contentView = root
            root.layoutSubtreeIfNeeded()
            return editors(in: root)
        }

        @discardableResult
        func focus(_ field: NSView) throws -> NSTextView {
            XCTAssertTrue(window.makeFirstResponder(field))
            XCTAssertFalse(window.isVisible || window.isKeyWindow)
            return try XCTUnwrap(window.firstResponder as? NSTextView)
        }

        func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) {
            event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
                                     windowNumber: window.windowNumber, context: nil, characters: chars,
                                     charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
            window.sendEvent(event!)
            event = nil
        }

        func typeWord() {
            for (code, ch) in zip([5, 4, 11, 2, 17, 45], "ghbdtn") { key(UInt16(code), String(ch)) }
        }

        func english(_ text: String) throws {
            for press in try XCTUnwrap(SwitchSessionTests.layouts[0].presses(typing: text)) {
                let characters = SwitchSessionTests.layouts[0].render([press])
                key(press.key, characters, press.shift ? [.shift] : [])
            }
        }

        func useMacKeyboards(predictor: WritingPredictor? = nil) throws -> [KeyboardLayout] {
            guard let pair = SwitchSystemLayouts.pair(language: "ru"), pair[1].language == "ru" else {
                throw XCTSkip("Requires an English and a Russian keyboard")
            }
            let keyboards = pair.map(\.layout)
            let core = LayoutSwitcher(layouts: keyboards, models: SwitchSessionTests.models, active: 0,
                                      nativeLanguage: "ru")
            core.writingPredictor = predictor
            tap.session = SwitchSession(switcher: core)
            session.destination = .local
            session.writing = LayoutWriting(typos: true, punctuation: true)
            return keyboards
        }

        func type(_ text: String, keys: Int, using keyboards: [KeyboardLayout]) throws {
            for press in try XCTUnwrap(keyboards[keys].presses(typing: text)) {
                let characters = keyboards[try XCTUnwrap(layout)].render([press])
                key(press.key, characters, press.shift ? [.shift] : [])
            }
        }

        func verifyCorrectionAndUndo(_ view: NSTextView, binding: @autoclosure () -> String) {
            typeWord()
            XCTAssertEqual(view.string, "ghbdtn")
            key(49, " ")
            XCTAssertEqual(view.string, "привет ")
            XCTAssertEqual(binding(), "привет ")
            XCTAssertEqual(view.selectedRange(), NSRange(location: 7, length: 0))
            key(51, "\u{7f}")
            XCTAssertEqual(view.string, "ghbdtn ")
            XCTAssertEqual(binding(), "ghbdtn ")
            XCTAssertEqual(selections, [1, 0])
        }
    }

    private func composer(submit: @escaping (String) -> Void = { _ in }) throws -> (Desk, NSTextView) {
        _ = NSApplication.shared
        let panel = IslandAgentComposerPanel()
        panel.layoutForTesting(width: 240, height: 30)
        panel.setSubmitHandlerForTesting(submit)
        let desk = Desk(window: panel)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        return (desk, try desk.focus(panel.composerTextViewForTesting))
    }

    func testSharedAgentTextAndGoogleComposerCorrectsAndUndoes() throws {
        let (desk, editor) = try composer()
        desk.verifyCorrectionAndUndo(editor, binding: editor.string)
    }

    func testReturnSubmitsExactlyOnceWithTheCorrectedLastWordAndNoExtraSpace() throws {
        for (layout, input, expected) in [
            (0, "ghbdtn", "привет"), (0, "ghdtn", "привет"), (0, "hello wrold", "hello world"),
            (0, "great :)", "great :)"), (0, "the .env", "the .env"), (0, "Switcher .", "Switcher."),
            (1, "лкчше", "лучше"), (1, "првет", "привет"), (0, "ghbdtn!", "привет!"),
            (1, "ошибки исправлеяет", "ошибки исправляет"),
            (1, "привет как?", "привет, как?"), (1, "что ты дмаешь?", "что ты думаешь?"),
            (1, "Привет ,Вайтап", "Привет, Вайтап"), (1, "привет,я", "привет, я")
        ] {
            var submissions: [String] = []
            let (desk, editor) = try composer { submissions.append($0) }
            let keyboards = try desk.useMacKeyboards()
            desk.layout = layout
            try desk.type(input, keys: layout, using: keyboards)
            XCTAssertEqual(editor.string, input, input)
            desk.key(36, "\r")
            XCTAssertEqual(submissions, [expected], input)
            XCTAssertFalse(desk.session.canTakeBack)
            XCTAssertNotEqual(desk.statuses.last?.undoable, true)
        }
    }

    func testReturnReconcilesPendingHyphenAndOnlyOurOwnComma() throws {
        for (input, expected) in [("он сказал что то странное", "он сказал что-то странное"),
                                  ("он сказал чтонибудь", "он сказал что-нибудь"),
                                  ("она сказала чтолибо", "она сказала что-либо"),
                                  ("Что то пошло", "Что-то пошло"),
                                  ("он сказал, что то странное", "он сказал, что-то странное"),
                                  ("он сказал что то, что", "он сказал, что то, что")] {
            var submissions: [String] = []
            let (desk, _) = try composer { submissions.append($0) }
            let keyboards = try desk.useMacKeyboards()
            desk.layout = 1
            try desk.type(input, keys: 1, using: keyboards)
            desk.key(36, "\r")
            XCTAssertEqual(submissions, [expected], input)
        }
    }

    func testConsecutiveCorrectionsWithNoPauseInTheComposer() throws {
        for automatic in [false, true] {
            for (layout, input, expected) in SwitchKeyDeliveryTests.bursts {
                let (desk, editor) = try composer()
                let keyboards = try desk.useMacKeyboards()
                desk.layout = layout
                editor.isAutomaticSpellingCorrectionEnabled = automatic
                try desk.type(input, keys: layout, using: keyboards)
                XCTAssertEqual(editor.string, expected, input)
                XCTAssertEqual(editor.selectedRange(), NSRange(location: expected.utf16.count, length: 0))
            }
        }
    }

    func testReturnOnSystemChangedTextLeavesItAloneAndSubmitsOnce() throws {
        var submissions: [String] = []
        let (desk, editor) = try composer { submissions.append($0) }
        desk.typeWord()
        editor.string = "edited"
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        desk.key(36, "\r")
        XCTAssertEqual(submissions, ["edited"])
        XCTAssertTrue(desk.statuses.isEmpty)
        XCTAssertTrue(desk.selections.isEmpty)
    }

    func testRecoveredSpellingPreservesTextAndCaretInTheMiddleOfAComposer() throws {
        for (language, input, expected) in [(1, "сооб щение ", "сообщение "), (0, "comupetr ", "computer ")] {
            let (desk, editor) = try composer()
            let keyboards = try desk.useMacKeyboards()
            desk.session.automaticLayout = false
            desk.session.writing = LayoutWriting(typos: true, punctuation: false)
            desk.layout = language
            let prefix = "👍🏽 ", suffix = "after"
            editor.string = prefix + suffix
            editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
            try desk.type(input, keys: language, using: keyboards)
            XCTAssertEqual(editor.string, prefix + expected + suffix)
            XCTAssertEqual(editor.selectedRange(), NSRange(location: (prefix + expected).utf16.count, length: 0))
            XCTAssertEqual(desk.statuses.last?.action, .correction(.typos))
            desk.key(51, "\u{7f}")
            XCTAssertEqual(editor.string, prefix + input + suffix)
            XCTAssertEqual(editor.selectedRange(), NSRange(location: (prefix + input).utf16.count, length: 0))
            XCTAssertTrue(desk.selections.isEmpty)
            XCTAssertFalse(desk.window.isVisible || desk.window.isKeyWindow)
        }
    }

    func testWritingInComposerPreservesSurroundingTextCaretAndInputSource() throws {
        let (desk, editor) = try composer()
        desk.session.writing = LayoutWriting(typos: true, punctuation: true)
        let prefix = "✅ "
        editor.string = prefix + "end"
        editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
        try desk.english("teh ")
        XCTAssertEqual(editor.string, prefix + "the end")
        desk.key(51, "\u{7f}")
        XCTAssertEqual(editor.string, prefix + "teh end")
        try desk.english("hello wrold ")
        XCTAssertEqual(editor.string, prefix + "teh hello, world end")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: (prefix + "teh hello, world ").utf16.count, length: 0))
        desk.key(51, "\u{7f}")
        XCTAssertEqual(editor.string, prefix + "teh hello wrold end")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: (prefix + "teh hello wrold ").utf16.count, length: 0))
        XCTAssertEqual(desk.selections, [])
    }

    func testOptionalLocalModelInHiddenComposerWithMacLayoutsAndUndo() throws {
        let predictor = try LocalWritingTests.localFixture()
        let (desk, editor) = try composer()
        let keyboards = try desk.useMacKeyboards(predictor: predictor)
        let prefix = "🥁 ", suffix = "после"
        editor.string = prefix + suffix
        editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
        desk.layout = 1
        try desk.type("Я выбрал ", keys: 1, using: keyboards)
        desk.layout = 0
        try desk.type("Mac ", keys: 0, using: keyboards)
        desk.layout = 1
        try desk.type("а ты ", keys: 1, using: keyboards)
        let edited = prefix + "Я выбрал Mac, а ты "
        XCTAssertEqual(editor.string, edited + suffix)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: edited.utf16.count, length: 0))
        XCTAssertEqual(desk.statuses.last?.action, .correction(.punctuation))
        desk.key(51, "\u{7f}")
        XCTAssertEqual(editor.string, prefix + "Я выбрал Mac а ты " + suffix)
        XCTAssertEqual(desk.statuses.last?.action, .undo)
        XCTAssertTrue(desk.selections.isEmpty)
        XCTAssertFalse(desk.window.isVisible || desk.window.isKeyWindow)
    }

    func testDelayedCommaAndUndoInHiddenComposerWithUnicodeSurroundings() throws {
        let predictor = try LocalWritingTests.localFixture()
        let (desk, editor) = try composer()
        let keyboards = try desk.useMacKeyboards(predictor: predictor)
        let prefix = "👩🏽‍💻 ", suffix = "хвост"
        editor.string = prefix + suffix
        editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
        desk.layout = 0
        try desk.type("However we ", keys: 0, using: keyboards)
        XCTAssertEqual(editor.string, prefix + "However we " + suffix)
        try desk.type("should ", keys: 0, using: keyboards)
        let corrected = prefix + "However, we should "
        XCTAssertEqual(editor.string, corrected + suffix)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: corrected.utf16.count, length: 0))
        desk.key(51, "\u{7f}")
        let original = prefix + "However we should "
        XCTAssertEqual(editor.string, original + suffix)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: original.utf16.count, length: 0))
        XCTAssertEqual(desk.statuses.last?.action, .undo)
        XCTAssertTrue(desk.selections.isEmpty)
        XCTAssertFalse(desk.window.isVisible || desk.window.isKeyWindow)
    }

    func testOptionalWindowInHiddenComposerPreservesCaretUndoAndTypedCommas() throws {
        let predictor = try LocalWritingTests.contextFixture()
        defer { predictor.setActive(false) }
        let prefix = "👩🏽‍💻 ", suffix = "хвост"
        for (layout, partial, end, result) in [
            (1, "Я нажал кнопку и открылось ", "меню ", "Я нажал кнопку, и открылось меню "),
            (1, "Я нажал кнопку и открыл ", "меню ", "Я нажал кнопку и открыл меню "),
            (1, "Я открыл дверь и тут же зазвонил ", "телефон ", "Я открыл дверь, и тут же зазвонил телефон "),
            (1, "Играли и смеялись маленькие ", "дети ", "Играли и смеялись маленькие дети "),
            (1, "Она выбрала или чай или ", "кофе ", "Она выбрала или чай, или кофе "),
            (1, "Он покупает и продаёт ", "изделия ", "Он покупает и продаёт изделия "),
            (1, "Я купил хлеб и ", "молоко ", "Я купил хлеб и молоко "),
            (1, "Я купил хлеб, или ", "молоко ", "Я купил хлеб, или молоко "),
            (1, "Я нажал \"Пуск\" и открылось ", "меню ", "Я нажал \"Пуск\", и открылось меню "),
            (1, "Я нажал \"Пуск\" но ", "ничего ", "Я нажал \"Пуск\", но ничего "),
            (1, "Мы выиграли 16:1 но ", "устали ", "Мы выиграли 16:1, но устали "),
            (1, "Поторопись или мы ", "опоздаем ", "Поторопись, или мы опоздаем "),
            (1, "Поспешите или я уйду без ", "вас. ", "Поспешите, или я уйду без вас. "),
            (1, "Скачайте файл или мы его ", "удалим. ", "Скачайте файл, или мы его удалим. "),
            (1, "Выберите вариант или я выберу ", "сам? ", "Выберите вариант или я выберу сам? "),
            (1, "Оплатите счёт или ", "подписку. ", "Оплатите счёт или подписку. "),
            (1, "Поторопись или я ", "ему ", "Поторопись или я ему "),
            (1, "Или напиши или ", "позвони ", "Или напиши, или позвони "),
            (1, "Он мог сказать что ", "угодно ", "Он мог сказать что угодно "),
            (1, "Он мог сказать, что ", "угодно ", "Он мог сказать, что угодно "),
            (1, "Он мог сказать что ", "был ", "Он мог сказать, что был "),
            (0, "However we ", "should ", "However, we should "),
            (0, "However hard ", "we tried ", "However hard we tried "),
        ] {
            let (desk, editor) = try composer()
            let keyboards = try desk.useMacKeyboards(predictor: predictor)
            desk.layout = layout
            editor.string = prefix + suffix
            editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
            try desk.type(partial, keys: layout, using: keyboards)
            XCTAssertEqual(editor.string, prefix + partial + suffix)
            try desk.type(end, keys: layout, using: keyboards)
            XCTAssertEqual(editor.string, prefix + result + suffix)
            XCTAssertEqual(editor.selectedRange(), NSRange(location: (prefix + result).utf16.count, length: 0))
            if result != partial + end {
                desk.key(51, "\u{7f}")
                XCTAssertEqual(editor.string, prefix + partial + end + suffix)
                XCTAssertEqual(editor.selectedRange(), NSRange(location: (prefix + partial + end).utf16.count, length: 0))
                XCTAssertEqual(desk.statuses.last?.action, .undo)
            }
            XCTAssertTrue(desk.selections.isEmpty)
            XCTAssertFalse(desk.window.isVisible || desk.window.isKeyWindow)
        }
    }

    func testOptionalLocalModelAcrossReturnInHiddenComposer() throws {
        let predictor = try LocalWritingTests.localFixture()
        var sent: [String] = []
        let (desk, _) = try composer { sent.append($0) }
        let keyboards = try desk.useMacKeyboards(predictor: predictor)
        desk.layout = 1
        try desk.type("Я за а ты", keys: 1, using: keyboards)
        desk.key(36, "\r")
        XCTAssertEqual(sent, ["Я за, а ты"])
        XCTAssertFalse(desk.session.canTakeBack)
    }

    func testMacRussianWordFormsInComposerAndOneStepUndo() throws {
        for active in [0, 1] {
            let (desk, editor) = try composer()
            let keyboards = try desk.useMacKeyboards()
            desk.layout = active
            let prefix = "📝 ", suffix = "хвост"
            editor.string = prefix + suffix
            editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
            try desk.type("обаснованная присина исправлеяет ", keys: 1, using: keyboards)
            let result = prefix + "обоснованная причина исправляет "
            XCTAssertEqual(editor.string, result + suffix)
            XCTAssertEqual(editor.selectedRange(), NSRange(location: result.utf16.count, length: 0))
            XCTAssertEqual(desk.selections, active == 0 ? [1] : [])
            XCTAssertEqual(desk.statuses.last?.action, .correction(.typos))
            desk.key(51, "\u{7f}")
            let undone = prefix + "обоснованная причина исправлеяет "
            XCTAssertEqual(editor.string, undone + suffix)
            XCTAssertEqual(editor.selectedRange(), NSRange(location: undone.utf16.count, length: 0))
            XCTAssertEqual(desk.layout, 1)
        }
    }

    func testEarlierWordIsValidatedEvenWhenOnlyAddingAComma() throws {
        let (desk, editor) = try composer()
        desk.session.writing = LayoutWriting(typos: true, punctuation: true)
        try desk.english("hello world")
        // A different word with exactly the same caret. The full suffix
        // check must reject the edit and allow the person's space.
        editor.string = "other world"
        editor.setSelectedRange(NSRange(location: 11, length: 0))
        desk.key(49, " ")
        XCTAssertEqual(editor.string, "other world ")
        XCTAssertFalse(desk.session.canTakeBack)
        XCTAssertEqual(desk.selections, [])
    }

    func testRealMacMarkBeforeSendingPreservesCaretAndSurroundingText() throws {
        let (desk, editor) = try composer()
        let keyboards = try desk.useMacKeyboards()
        let prefix = "✅ "
        editor.string = prefix + " tail"
        editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
        try desk.type("Switcher ?", keys: 0, using: keyboards)
        XCTAssertEqual(editor.string, prefix + "Switcher? tail")
        XCTAssertEqual(desk.statuses.last?.action, .correction(.punctuation))
        XCTAssertNil(desk.statuses.last?.label)
        XCTAssertEqual(editor.selectedRange().location, (prefix + "Switcher?").utf16.count)
        desk.key(51, "\u{7f}")
        XCTAssertEqual(editor.string, prefix + "Switcher ? tail")
        XCTAssertEqual(desk.selections, [])
        try desk.type(" ghbdtn ", keys: 0, using: keyboards)
        XCTAssertEqual(desk.statuses.last?.label, "RU")
        try desk.type("?", keys: 1, using: keyboards)
        XCTAssertEqual(desk.statuses.last?.action, .correction(.punctuation))
        XCTAssertNil(desk.statuses.last?.label)
        XCTAssertEqual(editor.string, prefix + "Switcher ? привет? tail")
        XCTAssertEqual(desk.selections, [1])
        desk.key(51, "\u{7f}")
        XCTAssertEqual(editor.string, prefix + "Switcher ? привет ? tail")
    }

    func testMarkNeverRemovesSpaceFromDifferentTextAtSameCaret() throws {
        let (desk, editor) = try composer()
        let keyboards = try desk.useMacKeyboards()
        try desk.type("hello ", keys: 0, using: keyboards)
        editor.string = "other "
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        try desk.type("?", keys: 0, using: keyboards)
        XCTAssertEqual(editor.string, "other ?")
        XCTAssertFalse(desk.session.canTakeBack)
        XCTAssertTrue(desk.statuses.isEmpty)
    }

    func testQuestionInTheMacComposerKeepsItsCaretAndReportsOnlyAppliedActions() throws {
        let (desk, editor) = try composer()
        let keyboards = try desk.useMacKeyboards()
        let prefix = "📝 "
        editor.string = prefix + "конец"
        editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
        desk.layout = 1
        desk.session.systemLayoutChanged(to: 1)
        try desk.type("что ты дмаешь по э тому воводу кк дела а? ", keys: 1, using: keyboards)
        let corrected = prefix + "что ты думаешь по этому поводу как дела, а? "
        XCTAssertEqual(editor.string, corrected + "конец")
        XCTAssertEqual(editor.selectedRange().location, corrected.utf16.count)
        XCTAssertTrue(desk.selections.isEmpty)
        XCTAssertTrue(desk.statuses.allSatisfy { $0.label == nil })
        XCTAssertEqual(desk.statuses.filter(\.undoable).map(\.action),
                       [.correction(.typos), .correction(.typos), .correction(.typos),
                        .correction(.typos), .correction(.punctuation)])
        desk.key(51, "\u{7f}")
        XCTAssertEqual(editor.string, prefix + "что ты думаешь по этому поводу как дела а? конец")
        XCTAssertEqual(desk.statuses.last?.action, .undo)
        XCTAssertNil(desk.statuses.last?.label)
        try desk.type("Что то вообще не очень работает ", keys: 1, using: keyboards)
        desk.layout = 0
        desk.session.systemLayoutChanged(to: 0)
        try desk.type(":D ", keys: 0, using: keyboards)
        XCTAssertTrue(editor.string.hasSuffix("Что-то вообще не очень работает :D конец"))
    }

    func testRealMacGroupedLayoutAndWritingEditsInOneComposer() throws {
        let (desk, editor) = try composer()
        let keyboards = try desk.useMacKeyboards()
        desk.session.systemLayoutChanged(to: 1)
        desk.session.systemLayoutChanged(to: 0)
        try desk.type("првет ", keys: 1, using: keyboards)
        XCTAssertEqual(editor.string, "привет ")
        try desk.type("чт делаешь ?", keys: 1, using: keyboards)
        XCTAssertEqual(editor.string, "привет, что делаешь?")
        XCTAssertEqual(desk.selections, [1])
        XCTAssertEqual(editor.selectedRange().location, editor.string.utf16.count)
    }

    func testManualLayoutChangeInsideFirstWordKeepsConfirmedPrefixInComposer() throws {
        let (desk, editor) = try composer()
        let keyboards = try desk.useMacKeyboards()
        try desk.type("x", keys: 0, using: keyboards)
        desk.layout = 1
        try desk.type("привт ", keys: 1, using: keyboards)
        XCTAssertEqual(editor.string, "xпривет ")
        desk.key(51, "\u{7f}")
        XCTAssertEqual(editor.string, "xпривт ")
        XCTAssertTrue(desk.selections.isEmpty)
    }

    func testMissingSpaceAndLayoutFixUndoAsOneEditAroundTheCaret() throws {
        let (desk, editor) = try composer()
        let keyboards = try desk.useMacKeyboards()
        let prefix = "📝 а "
        editor.string = prefix + "конец"
        editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
        desk.session.systemLayoutChanged(to: 1)
        desk.session.systemLayoutChanged(to: 0)
        try desk.type("вродебесполезен", keys: 1, using: keyboards)
        let original = editor.string
        desk.key(49, " ")
        XCTAssertEqual(editor.string, prefix + "вроде бесполезен конец")
        XCTAssertEqual(editor.selectedRange().location, (prefix + "вроде бесполезен ").utf16.count)
        desk.key(51, "\u{7f}")
        XCTAssertEqual(editor.string, original.replacingOccurrences(of: "конец", with: " конец"))
        XCTAssertEqual(desk.selections, [1, 0])
    }

    func testEmbeddedTranslateCorrectsAndUndoes() throws {
        let desk = Desk()
        let model = TextTranslationModel(makeService: { FixtureTranslator() })
        let view = TranslationView(text: model,
                                   subtitles: LiveSubtitleModel(makeAudio: { FixtureSubtitleAudio() },
                                                                openTranslator: { _, _ in FixtureSubtitleUpstream() }),
                                   presentation: .init(), openSettings: { _ in XCTFail() },
                                   embedded: true, copier: PromptCopier(copy: { _ in XCTFail() }))
        let fields = desk.host(view)
        let editor = try desk.focus(XCTUnwrap(fields.first))
        desk.verifyCorrectionAndUndo(editor, binding: model.input)
    }

    func testFloatingTranslateCorrectsAndUndoesInNativePanel() throws {
        _ = NSApplication.shared
        let suite = "SwitchTranslate-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let board = NSPasteboard(name: .init(suite))
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }
        let controller = TranslationWindowController(
            textModel: TextTranslationModel(makeService: { FixtureTranslator() }),
            subtitleModel: LiveSubtitleModel(makeAudio: { FixtureSubtitleAudio() },
                                             openTranslator: { _, _ in FixtureSubtitleUpstream() }),
            defaults: defaults, pasteboard: board,
            openSettings: { _ in XCTFail() }, activityChanged: { _ in })
        defer { controller.window.close() }
        let desk = Desk(window: controller.window)
        XCTAssertTrue(desk.window.styleMask.contains(.nonactivatingPanel))
        desk.window.contentView?.layoutSubtreeIfNeeded()
        let editor = try XCTUnwrap(controller.presentation.inputEditor)
        XCTAssertTrue(try desk.focus(editor) === editor)
        desk.verifyCorrectionAndUndo(editor, binding: controller.text.input)
    }

    func testTodoAndToolSearchBindings() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = TodoHoverModel(store: PlannerStore(url: url))
        let todo = Desk()
        let input = try XCTUnwrap(todo.host(TodoHoverView(model: model, onBack: {})).first)
        todo.verifyCorrectionAndUndo(try todo.focus(input), binding: model.draft)

        let search = Desk()
        var query = ""
        let field = IslandHoverSearchField(text: Binding(get: { query }, set: { query = $0 }),
                                           onFocusChange: { _ in }, onCommand: { _ in }).switchLayoutOnTyping()
        let editor = try search.focus(XCTUnwrap(search.host(field).first))
        search.verifyCorrectionAndUndo(editor, binding: query)
    }

    func testMovingBetweenFieldsSharingAnEditorDropsTheWordAndUndo() throws {
        let desk = Desk()
        var first = ""
        var second = "ghbdtn"
        let fields = desk.host(VStack {
            TextField("First", text: .init(get: { first }, set: { first = $0 })).switchLayoutOnTyping()
            TextField("Second", text: .init(get: { second }, set: { second = $0 })).switchLayoutOnTyping()
        })
        XCTAssertEqual(fields.count, 2)
        let editor = try desk.focus(fields[0])
        desk.typeWord()
        XCTAssertTrue(try desk.focus(fields[1]) === editor)
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        desk.key(49, " ")
        XCTAssertEqual(first, "ghbdtn")
        XCTAssertEqual(second, "ghbdtn ")
        XCTAssertEqual(desk.selections, [])

        desk.typeWord()
        desk.key(49, " ")
        XCTAssertEqual(second, "ghbdtn привет ")
        XCTAssertTrue(try desk.focus(fields[0]) === editor)
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        desk.key(51, "\u{7f}")
        XCTAssertEqual(first, "ghbdt")
        XCTAssertEqual(second, "ghbdtn привет ")
        XCTAssertEqual(desk.selections, [1])
    }

    func testReturnToTheSameFieldAfterEditingAnotherStartsFresh() throws {
        let desk = Desk()
        var draft = ""
        let fields = desk.host(VStack {
            TextField("First", text: .init(get: { draft }, set: { draft = $0 })).switchLayoutOnTyping()
            TextField("Second", text: .constant(""))
        })
        try desk.focus(fields[0])
        desk.typeWord()
        try desk.focus(fields[1])
        let editor = try desk.focus(fields[0])
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        desk.key(49, " ")
        XCTAssertEqual(draft, "ghbdtn ")
        XCTAssertEqual(desk.selections, [])
    }

    func testMatchingCaretIsInsufficientWhenSomeoneElseChangedTheText() throws {
        let (desk, editor) = try composer()
        desk.typeWord()
        editor.string = "sample"
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        desk.key(49, " ")
        XCTAssertEqual(editor.string, "sample ")
        XCTAssertFalse(desk.session.canTakeBack)
        XCTAssertEqual(desk.selections, [])
    }

    func testMultibytePrefixAndTextAfterCaretSurvive() throws {
        let (desk, editor) = try composer()
        let prefix = "🇫🇷 "
        editor.string = prefix + "end"
        editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
        desk.typeWord()
        desk.key(49, " ")
        XCTAssertEqual(editor.string, prefix + "привет end")
        desk.key(51, "\u{7f}")
        XCTAssertEqual(editor.string, prefix + "ghbdtn end")
    }

    func testDisabledBlockedSecureInputOtherLayoutAndPausedSessionSeeNoKeys() throws {
        for mode in 0...4 {
            let (desk, editor) = try composer()
            switch mode {
            case 0: SwitchLocalEditor.active = nil
            case 1: desk.blocked = true
            case 2: desk.secure = true
            case 3: desk.layout = nil
            default: desk.session.destination = .paused
            }
            desk.typeWord()
            desk.key(49, " ")
            XCTAssertNil(desk.session.counts["keys"])
            XCTAssertEqual(editor.string, "ghbdtn ")
            XCTAssertEqual(desk.selections, [])
        }
    }

    func testUnmarkedFieldsAndSecureFieldsNeverEnterTheSession() throws {
        let desk = Desk()
        var plain = ""
        let fields = desk.host(VStack {
            TextField("Ordinary", text: .constant("")).switchLayoutOnTyping()
            TextField("Unmarked", text: Binding(get: { plain }, set: { plain = $0 }))
        })
        let unmarked = try desk.focus(XCTUnwrap(fields.last))
        desk.typeWord()
        desk.key(49, " ")
        XCTAssertEqual(unmarked.string, "ghbdtn ")
        let secure = NSSecureTextField(frame: .init(x: 0, y: 0, width: 200, height: 30))
        desk.window.contentView?.addSubview(secure)
        let fieldEditor = try desk.focus(secure)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: desk.window.windowNumber, context: nil, characters: "g", charactersIgnoringModifiers: "g",
            isARepeat: false, keyCode: 5))
        XCTAssertFalse(desk.router.handle(key, in: fieldEditor))
        XCTAssertNil(desk.session.counts["keys"])
        XCTAssertTrue(desk.selections.isEmpty)
    }

    func testMarkedTextAndSelectionsStayWithAppKit() throws {
        let (desk, editor) = try composer()
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: desk.window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
            isARepeat: false, keyCode: 49))
        editor.setMarkedText("仮", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertFalse(desk.router.handle(key))
        XCTAssertTrue(editor.hasMarkedText())
        editor.unmarkText()
        editor.setSelectedRange(NSRange(location: 0, length: 1))
        XCTAssertFalse(desk.router.handle(key))
        XCTAssertNil(desk.session.counts["keys"])
    }

    func testExceptionsAndManualFlip() throws {
        let (desk, editor) = try composer()
        desk.session.exceptions = ["ghbdtn"]
        desk.typeWord()
        desk.key(49, " ")
        XCTAssertEqual(editor.string, "ghbdtn ")
        desk.key(6, "Ω", .option)
        XCTAssertEqual(editor.string, "привет ")
        XCTAssertEqual(desk.selections, [1])
    }

    func testSessionNeverProcessesBothRoutes() throws {
        let (desk, _) = try composer()
        for code in [5, 4, 11, 2, 17, 45, 49] as [UInt16] {
            XCTAssertEqual(desk.session.keyDown(keyCode: code, modifiers: .init(), now: 1), .pass)
        }
        XCTAssertNil(desk.session.counts["keys"])
        desk.session.destination = .external
        for code in [5, 4, 11, 2, 17, 45] as [UInt16] {
            XCTAssertEqual(desk.session.keyDown(keyCode: code, modifiers: .init(), now: 1), .pass)
        }
        XCTAssertEqual(desk.session.keyDown(keyCode: 49, modifiers: .init(), now: 1).edit?.text, "привет ")
    }

    func testNonactivatingPanelWinsOnlyWhileItOwnsTheKeyboard() {
        for front in ["com.apple.Terminal", "com.apple.dt.Xcode", "com.apple.Passwords", "com.apple.ScreenSharing"] {
            XCTAssertEqual(LayoutSwitchController.destination(front: front, ownsKeyboard: false, otherSwitcher: false), .paused)
            XCTAssertEqual(LayoutSwitchController.destination(front: front, ownsKeyboard: true, otherSwitcher: false), .local)
        }
        XCTAssertEqual(LayoutSwitchController.destination(front: "com.apple.finder", ownsKeyboard: false, otherSwitcher: false), .external)
        XCTAssertEqual(LayoutSwitchController.destination(front: "com.apple.finder", ownsKeyboard: true, otherSwitcher: true), .paused)
    }

    func testHotkeyRecorderAndCasePromptKeepTheKeys() throws {
        let (desk, _) = try composer()
        let recorder = HotkeyRecordingSession<HoverTool>()
        recorder.start(.translate, current: nil, monitorsEvents: false) { _, _ in XCTFail() }
        defer { recorder.stop() }
        desk.typeWord()
        desk.key(49, " ")
        recorder.stop()
        let wasActive = AppState.shared.caseApprovalActive
        AppState.shared.caseApprovalActive = true
        defer { AppState.shared.caseApprovalActive = wasActive }
        desk.typeWord()
        desk.key(49, " ")
        XCTAssertNil(desk.session.counts["keys"])
        XCTAssertTrue(desk.selections.isEmpty)
    }

    func testCaseAndSwitchWordListAreNeverOptedIn() throws {
        let desk = Desk()
        var draft = ""
        let fields = desk.host(VStack {
            CaseApprovalMinutesField(value: 10, onChange: { _ in }, onEditingChange: { _ in }, onValidityChange: { _ in })
            IslandFillerInputField(text: Binding(get: { draft }, set: { draft = $0 }), isFocused: false, onSubmit: {})
        })
        XCTAssertEqual(fields.count, 2)
        try desk.focus(fields[0])
        desk.key(18, "1")
        try desk.focus(fields[1])
        desk.typeWord()
        desk.key(49, " ")
        XCTAssertEqual(draft, "ghbdtn ")
        XCTAssertNil(desk.session.counts["keys"])
    }

    func testNativeShotAndTryDropEditors() throws {
        _ = NSApplication.shared
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(containerSize: CGSize(width: 350, height: 100_000))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let shot = ScreenshotInlineTextView(frame: .zero, textContainer: container)
        shot.isRichText = false
        for editor in [shot, OnboardingTryTextView(frame: .zero)] as [NSTextView] {
            let desk = Desk()
            desk.window.contentView = editor
            try desk.focus(editor)
            desk.verifyCorrectionAndUndo(editor, binding: editor.string)
        }
    }

    func testRefusedReplacementLeavesTheSpaceToTheEditor() throws {
        let (desk, editor) = try composer()
        let refusing = RefusingDelegate()
        editor.delegate = refusing
        desk.typeWord()
        desk.key(49, " ")
        XCTAssertEqual(editor.string, "ghbdtn ")
        XCTAssertTrue(desk.selections.isEmpty)
        XCTAssertFalse(desk.session.canTakeBack)
        withExtendedLifetime(refusing) {}
    }

    private final class RefusingDelegate: NSObject, NSTextViewDelegate {
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange,
                      replacementString: String?) -> Bool { range.length == 0 }
    }
}
