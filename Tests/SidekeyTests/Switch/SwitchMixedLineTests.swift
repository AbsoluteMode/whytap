import XCTest
@testable import Sidekey

/// Units after numbers, lowercase codes and short words around a change of
/// layout by hand.
// WHY: docs/decisions/2026-12-29-switch-mixed-lines.md
final class SwitchMixedLineTests: XCTestCase {
    private typealias Desk = SwitchWritingTests.Desk

    /// The owner's line, with and without writing help.
    func testTheOwnersLineIsRepairedWithOrWithoutChangingTheLayoutByHand() throws {
        for writing in [false, true] {
            let left = Desk(1, typos: writing, punctuation: writing)
            try left.type("4pm pst ", keys: 0)
            try left.type("это сколько ", keys: 1)
            XCTAssertEqual(left.text, "4pm pst это сколько ")

            // The person sees the wrong layout and changes it at each turn.
            let hand = Desk(1, typos: writing, punctuation: writing)
            try hand.type("4pm pst ", keys: 0)
            hand.session.systemLayoutChanged(to: 0)
            try hand.type("это ", keys: 1)
            hand.session.systemLayoutChanged(to: 1)
            try hand.type("сколько ", keys: 1)
            XCTAssertEqual(hand.text, "4pm pst это сколько ")
        }
    }

    func testAUnitAfterANumberFollowsItsKeys() throws {
        for (active, wanted) in [
            (1, "4pm"), (1, "10am"), (1, "4:30pm"), (1, "100kb"), (1, "16gb"), (1, "250ms"), (1, "7PM"), (1, "4pm,"), (1, "4pm?"),
            (0, "10кг"), (0, "5го"), (0, "1й"), (0, "2я"), (0, "15мин"), (0, "100руб"), (0, "20лет"), (0, "10кг?"),
        ] {
            let desk = Desk(active, typos: false, punctuation: false)
            try desk.type(wanted + " ", keys: 1 - active)
            XCTAssertEqual(desk.text, wanted + " ")
            XCTAssertEqual(desk.session.activeLayout, 1 - active, wanted)
            // Backspace right away returns the keys as typed.
            desk.key(SwitchSession.backspaceKey)
            XCTAssertNotEqual(desk.text, wanted + " ")
            XCTAssertEqual(desk.session.activeLayout, active, wanted)
        }
    }

    /// The comma key is a letter in Russian, so the comma on screen stays.
    func testAMarkTypedAfterAUnitStaysAMark() throws {
        let desk = Desk(0, typos: false, punctuation: false)
        try desk.type("10ru, ", keys: 0)
        XCTAssertEqual(desk.text, "10кг, ")
    }

    func testNumbersAndUnitsThatReadAsTypedStay() throws {
        for (active, text) in [
            (1, "5шт "), (1, "16гб "), (1, "100р "), (1, "2пи "), (1, "5з "), (1, "5б "), (1, "90ые "), (1, "3кв "), (1, "20тыс "),
            (0, "5in "), (0, "2, "), (0, "2016, "), (0, "2017. "), (0, "8.1 "), (0, "100h "), (0, "1Q "), (0, "3rd "), (0, "100sq "),
            (0, "5v "), (0, "10x "), (0, "4pm "), (0, "10uf "),
        ] {
            let desk = Desk(active, typos: false, punctuation: false)
            try desk.type(text, keys: active)
            XCTAssertEqual(desk.text, text)
            XCTAssertEqual(desk.session.activeLayout, active, text)
        }
    }

    /// "5in" alone could be inches, and "100р" before a Latin word is a price.
    func testAnAmbiguousUnitTurnsOnlyAfterAWordThatTurns() throws {
        let price = Desk(1, typos: false, punctuation: false)
        try price.type("100р ", keys: 1)
        try price.type("iphone ", keys: 0)
        XCTAssertEqual(price.text, "100р iphone ")

        let pieces = Desk(1, typos: false, punctuation: false)
        try pieces.type("привет ", keys: 1)
        pieces.session.systemLayoutChanged(to: 0)
        try pieces.type("не 5шт коробок ", keys: 1)
        XCTAssertEqual(pieces.text, "привет не 5шт коробок ")
    }

    func testEvidenceOfAUnit() {
        for (shown, other, latin, text, evidence) in [
            ("4зь", "4pm", true, "4pm", GluedUnits.Evidence.certain), ("4Ж30зь", "4:30pm", true, "4:30pm", .certain),
            ("4.5ru", "4ю5кг", false, "4.5кг", .certain), ("100he,", "100руб", false, "100руб", .certain),
            ("5у", "5e", true, "5e", .neighbours), ("1Q", "1Й", false, "1Й", .ambiguous),
            ("2пи", "2gb", true, "2gb", .ambiguous), ("5in", "5шт", false, "5шт", .ambiguous),
        ] {
            XCTAssertEqual(GluedUnits.reading(of: shown, other: other, toLatin: latin), .init(text: text, evidence: evidence), shown)
        }
        for (shown, other) in [("2,", "2б"), ("привет", "ghbdtn"), ("42", "42"), ("", ""), ("2гис", "2ubc"), ("5гб", "5u,"), ("8.1", "8ю1")] {
            XCTAssertNil(GluedUnits.reading(of: shown, other: other, toLatin: shown.contains { $0.isCased && !$0.isASCII }), shown)
        }
    }

    func testLowercaseCodesAreReadInsideARussianLine() throws {
        for code in ["pst", "est", "utc", "cet", "btc", "usd"] {
            let desk = Desk(1, typos: false, punctuation: false)
            try desk.type("завтра ", keys: 1)
            try desk.type(code + " ", keys: 0)
            XCTAssertEqual(desk.text, "завтра " + code + " ")
        }
    }

    func testAnEverydayThreeLetterWordRightAfterAChangeByHand() throws {
        for word in ["это", "эту", "уже", "без", "все", "мне"] {
            let desk = Desk(1, typos: false, punctuation: false)
            try desk.type("привет ", keys: 1)
            desk.session.systemLayoutChanged(to: 0)
            try desk.type(word + " ", keys: 1)
            XCTAssertEqual(desk.text, "привет " + word + " ")
        }
        // Text meant for the layout just chosen stays, and so do two letters.
        for text in ["the ", "it's ", "'em ", "i'm ", "a,b ", "gj ", "yt ", "dns ", "css "] {
            let desk = Desk(1, typos: false, punctuation: false)
            try desk.type("привет ", keys: 1)
            desk.session.systemLayoutChanged(to: 0)
            try desk.type(text, keys: 0)
            XCTAssertEqual(desk.text, "привет " + text)
            XCTAssertEqual(desk.session.activeLayout, 0, text)
        }
    }

    /// The owner's accident: six seconds after the change Backspace deletes.
    func testALateBackspaceOnlyDeletes() throws {
        for (pause, wanted) in [(3.0, "нет yt знаю "), (6.0, "нет не знаю")] {
            let desk = Desk(1, typos: false, punctuation: false)
            try desk.type("нет ", keys: 1)
            desk.session.systemLayoutChanged(to: 0)
            // Two letters wait, so the longer word takes them along.
            try desk.type("не знаю ", keys: 1)
            XCTAssertEqual(desk.text, "нет не знаю ")
            desk.time += pause
            desk.key(SwitchSession.backspaceKey)
            XCTAssertEqual(desk.text, wanted)
        }
    }

    /// A message often ends with the time.
    func testReturnTurnsACertainUnit() throws {
        let desk = Desk(1, typos: false, punctuation: false)
        try desk.type("завтра в ", keys: 1)
        try desk.type("4pm", keys: 0)
        let outcome = desk.session.keyDown(keyCode: SwitchSession.returnKey, modifiers: .init(), now: desk.time + 0.1)
        XCTAssertEqual(outcome.edit, SwitchEdit(original: "4зь", text: "4pm", layout: 0, undoable: false))
        XCTAssertFalse(outcome.swallow)
    }

    func testANeverReplaceEntryKeepsItsUnit() throws {
        let desk = Desk(1, typos: false, punctuation: false)
        desk.session.exceptions = ["4зь"]
        try desk.type("4pm ", keys: 0)
        XCTAssertEqual(desk.text, "4зь ")
    }
}
