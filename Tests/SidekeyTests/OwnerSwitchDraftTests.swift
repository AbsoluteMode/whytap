#if WHYTAP_OWNER_SWITCH_JOURNAL
import XCTest
@testable import Sidekey

final class OwnerSwitchDraftTests: XCTestCase {
    func testCaretUsesUTF16AndDistinguishesRepeatedWords() {
        var draft = OwnerSwitchDraft()
        let first = UUID(), second = UUID()
        let prefix = "👩‍💻 cafe\u{301}  "
        let value = prefix + "café "
        draft.observe(value)
        XCTAssertFalse(draft.bind(id: first, expected: "café", caret: 1))
        XCTAssertFalse(draft.bind(id: first, expected: "café", caret: -1))
        XCTAssertFalse(draft.bind(id: first, expected: "café", caret: value.utf16.count + 1))
        XCTAssertTrue(draft.bind(id: first, expected: "café", caret: prefix.utf16.count))
        XCTAssertTrue(draft.bind(id: second, expected: "café", caret: value.utf16.count))
        draft.observe("👩‍💻 café кофе ")
        draft.observe("before 👩‍💻 café кофе ")
        draft.observe("before 👩‍💻 café кофе after")
        XCTAssertEqual(draft.results.map(\.id), [first, second])
        XCTAssertEqual(draft.results.map(\.final), ["café", "кофе"])
    }

    func testDelayedMatchMustBeAdjacentUniqueAndAWholeWord() {
        var draft = OwnerSwitchDraft()
        let value = "word word typed"
        draft.observe(value)
        for expected in ["", " ", "word", "ped", "ty", "Word"] {
            XCTAssertFalse(draft.bind(id: UUID(), expected: expected, caret: value.utf16.count))
        }
        draft.observe("word\nnew")
        XCTAssertFalse(draft.bind(id: UUID(), expected: "word", caret: 8))
        draft.observe("word new typed")
        XCTAssertFalse(draft.bind(id: UUID(), expected: "word", caret: 14))
        XCTAssertTrue(draft.bind(id: UUID(), expected: "new", caret: 14))
        XCTAssertEqual(draft.results.map(\.final), ["new"])
    }

    func testReplacementRunAndTwoStageUndoWithAndWithoutIntermediateSnapshot() {
        for sawOriginal in [false, true] {
            var draft = OwnerSwitchDraft()
            draft.observe("gj ")
            XCTAssertTrue(draft.bind(id: UUID(), expected: "gj", caret: 3))
            if sawOriginal { draft.observe("gj yfghbvth") }
            draft.observe("по например ")
            XCTAssertTrue(draft.bind(id: UUID(), expected: "по например", caret: 12))
            XCTAssertEqual(draft.results.map(\.final), ["по", "по например"])
            draft.observe("gj например ")
            XCTAssertTrue(draft.bind(id: UUID(), expected: "gj например", caret: 12))
            XCTAssertEqual(draft.results.map(\.final), ["gj", "gj например", "gj например"])
            draft.observe("gj yfghbvth ")
            XCTAssertEqual(draft.results.map(\.final), ["gj", "gj yfghbvth", "gj yfghbvth"])
        }
    }

    func testManualCorrectionAndInsertionWithinRunNeverIncludeExtraWords() {
        var draft = OwnerSwitchDraft()
        draft.observe("typo test ")
        XCTAssertTrue(draft.bind(id: UUID(), expected: "typo test", caret: 10))
        draft.observe("type test ")
        draft.observe("type unrelated test ")
        XCTAssertEqual(draft.results.first?.final, "type test")
        draft.observe("type unrelated ")
        XCTAssertEqual(draft.results.map(\.final), [nil])
    }

    func testCharacterByCharacterRetypingDoesNotAdoptTheNeighbour() {
        var draft = OwnerSwitchDraft()
        draft.observe("left old right")
        XCTAssertTrue(draft.bind(id: UUID(), expected: "old", caret: 8))
        for value in ["left ol right", "left o right", "left  right"] { draft.observe(value) }
        XCTAssertEqual(draft.results.map(\.final), [nil])
        for value in ["left n right", "left ne right", "left new right"] { draft.observe(value) }
        XCTAssertEqual(draft.results.map(\.final), ["new"])
    }

    func testUnrelatedRewriteIsNotRevivedByTheNextDecision() {
        var draft = OwnerSwitchDraft()
        draft.observe("a ")
        XCTAssertTrue(draft.bind(id: UUID(), expected: "a", caret: 2))
        draft.observe("another")
        XCTAssertTrue(draft.bind(id: UUID(), expected: "another", caret: 7))
        XCTAssertEqual(draft.results.map(\.final), [nil, "another"])
    }

    func testAmbiguousDeletionAndUnrelatedFieldReplacementAreNotAttributed() {
        var draft = OwnerSwitchDraft()
        draft.observe("yes yes end")
        XCTAssertTrue(draft.bind(id: UUID(), expected: "yes", caret: 3))
        XCTAssertTrue(draft.bind(id: UUID(), expected: "yes", caret: 7))
        XCTAssertTrue(draft.bind(id: UUID(), expected: "end", caret: 11))
        draft.observe("yes end")
        XCTAssertEqual(draft.results.map(\.final), [nil, nil, "end"])
        draft.observe("different message")
        XCTAssertEqual(draft.results.map(\.final), [nil, nil, nil])
    }
}
#endif
