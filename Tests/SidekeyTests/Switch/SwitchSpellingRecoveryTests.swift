import XCTest
@testable import Sidekey

final class SwitchSpellingRecoveryTests: XCTestCase {
    private typealias Desk = SwitchWritingTests.Desk

    func testKeyboardSearchNeedsTwoPlausibleSlipsAndRejectsForeignKeys() throws {
        let english = try XCTUnwrap(SwitchSessionTests.models[0].modernForms)
        let russian = try XCTUnwrap(SwitchSessionTests.models[1].modernForms)
        for (forms, input, target) in [
            (english, "comupetr", "computer"), (russian, "клаиватруа", "клавиатура"),
        ] {
            let hits = forms.nearby(input).filter { $0.word == target }
            XCTAssertEqual(hits.count, 1)
            XCTAssertFalse(try XCTUnwrap(hits.first).isSingle)
            XCTAssertTrue(forms.canSuggest(target))
        }
        XCTAssertTrue(english.nearby("cоmputer").isEmpty) // Cyrillic о
        XCTAssertTrue(russian.nearby("привет!").isEmpty)
        XCTAssertTrue(english.nearby(String(repeating: "a", count: 19)).isEmpty)
        XCTAssertFalse(english.nearby("xmupetr").contains { $0.word == "computer" })
        let noDictionary = LayoutLanguageModel(tsv: "T\tlatin\t10")
        XCTAssertNil(SpellingRecovery.corrected("comupetr", model: noDictionary))
        XCTAssertNil(SpellingRecovery.joined("tom", "orrow", model: noDictionary))
    }

    func testDistantKeysCanOnlyBlockACorrection() throws {
        let model = SwitchSessionTests.models[0]
        let english = try XCTUnwrap(model.modernForms)
        XCTAssertTrue(english.nearby("gorjous").contains { $0.word == "glorious" })
        XCTAssertFalse(english.nearby("gorjous").contains { $0.word == "gorgeous" })
        XCTAssertTrue(english.nearby("gorjous", includingDistantPairs: true).contains {
            $0.word == "gorgeous" && $0.isDistantPair
        })
        for ambiguous in ["gorjous", "poytrey", "economce", "exicets", "rejeion", "favoerable"] {
            XCTAssertNil(SpellingRecovery.corrected(ambiguous, model: model), ambiguous)
        }
        XCTAssertNil(SpellingRecovery.joined("specific", "ations", model: model))
    }

    func testOneWrongKeyRequiresAnUnambiguousReading() throws {
        let russian = SwitchSessionTests.models[1]
        let forms = try XCTUnwrap(russian.modernForms)
        let hits = forms.nearby("дикровка").filter { $0.isNeighbour && russian.russianForms?.canSuggest($0.word) == true }
        XCTAssertEqual(hits.map(\.word), ["диктовка"])
        XCTAssertTrue(SpellingWordForms.adjacent("р", "т"))
        for (language, input, expected) in [
            (1, "дикровка!", "диктовка!"), (1, "бобавь", "добавь"), (0, "conpatibility", "compatibility"),
            (0, "itselv", "itself"), (1, "колл ективами", "коллективами"),
        ] {
            let desk = Desk(language, punctuation: false)
            desk.session.automaticLayout = false
            try desk.type(input + " ")
            XCTAssertEqual(desk.text, expected + " ", input)
            XCTAssertEqual(desk.statuses.last?.action, .correction(.typos))
            desk.key(SwitchSession.backspaceKey)
            XCTAssertEqual(desk.text, input + " ", input)
        }
        for word in ["английсктм", "качарь", "юесплатны", "ириезд", "орудия"] {
            XCTAssertNil(SpellingRecovery.corrected(word, model: russian), word)
        }
        let english = SwitchSessionTests.models[0]
        for word in ["rheological", "adgere", "proyects", "visualisation"] {
            XCTAssertNil(SpellingRecovery.corrected(word, model: english), word)
        }
    }

    func testProtectedNamesCanPreventATwoSlipGuess() throws {
        let english = SwitchSessionTests.models[0]
        let forms = try XCTUnwrap(english.modernForms)
        XCTAssertTrue(forms.contains("kipling"))
        XCTAssertFalse(forms.canSuggest("kipling"))
        XCTAssertTrue(forms.nearby("kkpling").contains { $0.isNeighbour && $0.word == "kipling" })
        for typed in ["kkpling", "balnhce", "vrezion"] {
            XCTAssertNil(SpellingRecovery.corrected(typed, model: english), typed)
        }
        XCTAssertNil(SpellingRecovery.corrected("симронва", model: SwitchSessionTests.models[1]))
    }

    func testTheNextUndoKeepsAnEarlierJoinedWord() throws {
        let desk = Desk(0, punctuation: false)
        desk.session.automaticLayout = false
        try desk.type("see you tom orrow teh ")
        XCTAssertEqual(desk.text, "see you tomorrow the ")
        desk.key(SwitchSession.backspaceKey)
        XCTAssertEqual(desk.text, "see you tomorrow teh ")
    }

    func testADenseGraphNeverPromotesTheFirstPartialResult() throws {
        // Six levels, 26 edges each. Siblings share the entire suffix.
        var graph = Data("WEF1".utf8)
        func append(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { graph.append(contentsOf: $0) }
        }
        append(3 + 5 * 26)
        append(308_915_776) // 26^6
        for level in 0..<6 {
            let next: UInt32 = level == 0 ? 0x40 : UInt32(3 + (level - 1) * 26) << 8
            for key in UInt32(0)..<26 {
                append(next | key | (key == 25 ? 0x80 : 0))
            }
        }
        let forms = try XCTUnwrap(SpellingWordForms(graph, script: .latin))
        XCTAssertTrue(forms.canSuggest("qwerty"))
        XCTAssertTrue(forms.nearby("qwerty", includingDistantPairs: true).isEmpty)
    }

    func testCorrectionsKeepTheKeyboardAndMarksAndUndoInOneStep() throws {
        for (layout, typed, expected) in [
            (1, "клаиватруа", "клавиатура"), (1, "исрпавленеи", "исправление"),
            (1, "Клаиватруа", "Клавиатура"), (0, "Comupetr", "Computer"),
            (1, "напиши сооб щение?!", "напиши сообщение?!"), (1, "Пожа луйста!", "Пожалуйста!"),
            (0, "comupetr", "computer"), (0, "reciever!", "receiver!"),
            (0, "recomend", "recommend"), (0, "see you tom orrow", "see you tomorrow"),
        ] {
            for all in [false, true] {
                let desk = Desk(layout, punctuation: all)
                desk.session.automaticLayout = all
                try desk.type(typed + " ")
                XCTAssertEqual(desk.text, expected + " ", typed)
                XCTAssertEqual(desk.edits.count, 1, typed)
                XCTAssertTrue(desk.selections.isEmpty, typed)
                XCTAssertEqual(desk.statuses.last?.action, .correction(.typos), typed)
                desk.key(SwitchSession.backspaceKey)
                XCTAssertEqual(desk.text, typed + " ", typed)
                XCTAssertEqual(desk.statuses.last?.action, .undo, typed)
            }
        }
    }

    func testJoinDeletesOnlyTheSuffixAndRespectsTheWholeUndo() throws {
        let desk = Desk(0, punctuation: false)
        desk.session.automaticLayout = false
        try desk.type("tom orrow ")
        XCTAssertEqual(desk.edits.last?.original, " orrow")
        XCTAssertEqual(desk.edits.last?.text, "orrow ")
        desk.key(SwitchSession.backspaceKey)
        try desk.type("tom orrow ")
        XCTAssertEqual(desk.text, "tom orrow tom orrow ")
        desk.session.forget()
        try desk.type("tom orrow ")
        XCTAssertEqual(desk.text, "tom orrow tom orrow tomorrow ")

        // There is also a plausible one-letter repair of the last part.
        // An undo must block both changes, including without the predictor.
        let russian = Desk(1, punctuation: false)
        russian.session.automaticLayout = false
        try russian.type("пров ерка ")
        XCTAssertEqual(russian.text, "проверка ")
        russian.key(SwitchSession.backspaceKey)
        try russian.type("пров ерка ")
        XCTAssertEqual(russian.text, "пров ерка пров ерка ")
    }

    func testTheFirstFragmentMustStillBePresentAndUnprotected() throws {
        for exceptions: Set<String> in [["сооб"], ["щение"], ["сооб щение"], ["сообщение"]] {
            let desk = Desk(1, punctuation: false)
            desk.session.exceptions = exceptions
            try desk.type("сооб щение ")
            XCTAssertEqual(desk.text, "сооб щение ", String(describing: exceptions))
        }
        let fresh = Desk(1, punctuation: false)
        try fresh.type("сооб ")
        fresh.session.forget()
        try fresh.type("щение ")
        XCTAssertTrue(fresh.edits.isEmpty)
        for text in ["сооб  щение ", "сооб, щение ", "сооб Щение "] {
            let desk = Desk(1, punctuation: false)
            try desk.type(text)
            XCTAssertEqual(desk.text, text)
        }
    }

    func testRealWordsTechnicalTermsAndAmbiguousReadingsSurvive() throws {
        for (language, inputs) in [
            (0, ["key board", "in put", "some time", "can not", "Whytap", "axisymmetric",
                 "worksafe", "crossfade", "asbolite", "curvulate", "TypeHelper", "comupetr.com", "comupetr@host.com", "ComuPetr", "Reciever", "pecuial", "reserntly"]),
            (1, ["по этому", "сего дня", "на счет", "коммит", "раскладка", "позвонимши",
                 "оппчтка", "настрйки", "напсать", "пкрелать", "созвшниися"]),
        ] {
            for typed in inputs {
                let desk = Desk(language, punctuation: false)
                desk.session.automaticLayout = false
                try desk.type(typed + " ")
                XCTAssertEqual(desk.text, typed + " ", typed)
            }
        }
    }

    func testNoNewEditsOnSubmitOrWithoutFixTypos() throws {
        for (layout, input) in [(1, "сооб щение"), (1, "клаиватруа"), (0, "comupetr")] {
            let submit = Desk(layout, punctuation: false)
            submit.session.automaticLayout = false
            try submit.type(input)
            let result = submit.session.keyDown(keyCode: 36, modifiers: .init(), now: submit.time + 0.1)
            XCTAssertFalse(result.swallow)
            XCTAssertNil(result.edit)
            for punctuation in [false, true] {
                let desk = Desk(layout, typos: false, punctuation: punctuation)
                desk.session.automaticLayout = false
                try desk.type(input + " ")
                XCTAssertTrue(desk.edits.isEmpty, input)
            }
        }
    }

    func testOptionalPredictorDoesNotReinterpretTheEditOrACommand() throws {
        let model = try LocalWritingTests.localFixture()
        for (language, input, output) in [
            (0, "tom orrow", "tomorrow"), (1, "сооб щение!", "сообщение!"),
            (1, "клаиватруа", "клавиатура"), (0, "comupetr", "computer"),
            (1, "дикровка", "диктовка"), (0, "conpatibility", "compatibility"),
        ] {
            let desk = Desk(language, predictor: model)
            try desk.type(input + " ")
            XCTAssertEqual(desk.text, output + " ")
            desk.key(SwitchSession.backspaceKey)
            try desk.type(input + " ")
            XCTAssertEqual(desk.text, input + " " + input + " ")
        }
        let pair = Desk(0, punctuation: false, predictor: model)
        pair.session.automaticLayout = false
        try pair.type("the specific ations outlined ")
        XCTAssertEqual(pair.text, "the specific actions outlined ")
        let name = Desk(0, punctuation: false, predictor: model)
        name.session.automaticLayout = false
        try name.type("kkpling ")
        XCTAssertEqual(name.text, "kipling ")
        let command = Desk(0, predictor: model)
        try command.type("git commit -m comupetr tom orrow ")
        XCTAssertTrue(command.edits.isEmpty)
    }
}
