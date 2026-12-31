import XCTest
@testable import Sidekey

final class DropEditSpeechProgressTests: XCTestCase {
    func testEmptySnapshotsAndFirstInstruction() {
        XCTAssertEqual(DropEditSpeechProgress.delta(applied: "", current: ""), .unchanged)
        XCTAssertEqual(DropEditSpeechProgress.delta(applied: "Удали", current: "  \n"), .unchanged)
        let instruction = " Удали  последнее предложение! "
        XCTAssertEqual(DropEditSpeechProgress.delta(applied: "", current: instruction), .continuation(instruction))
    }

    func testFinalPunctuationAndWhitespaceDoNotRepeatAnEdit() {
        let command = "Удали последнее предложение"
        for text in [command, command + ".", "  УДАЛИ\nпоследнее\tпредложение ?!  "] {
            XCTAssertEqual(DropEditSpeechProgress.delta(applied: command, current: text), .unchanged)
            XCTAssertEqual(DropEditSpeechProgress.delta(applied: text, current: command), .unchanged)
        }
    }

    func testContinuationKeepsOriginalTextAndSkipsOnlyBoundaryPunctuation() {
        let applied = "Добавь café."
        for tail in ["Затем  напиши «Привет 👋🏽»!", ".NET 8", "-5", "👩‍💻\nC++"] {
            let current = "добавь\tCAFE\u{301}, …  \(tail)"
            XCTAssertEqual(DropEditSpeechProgress.delta(applied: applied, current: current), .continuation(tail))
        }
        XCTAssertEqual(DropEditSpeechProgress.delta(applied: "Удали.", current: "Удали ещё слово"),
                       .continuation("ещё слово"))
    }

    func testRevisionsRequireReevaluationOfTheOriginal() {
        for (applied, current) in [
            ("Удали пять", "Удали пятьдесят слов"),
            ("Удали два слова", "Удали два"),
            ("Удали два слова", "Удали три слова и добавь точку"),
            ("Добавь 3", "Добавь 3.14"),
            ("Добавь 3.14", "Добавь 314"),
            ("Добавь C++", "Добавь C"),
            ("Добавь C", "Добавь C++"),
            ("Замени север", "Замени северо-запад"),
            ("Напиши кто-то", "Напиши кто то"),
            ("Казнить, нельзя помиловать", "Казнить нельзя, помиловать")
        ] {
            XCTAssertEqual(DropEditSpeechProgress.delta(applied: applied, current: current), .revised, current)
        }
    }
}

extension DropEditSpeechProgressTests {
    func testRollingPreviewRequiresUniqueSpokenOverlap() {
        let phrase = "Перенеси встречу со среды на пятницу"
        XCTAssertEqual(DropEditSpeechProgress.joined(phrase, window: "ечу со среды на пятницу. Убери время"),
                       phrase + " Убери время")
        XCTAssertNil(DropEditSpeechProgress.joined(phrase, window: "совсем другой день"))
        XCTAssertNil(DropEditSpeechProgress.joined(phrase, window: "среды на пятницу и снова среды на пятницу"))
        XCTAssertNil(DropEditSpeechProgress.joined(phrase, window: "четверга на пятницу"))
    }
}

extension DropEditSpeechProgressTests {
    func testHistoryOnlyRemainderAcceptsPunctuationWithoutAuthorizingLiveAppend() {
        let applied = "On Monday we meet. Then we travel."
        let current = "On Monday, we meet. Then we travel. Bring  two maps!"
        XCTAssertEqual(DropEditSpeechProgress.delta(applied: applied, current: current), .revised)
        XCTAssertEqual(DropEditSpeechProgress.historyRemainder(applied: applied, current: current), "Bring  two maps!")
        for (before, after) in [
            ("On Monday we meet.", "On Tuesday we meet. Stay."),
            ("On Monday we meet.", "On Monday, we meet and stay."),
            ("Pay 3.14 now.", "Pay 314 now. Stay."),
            ("Use C++ today.", "Use C today. Stay."),
            ("Go to a.b.", "Go to ab. Stay."),
            ("On Monday we meet.", "On Monday, we meet."),
            ("On Monday we meet.", "On Monday, we meet. ..."),
            ("", "Stay.")
        ] {
            XCTAssertNil(DropEditSpeechProgress.historyRemainder(applied: before, current: after), before)
        }
    }
}
