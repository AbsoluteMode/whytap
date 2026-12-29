import Foundation
import WhytapWriting
import XCTest

@testable import Sidekey

final class LocalWritingTests: XCTestCase {
    private typealias Desk = SwitchWritingTests.Desk

    private final class Stub: WritingPredictor {
        var ready = false
        var calls: [[String]] = []
        var result: ([String], Bool, Bool, Bool) -> [String]? = { _, _, _, _ in nil }
        func setActive(_ active: Bool, punctuation: Bool) { ready = active }
        func isCommand(_ prefix: String) -> Bool { LiveWritingModel.isCommand(prefix) }
        func predict(_ request: WritingRequest) -> WritingPrediction {
            calls.append(request.words)
            return WritingPrediction(words: result(request.words, request.spelling, request.revisit, request.commas))
        }
    }

    func testOnlyAnEnabledKindOfChangeSurvivesAndUndoRestoresTheExactSuffix() throws {
        for mask: UInt8 in 0...7 {
            let options = TypeHelperOptions(rawValue: mask)
            let stub = Stub()
            stub.result = { words, _, _, _ in
                if words == ["Я", "дома", "а", "ты"] { return ["Я", "дома,", "а", "ты"] }
                return nil
            }
            let desk = Desk(
                1, typos: options.contains(.typos), punctuation: options.contains(.punctuation),
                predictor: stub)
            desk.session.automaticLayout = options.contains(.layout)
            try desk.type("Я дома а ты ")
            if options.contains(.punctuation) {
                XCTAssertEqual(desk.text, "Я дома, а ты ")
                XCTAssertEqual(desk.edits.last?.original, " а ты")
                XCTAssertEqual(desk.statuses.last?.action, .correction(.punctuation))
                desk.key(51)
                XCTAssertEqual(desk.text, "Я дома а ты ")
                try desk.type("Я дома а ты ")
                XCTAssertEqual(desk.text, "Я дома а ты Я дома а ты ")
                XCTAssertTrue(desk.suggestions.isEmpty)
            } else {
                XCTAssertEqual(desk.text, "Я дома а ты ")
                XCTAssertTrue(desk.edits.isEmpty)
            }
            XCTAssertTrue(desk.selections.isEmpty)
        }
    }

    func testContextBoundariesAndExceptionsBlockEdits() throws {
        for action in 0...7 {
            let stub = Stub()
            stub.result = { words, _, _, _ in
                words == ["дома", "а", "ты"] ? ["дома,", "а", "ты"] : nil
            }
            let desk = Desk(1, predictor: stub)
            try desk.type("дома ")
            switch action {
            case 0: desk.session.forget()
            case 1: desk.key(49)
            case 2: desk.key(51)
            case 3: desk.key(36)
            case 4: desk.session.exceptions = ["а"]
            case 5: desk.session.rejectedEdit(restoring: 1)
            case 6:
                desk.session.destination = .paused
                desk.session.destination = .external
            default: desk.session.writing?.typos = false
            }
            try desk.type("а ты ")
            XCTAssertTrue(desk.edits.isEmpty, "action \(action)")
            XCTAssertFalse(stub.calls.contains(["дома", "а", "ты"]), "action \(action)")
        }
    }

    func testIncompleteIllegalOrCrossLayoutPredictionsCannotReachAnEditor() throws {
        for proposed in [["Я"], ["мы", "дома"], ["Я", "home"], ["Я", "дом1"], ["Я", "дом\n"], ["Я", "дом!"]] {
            let stub = Stub()
            stub.result = { words, _, _, _ in words.count == 2 ? proposed : nil }
            let desk = Desk(1, predictor: stub)
            try desk.type("Я дома ")
            XCTAssertEqual(desk.text, "Я дома ")
            XCTAssertTrue(desk.edits.isEmpty)
        }
        let stub = Stub()
        stub.result = { words, _, _, _ in words == ["дом"] ? ["том"] : nil }
        let desk = Desk(1, typos: false, predictor: stub)
        try desk.type("дом ")
        XCTAssertEqual(desk.text, "дом ")
        XCTAssertTrue(desk.edits.isEmpty)
    }

    func testNamesAcrossKeyboardsMayAnchorACommaWithoutBecomingSpellingCandidates() throws {
        let stub = Stub()
        stub.result = { words, _, revisit, _ in
            if words.last == "а" { XCTAssertFalse(revisit) }
            return words == ["выбрал", "Mac", "а", "ты?"] ? ["выбрал", "Mac,", "а", "ты?"] : nil
        }
        let desk = Desk(1, predictor: stub)
        try desk.type("Я выбрал ")
        desk.session.systemLayoutChanged(to: 0)
        try desk.type("Mac ")
        desk.session.systemLayoutChanged(to: 1)
        try desk.type("а ты?")
        let result = desk.session.keyDown(keyCode: 36, modifiers: .init(), now: desk.time)
        XCTAssertFalse(result.swallow)
        XCTAssertEqual(result.edit?.original, "Mac а ты?")
        XCTAssertEqual(result.edit?.text, "Mac, а ты?")
        XCTAssertTrue(result.keepsLayout)
        XCTAssertFalse(desk.session.canTakeBack)
        XCTAssertTrue(stub.calls.allSatisfy { $0.count <= 4 })
    }

    func testCommandStaysLiteralUntilReturnAndNoModelLeavesBundledRulesIntact() throws {
        let stub = Stub()
        let desk = Desk(0, predictor: stub)
        try desk.type("git commit -m hello teh ")
        XCTAssertEqual(desk.text, "git commit -m hello teh ")
        XCTAssertFalse(stub.calls.contains { $0.contains("teh") })
        desk.key(36)
        try desk.type("teh ")
        XCTAssertTrue(desk.text.hasSuffix("the "))
        let plain = Desk(0)
        try plain.type("teh ")
        XCTAssertEqual(plain.text, "the ")
    }

    func testBusyWorkerDoesNotAcceptAQueueOrDeliverStalePredictions() {
        let gate = DispatchSemaphore(value: 0)
        let finished = expectation(description: "Slow prediction returned")
        let provider = LocalWritingPredictor(budget: .milliseconds(5)) {
            { words, _, _, _ in
                if words == ["first"] {
                    _ = gate.wait(timeout: .now() + .seconds(3))
                    finished.fulfill()
                    return ["late"]
                }
                XCTFail("A second prediction was queued")
                return nil
            }
        }
        provider.setActive(true)
        for _ in 0..<100 where !provider.ready { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertTrue(provider.ready)
        XCTAssertNil(provider.predict(WritingRequest(words: ["first"], spelling: true, revisit: false, commas: false)).words)
        XCTAssertNil(provider.predict(WritingRequest(words: ["second"], spelling: true, revisit: false, commas: false)).words)
        XCTAssertEqual(
            provider.predict(WritingRequest(words: ["Я", "за", "а", "ты"], spelling: true, revisit: false, commas: true)).words,
            ["Я", "за,", "а", "ты"])
        XCTAssertNil(provider.predict(WritingRequest(words: ["Есть", "одно", "но"], spelling: false, revisit: false, commas: true)).words)
        gate.signal()
        wait(for: [finished], timeout: 2)
        provider.setActive(false)
        XCTAssertFalse(provider.ready)
    }

    func testMissingOrDamagedFilesAreRejected() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertThrowsError(try LiveWritingModel(directory: dir))
        try Data("{}".utf8).write(to: dir.appendingPathComponent("language.json"))
        XCTAssertThrowsError(try LiveWritingModel(directory: dir))
    }

    // Supply the separate model explicitly. Ordinary test runs never read the
    // user's Application Support directory or require redistributed weights.
    static func localFixture() throws -> LocalWritingPredictor {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_TEST_MODEL"] else {
            throw XCTSkip("Local model not supplied")
        }
        let engine = try LiveWritingModel(directory: URL(fileURLWithPath: path))
        let predictor = LocalWritingPredictor(budget: .seconds(2)) { engine.predict }
        predictor.setActive(true)
        for _ in 0..<100 where !predictor.ready { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertTrue(predictor.ready)
        return predictor
    }

    static func contextFixture() throws -> LocalWritingPredictor {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_TEST_MODEL"],
              let context = ProcessInfo.processInfo.environment["WHYTAP_TEST_CONTEXT"] else {
            throw XCTSkip("Separate writing and punctuation models not supplied")
        }
        let engine = try LiveWritingModel(directory: URL(fileURLWithPath: path))
        let long = try ContextCommaModel(directory: URL(fileURLWithPath: context))
        let predictor = LocalWritingPredictor(budget: .seconds(2), loadContext: {
            LocalWritingPredictor.scorer(roles: long.wordRoles, infer: long.scores)
        }, load: { engine.predict })
        predictor.setActive(true)
        for _ in 0..<200 where !predictor.ready || !predictor.contextReady { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertTrue(predictor.ready && predictor.contextReady)
        return predictor
    }

    func testOptionalLocalModelOnRealKeySequences() throws {
        let predictor = try Self.localFixture()
        for (language, input, expected) in [
            (1, "Я за а вы против ", "Я за, а вы против "),
            (1, "Я хочу но не могу ", "Я хочу, но не могу "),
            (1, "Да но ", "Да, но "),
            (1, "Есть одно но ", "Есть одно но "),
            (1, "План А не сработал ", "План А не сработал "),
            (1, "Они поют а капелла ", "Они поют а капелла "),
            (1, "Он спел а капелла ", "Он спел а капелла "),
            (1, "Слова а и но ", "Слова а и но "),
            (1, "Я жду не только слов но и действий ", "Я жду не только слов, но и действий "),
            (1, "Поставь а вместо б ", "Поставь а вместо б "),
            (1, "Он спел а я сыграл ", "Он спел, а я сыграл "),
            (1, "Это работает но медленно ", "Это работает, но медленно "),
            (1, "Перед а и но ", "Перед а и но "),
            (1, "Скинь пожалуйста ссылку ", "Скинь, пожалуйста, ссылку "),
            (1, "как идту дела ", "как идут дела "),
            (1, "я теб люблю ", "я тебя люблю "),
            (0, "Im here ", "I'm here "),
            (0, "please review ghis change ", "please review this change "),
            (0, "see you on th st ", "see you on th st "),
            (0, "git commit -m hello teh ", "git commit -m hello teh "),
            (0, "Peter Noone ", "Peter Noone "),
        ] {
            let desk = Desk(language, predictor: predictor)
            try desk.type(input)
            XCTAssertEqual(desk.text, expected, input)
            XCTAssertTrue(desk.selections.isEmpty)
        }
        let mixed = Desk(1, predictor: predictor)
        try mixed.type("Я выбрал ")
        mixed.session.systemLayoutChanged(to: 0)
        try mixed.type("Mac ")
        mixed.session.systemLayoutChanged(to: 1)
        try mixed.type("а ты? ")
        XCTAssertEqual(mixed.text, "Я выбрал Mac, а ты? ")
        mixed.key(51)
        XCTAssertEqual(mixed.text, "Я выбрал Mac а ты? ")
    }
}
