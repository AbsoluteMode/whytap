import Foundation
import XCTest

@testable import Sidekey

private extension SentencePunctuation {
    func refine(_ words: [String], proposed: [String]?, lead: SentenceLead) -> [String]? {
        evaluate(words, proposed: proposed, lead: lead).words
    }
}

final class SentencePunctuationTests: XCTestCase {
    private typealias Desk = SwitchWritingTests.Desk

    // A ready predictor returning no model proposal isolates the incremental
    // rules and lets the input tests run without installing any weights.
    private func makePredictor() -> LocalWritingPredictor {
        let predictor = LocalWritingPredictor(budget: .seconds(2)) { { _, _, _, _ in nil } }
        predictor.setActive(true)
        for _ in 0..<200 where !predictor.ready { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertTrue(predictor.ready)
        return predictor
    }

    func testAddressesHaveToBeDistinguishableFromRecipientsAndOrdinarySubjects() {
        let rules = SentencePunctuation(useEnglishTags: false)
        for (input, expected) in [
            ("Спасибо Андрей", "Спасибо, Андрей"), ("Спасибо Андрею", "Спасибо Андрею"),
            ("Спасибо за помощь", "Спасибо за помощь"), ("Спасибо всем", "Спасибо всем"),
            ("Лена проверь документ", "Лена, проверь документ"), ("Лена отправила отчёт", "Лена отправила отчёт"),
            ("Друзья прислали фото", "Друзья прислали фото"), ("Утром открой окно", "Утром открой окно"),
            ("Здравствуйте подскажите", "Здравствуйте, подскажите"),
            ("Добрый день у", "Добрый день у"), ("Добрый день у нас", "Добрый день, у нас"),
            ("Здравствуйте ещё раз", "Здравствуйте ещё раз"), ("Девочки пришли домой", "Девочки пришли домой"),
            ("Привет Катя", "Привет, Катя"), ("Привет Катя2", "Привет Катя2"),
            ("Спасибо, Иван за помощь", "Спасибо, Иван, за помощь"),
            ("Good morning everyone!", "Good morning, everyone!"), ("Thanks for helping", "Thanks for helping"),
            ("Hello there", "Hello there"), ("Thanks Amy", "Thanks Amy"), ("Hello Kitty", "Hello Kitty"),
            ("Thanks, team for this", "Thanks, team, for this"),
        ] {
            let words = input.components(separatedBy: " ")
            let result = rules.refine(words, proposed: nil, lead: .start) ?? words
            XCTAssertEqual(result.joined(separator: " "), expected, input)
        }
    }

    func testLiteralDativeAndQuestionAfterAnAddressNeedDifferentContinuations() {
        let rules = SentencePunctuation(useEnglishTags: false)
        for verb in ["привыкли", "привыкаешь", "стремятся"] {
            let input = ["К", "счастью", verb, "быстро"]
            XCTAssertNil(rules.refine(input, proposed: ["К", "счастью,", verb, "быстро"], lead: .start))
        }
        XCTAssertEqual(rules.refine(["К", "счастью", "мы"], proposed: nil, lead: .start),
                       ["К", "счастью,", "мы"])
        XCTAssertEqual(rules.refine(["Team", "could", "you"], proposed: nil, lead: .start),
                       ["Team,", "could", "you"])
        XCTAssertNil(rules.refine(["Team", "could", "win"], proposed: nil, lead: .start))
    }

    func testActualInitialPhraseAndExceptionsToModelProposals() {
        let rules = SentencePunctuation(useEnglishTags: false)
        XCTAssertEqual(rules.refine(["However", "I"], proposed: nil, lead: .start), ["However,", "I"])
        XCTAssertNil(rules.refine(["However", "I"], proposed: nil, lead: .other))
        XCTAssertEqual(rules.refine(["left.", "However", "I"], proposed: nil, lead: .other),
                       ["left.", "However,", "I"])
        XCTAssertEqual(rules.refine(["Спасибо", "Иван"], proposed: ["Спасибо", "Иван"], lead: .start),
                       ["Спасибо,", "Иван"])
        for (input, speculative) in [
            ("However hard I", "However, hard I"), ("However difficult this", "However, difficult this"),
            ("However you", "However, you"), ("However you look", "However, you look"),
            ("By the way he", "By the way, he"), ("In addition to", "In addition, to"),
            ("topic of course", "topic, of course"), ("Привет от Оли", "Привет, от Оли"),
            ("К счастью нужно", "К счастью, нужно"), ("К счастью нужно привыкнуть", "К счастью, нужно привыкнуть"),
            ("Если нужно то", "Если нужно, то"), ("Если нужно то же", "Если нужно, то же"),
            ("Если нет ошибок", "Если нет, ошибок"),
        ] {
            XCTAssertNil(rules.refine(input.components(separatedBy: " "),
                                      proposed: speculative.components(separatedBy: " "), lead: .start), input)
        }
        XCTAssertEqual(rules.refine(["However", "hard", "teh"],
                                    proposed: ["However,", "hard", "the"], lead: .start),
                       ["However", "hard", "the"])
        XCTAssertNil(rules.refine(["Однако,", "мы"], proposed: nil, lead: .start))
        XCTAssertNil(rules.refine(["However,", "I"], proposed: nil, lead: .start))
    }

    func testAnExceptionOnlyVetoesItsOwnConstruction() {
        let rules = SentencePunctuation(useEnglishTags: false)
        for (input, punctuation) in [
            ("Moreover many", "Moreover, many"), ("For example some", "For example, some"),
            ("However having driven", "However, having driven"), ("However I've read", "However, I've read"),
            ("Если это так то", "Если это так, то"), ("Здравствуйте мне хочется", "Здравствуйте, мне хочется"),
        ] {
            let proposed = punctuation.components(separatedBy: " ")
            XCTAssertEqual(rules.refine(input.components(separatedBy: " "), proposed: proposed, lead: .start),
                           proposed, input)
        }
        XCTAssertNil(rules.refine(["However", "many"], proposed: ["However,", "many"], lead: .start))
        XCTAssertNil(rules.refine(["Спасибо", "вам"], proposed: ["Спасибо,", "вам"], lead: .start))
    }

    func testDependentClauseCarriesNoTextAndRetiresAtPunctuation() {
        var lead = SentenceLead.start
        for term in ["If", "you", "have", "finished"] { lead.retire(term) }
        XCTAssertEqual(lead, .dependent)
        lead.retire("it,")
        XCTAssertEqual(lead, .other)
        lead.retire("today.")
        XCTAssertEqual(lead, .start)
        lead.retire("Если")
        XCTAssertEqual(lead, .dependent)
        lead.retire("вчера:")
        XCTAssertEqual(lead, .other)
        let rules = SentencePunctuation(useEnglishTags: false)
        XCTAssertNil(rules.refine(["any", "questions", "please"], proposed: nil, lead: .dependent))
        let tail = ["any", "questions", "please", "call"]
        XCTAssertNil(rules.refine(tail, proposed: nil, lead: .dependent))
        XCTAssertNil(rules.refine(["the", "Australian", "Open", "the"], proposed: nil, lead: .dependent))
        XCTAssertNil(rules.refine(["I", "had", "known", "it"], proposed: nil, lead: .dependent))
        let noErrors = ["отчёте", "нет", "новых", "ошибок"]
        let premature = ["отчёте", "нет,", "новых", "ошибок"]
        XCTAssertNil(rules.refine(noErrors, proposed: premature, lead: .dependent))
        XCTAssertEqual(rules.refine(noErrors, proposed: premature, lead: .other), premature)
        XCTAssertNil(rules.refine(tail, proposed: nil, lead: .other))
        XCTAssertNil(rules.refine(["asks", "whether", "it", "is"], proposed: nil, lead: .dependent))
        XCTAssertNil(rules.refine(["next,", "questions", "please", "call"], proposed: nil, lead: .dependent))
        XCTAssertNil(rules.refine(["Если", "тест", "прошёл", "проверь", "отчёт"], proposed: nil, lead: .start))
    }

    func testSameWindowAppliesTogglesAndSingleUndo() throws {
        let predictor = makePredictor()
        defer { predictor.setActive(false) }
        for mask: UInt8 in 0...7 {
            let flags = TypeHelperOptions(rawValue: mask)
            let desk = Desk(1, typos: flags.contains(.typos), punctuation: flags.contains(.punctuation),
                            predictor: predictor)
            desk.session.automaticLayout = flags.contains(.layout)
            try desk.type("Привет Катя ")
            if flags.contains(.punctuation) {
                XCTAssertEqual(desk.text, "Привет, Катя ")
                XCTAssertEqual(desk.statuses.last?.action, .correction(.punctuation))
                desk.key(51)
                XCTAssertEqual(desk.text, "Привет Катя ")
                XCTAssertEqual(desk.statuses.last?.action, .undo)
            } else {
                XCTAssertEqual(desk.text, "Привет Катя ")
                XCTAssertTrue(desk.edits.isEmpty)
            }
            XCTAssertTrue(desk.selections.isEmpty)
        }
    }

    func testTypingWaitsOneMoreWordAndDoesNotCrossCommandsOrExceptions() throws {
        let predictor = makePredictor()
        defer { predictor.setActive(false) }
        let desk = Desk(0, typos: false, predictor: predictor)
        desk.session.automaticLayout = false
        try desk.type("However we ")
        XCTAssertTrue(desk.edits.isEmpty)
        try desk.type("should ")
        XCTAssertEqual(desk.text, "However, we should ")
        XCTAssertEqual(desk.edits.count, 1)
        XCTAssertEqual(desk.statuses.last?.action, .correction(.punctuation))
        desk.key(51)
        XCTAssertEqual(desk.text, "However we should ")
        for (text, language, exceptions) in [
            ("git commit -m However I agree ", 0, []), ("If I ask whether it is ready ", 0, []),
            ("Hello World is a title ", 0, []), ("However I agree ", 0, ["however"]),
            ("Привет Катя ", 1, ["катя"]), ("Привет Катя ", 1, ["привет"]),
        ] {
            let plain = Desk(language, typos: false, predictor: predictor)
            plain.session.automaticLayout = false
            plain.session.exceptions = Set(exceptions)
            try plain.type(text)
            XCTAssertEqual(plain.text, text)
        }
    }

    func testInterruptedTypingResetsOpeningAndReturnDoesNotAddNewEdits() throws {
        let predictor = makePredictor()
        defer { predictor.setActive(false) }
        for mode in 0..<3 {
            let desk = Desk(0, typos: false, predictor: predictor)
            desk.session.automaticLayout = false
            try desk.type("However we ")
            if mode == 0 { desk.session.forget() }
            if mode == 1 { desk.key(49) }
            if mode == 2 { desk.key(36) }
            try desk.type("should ")
            XCTAssertTrue(desk.edits.isEmpty, "mode \(mode)")
        }
        let submit = Desk(1, typos: false, predictor: predictor)
        try submit.type("Привет Катя")
        submit.key(36)
        XCTAssertTrue(submit.edits.isEmpty)
        XCTAssertFalse(submit.session.canTakeBack)
    }
}
