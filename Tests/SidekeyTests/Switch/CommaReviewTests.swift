import Foundation
import WhytapWriting
import XCTest

@testable import Sidekey

final class CommaReviewTests: XCTestCase {
    private typealias Desk = SwitchWritingTests.Desk

    private final class Stub: WritingPredictor {
        var ready = false
        var seen: [WritingRequest] = []
        var answer: (WritingRequest) -> WritingPrediction = { _ in WritingPrediction() }

        func setActive(_ active: Bool, punctuation: Bool) { ready = active }
        func isCommand(_ prefix: String) -> Bool { LiveWritingModel.isCommand(prefix) }
        func predict(_ request: WritingRequest) -> WritingPrediction {
            seen.append(request)
            return answer(request)
        }
    }

    func testAmbiguousRuleWaitsForTheNextWordWithEitherSpellingSetting() throws {
        for typos in [false, true] {
            for (suffix, result) in [
                ("угодно ", "Он мог сказать что угодно "),
                ("попало ", "Он мог сказать что попало "),
                ("был занят ", "Он мог сказать, что был занят "),
            ] {
                let stub = Stub()
                stub.answer = { request in
                    let age = request.context.count - 3
                    var scores = [Float](repeating: 0, count: 4)
                    if (1...4).contains(age) { scores[age - 1] = 1 }
                    return WritingPrediction(scores: scores)
                }
                let desk = Desk(1, typos: typos, predictor: stub)
                try desk.type("Он мог сказать что ")
                XCTAssertTrue(desk.edits.isEmpty)
                try desk.type(suffix)
                XCTAssertEqual(desk.text, result)
            }
        }
    }

    func testReadTwelveWordsButReconsiderOnlyFourGapsAndUndoTheExactChange() throws {
        let stub = Stub()
        stub.answer = { request in
            guard request.context.last == "work" else { return WritingPrediction() }
            return WritingPrediction(scores: [0, 0, 0, 0.99, 1])
        }
        let desk = Desk(0, typos: false, predictor: stub)
        desk.session.automaticLayout = false
        let phrase = "I think the project will be ready very soon but we must work "
        try desk.type(phrase)
        XCTAssertEqual(stub.seen.last?.context.count, 12)
        XCTAssertEqual(stub.seen.last?.words, ["but", "we", "must", "work"])
        XCTAssertTrue(stub.seen.allSatisfy { $0.words.count <= 4 && $0.context.count <= 12 })
        XCTAssertEqual(desk.text, "I think the project will be ready very soon, but we must work ")
        XCTAssertEqual(desk.edits.count, 1)
        desk.key(51)
        XCTAssertEqual(desk.text, phrase)
        stub.seen.removeAll()
        try desk.type("today again ")
        XCTAssertEqual(stub.seen.last?.context, ["today", "again"])
        XCTAssertEqual(desk.text, phrase + "today again ")
    }

    func testOnlyConfirmedUnblockedConjunctionsCanUseTheFifthGap() {
        for (left, link, gap, blocked, wanted) in [
            ("дверь", "и", 5, false, "дверь,"), ("дверь", "или", 5, false, "дверь,"),
            ("дверь", "и", 5, true, "дверь"), ("дверь", "и", 6, false, "дверь"),
            ("дверь", "но", 5, false, "дверь"), ("дверь,", "и", 5, false, "дверь,"),
            ("«Дом»", "и", 5, true, "«Дом»"), ("«Дом»", "и", 5, false, "«Дом»,"), ("fn(a)", "и", 5, false, "fn(a)"),
        ] {
            var review = CommaReview()
            let tokens = [left, link, "тут", "же", "зазвонил", "телефон", "соседа"]
            for age in 1...gap {
                let words = Array(tokens.prefix(age + 1))
                var proposal = words
                var prediction = WritingPrediction(scores: [0, 0, 0, 0])
                if age == 1 && blocked { prediction.vetoed = [0] }
                if age == gap { prediction.clauseGaps = [gap] }
                review.reconsider(words, prediction: prediction, deferredRule: false, proposed: &proposal)
                XCTAssertEqual(proposal.first, age == gap ? wanted : left)
                XCTAssertEqual(proposal.dropFirst(), words.dropFirst())
            }
        }
    }

    func testScoreAloneCannotSplitCoordinatedWords() {
        for link in ["и", "или"] {
            var review = CommaReview()
            let tokens = ["хлеб", link, "молоко"]
            for count in 2...tokens.count {
                let words = Array(tokens.prefix(count))
                var proposal = words
                proposal[0] += ","
                var scores = [Float](repeating: 0, count: 4)
                scores[count - 2] = 1
                review.reconsider(words, prediction: WritingPrediction(scores: scores),
                                  deferredRule: false, proposed: &proposal)
                XCTAssertEqual(proposal, words)
            }
        }
    }

    func testClosedFragmentsAreReadOnlyAndLimitedToSimpleTitlesOrScores() throws {
        for word in ["«Пуск»", "ответ»", "„снова“", "“пример”", "(вчера)", "дома)", "16:1", "18:30"] {
            XCTAssertTrue(WritingWindow.closedFragment(word), word)
        }
        for word in ["fn(x)", "x[slot]", "«Да!»", "тест),", "ID_1:1", "1234:0", "1:2:3", "a:12",
                     "https://a.ru", "a/b)", "0:", "«слово", "текст.", "0", "«»"] {
            XCTAssertFalse(WritingWindow.closedFragment(word), word)
        }

        let stub = Stub()
        stub.answer = { request in
            guard request.words == ["(вчера)", "но", "он"] else { return WritingPrediction() }
            return WritingPrediction(words: ["(вчера),", "но", "он"])
        }
        for mode in 0..<5 {
            let desk = Desk(1, typos: false, punctuation: mode != 1, predictor: stub)
            try desk.type("Мы пришли (вчера) ")
            switch mode {
            case 2: desk.session.exceptions = ["вчера"]
            case 3: desk.session.forget()
            case 4: desk.session.rejectedEdit(restoring: 1)
            default: break
            }
            try desk.type("но он ")
            XCTAssertEqual(desk.text, mode == 0 ? "Мы пришли (вчера), но он " : "Мы пришли (вчера) но он ")
        }
    }

    func testLateConfidenceNeedsSupportAndCannotWithdrawOrDuplicateManualPunctuation() throws {
        for (initial, final, expected) in [
            ("one two three four ", Float(0.91), "one, two three four "),
            ("one, two three four ", Float(0), "one, two three four "),
            ("one, two three four ", Float(1), "one, two three four "),
        ] {
            let stub = Stub()
            stub.answer = { r in
                switch r.context.count {
                case 2: return WritingPrediction(scores: [0.82])
                case 4: return WritingPrediction(scores: [0, 0, final])
                default: return WritingPrediction()
                }
            }
            let desk = Desk(0, typos: false, predictor: stub)
            desk.session.automaticLayout = false
            try desk.type(initial)
            XCTAssertEqual(desk.text, expected)
            XCTAssertEqual(desk.edits.count, initial == expected ? 0 : 1)
        }
    }

    func testARejectedOrStaleProposalMayNotDeleteATypedComma() throws {
        let stub = Stub()
        stub.answer = { r in
            WritingPrediction(words: r.words.map { $0.replacingOccurrences(of: ",", with: "") })
        }
        for spelling in [false, true] {
            let desk = Desk(1, typos: spelling, predictor: stub)
            try desk.type("Он мог сказать, что угодно ")
            XCTAssertEqual(desk.text, "Он мог сказать, что угодно ")
            XCTAssertTrue(desk.edits.isEmpty)
        }
    }

    func testDisablingPunctuationSuppressesAllContextRequests() throws {
        let stub = Stub()
        let desk = Desk(1, punctuation: false, predictor: stub)
        try desk.type("Я думаю что это важно ")
        XCTAssertEqual(desk.text, "Я думаю что это важно ")
        XCTAssertTrue(stub.seen.allSatisfy { !$0.commas && $0.context.isEmpty })
    }

    func testPendingRuleDoesNotSurviveAnInterruption() throws {
        for interruption in 0..<7 {
            let stub = Stub()
            let desk = Desk(1, typos: false, predictor: stub)
            try desk.type("Я думаю что ")
            XCTAssertTrue(desk.edits.isEmpty)
            switch interruption {
            case 0: desk.session.forget()
            case 1: desk.key(49)
            case 2: desk.key(51)
            case 3: desk.key(36)
            case 4: desk.session.rejectedEdit(restoring: 1)
            case 5: desk.session.exceptions = ["думаю"]
            default: desk.session.writing?.punctuation = false
            }
            try desk.type("это важно ")
            XCTAssertFalse(desk.text.contains(","), "interruption \(interruption)")
        }
    }

    func testBusyContextWorkerDoesNotDelayTheSpellerOrEditTheNextRequest() {
        let entered = expectation(description: "A context request ran")
        let done = expectation(description: "Late response was discarded")
        let gate = DispatchSemaphore(value: 0)
        let predictor = LocalWritingPredictor(budget: .milliseconds(25), loadContext: {
            { words in
                XCTAssertEqual(words, ["can", "wait"])
                entered.fulfill()
                _ = gate.wait(timeout: .now() + 2)
                done.fulfill()
                return ([1], [1])
            }
        }, load: { { words, _, _, _ in words == ["the", "teh"] ? ["the", "the"] : nil } })
        predictor.setActive(true)
        for _ in 0..<200 where !predictor.ready || !predictor.contextReady { Thread.sleep(forTimeInterval: 0.005) }
        let first = predictor.predict(WritingRequest(words: ["can", "wait"], spelling: false, revisit: false,
                                                     commas: true, context: ["can", "wait"]))
        XCTAssertTrue(first.scores.isEmpty && first.clauseGaps.isEmpty)
        wait(for: [entered], timeout: 1)
        let second = predictor.predict(WritingRequest(words: ["the", "teh"], spelling: true, revisit: false,
                                                      commas: true, context: ["the", "teh"]))
        XCTAssertEqual(second.words, ["the", "the"])
        XCTAssertTrue(second.scores.isEmpty && second.clauseGaps.isEmpty)
        gate.signal()
        wait(for: [done], timeout: 1)
        predictor.setActive(false)
        XCTAssertFalse(predictor.contextReady)
    }

    func testASecondSubjectIsDifferentFromAnObjectOrSharedCondition() {
        let rules = ClausePunctuation(roles: [
            "нажал": 130, "открыл": 130, "открылось": 518, "меню": 577, "зависнет": 38,
            "перезапусти": 2048, "кнопку": 0, "вызвал": 130,
        ])
        for (phrase, gaps) in [
            ("Я нажал кнопку и открылось", Set<Int>()),
            ("Я нажал кнопку и открылось меню", [3]),
            ("Я нажал кнопку и открыл меню", []),
            ("Я нажал кнопку, и открылось меню", []),
            ("Я нажал кнопку. И открылось меню", []),
            ("Если я нажал кнопку и открылось меню", []),
            ("Если он зависнет то перезапусти", [2]),
            ("Если он зависнет перезапусти", [1]),
        ] {
            XCTAssertEqual(rules.confirmed(phrase.components(separatedBy: " ")), gaps, phrase)
        }
    }

    func testTrailingMarkersAndCommandsDoNotProvidePreviousSentenceEvidence() {
        XCTAssertEqual(CommaReview.input(["one", "two?", "three", "four"]), ["three", "four"])
        XCTAssertEqual(CommaReview.input(["one", "two;", "three", "four"]), ["one", "two", "three", "four"])
        XCTAssertEqual(CommaReview.input(["one", "https://example.org", "three", "four"]), ["three", "four"])
        XCTAssertEqual(CommaReview.input(["one", "two!", "three"]), [])
    }

    func testTurningOffPunctuationWhileLoadingDoesNotDisableSpellingOrReenableContext() {
        let gate = DispatchSemaphore(value: 0)
        let starting = expectation(description: "Loading")
        let finished = expectation(description: "Completed old load")
        let predictor = LocalWritingPredictor(budget: .seconds(1), loadContext: {
            starting.fulfill()
            _ = gate.wait(timeout: .now() + 2)
            finished.fulfill()
            return { _ in ([1], []) }
        }, load: { { _, _, _, _ in nil } })
        predictor.setActive(true)
        wait(for: [starting], timeout: 1)
        predictor.setActive(true, punctuation: false)
        gate.signal()
        wait(for: [finished], timeout: 1)
        for _ in 0..<200 where !predictor.ready { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertTrue(predictor.ready)
        XCTAssertFalse(predictor.contextReady)
        predictor.setActive(false)
    }

    func testAQuantityAndAComparisonDivergeOnlyAfterThePreposition() {
        for (term, expected) in [("два", "меньше"), ("мае", "меньше,")] {
            var review = CommaReview()
            let words = ["меньше", "чем", "в", term]
            for count in 2...4 {
                let input = Array(words.prefix(count))
                var proposal = input
                var scores = [Float](repeating: 0, count: 4)
                scores[count - 2] = 1
                review.reconsider(input, prediction: WritingPrediction(scores: scores),
                                  deferredRule: false, proposed: &proposal)
                XCTAssertEqual(proposal[0], count == 4 ? expected : "меньше")
            }
        }
    }

    func testCompletingAnIntroPreservesTheOpeningMarkAndAvoidsSplittingParticles() {
        let rules = SentencePunctuation(useEnglishTags: false)
        let intro = rules.evaluate(["Он,", "конечно", "всё"], proposed: nil, lead: .start)
        XCTAssertEqual(intro.words, ["Он,", "конечно,", "всё"])
        XCTAssertNil(rules.evaluate(["Он,", "конечно", "же"], proposed: nil, lead: .start).words)
    }

    func testDamagedContextFolderIsRejected() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try ContextCommaModel(directory: url))
        try FileManager.default.createSymbolicLink(at: url.appendingPathComponent("Context.mlmodelc"),
                                                   withDestinationURL: url)
        XCTAssertThrowsError(try ContextCommaModel(directory: url))
    }
}
