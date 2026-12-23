#if WHYTAP_OWNER_DROP_JOURNAL
import XCTest
@testable import Sidekey

final class OwnerDropDraftTests: XCTestCase {
    private func draft(_ text: String = "draft", left: String = "", right: String = "",
                       continuing prior: OwnerDropDraft? = nil) throws -> OwnerDropDraft {
        let range = NSRange(location: left.utf16.count, length: text.utf16.count)
        return try XCTUnwrap(OwnerDropDraft(text: text, range: range, value: left + text + right,
                                            continuing: prior))
    }

    func testEditedEmojiBetweenNeighboursCapturesOnlyDictatedSpan() throws {
        let left = "👩‍💻 ["
        let right = "] 📨"
        var state = try draft("hi 👋", left: left, right: right)
        let edited = "hello 👋🏾!"
        XCTAssertEqual(state.observe(left + edited + right, at: 1, trigger: "return"), .observing)
        XCTAssertEqual(state.observe("", at: 1.02), .observing)
        XCTAssertEqual(state.observe("", at: 1.12), .submit("return"))
        XCTAssertEqual(state.before, "hi 👋")
        XCTAssertEqual(state.latest, edited)
    }

    func testUnchangedTextIsSubmittedAfterConfirmedClear() throws {
        var state = try draft()
        XCTAssertEqual(state.observe("draft", at: 0, trigger: "click"), .observing)
        XCTAssertEqual(state.observe("\n", at: 0.1), .observing)
        XCTAssertEqual(state.observe("", at: 0.2), .submit("click"))
        XCTAssertEqual(state.before, state.latest)
    }

    func testDelayedSendCallbackCanArriveJustAfterClear() throws {
        var state = try draft()
        XCTAssertEqual(state.observe("edited", at: 0), .observing)
        XCTAssertEqual(state.observe("", at: 0.1), .observing)
        XCTAssertEqual(state.observe("", at: 0.14, trigger: "return"), .observing)
        XCTAssertEqual(state.observe("", at: 0.2), .submit("return"))
        XCTAssertEqual(state.latest, "edited")
    }

    func testChangedNeighbourInvalidatesDraftEvenWithSameUTF16Length() throws {
        for value in ["{draft]", "[draft}"] {
            var state = try draft(left: "[", right: "]")
            XCTAssertEqual(state.observe(value, at: 0, trigger: "return"), .discard)
        }
    }

    func testButtonCanTakeFocusBeforeOriginalFieldClears() throws {
        var state = try draft()
        XCTAssertEqual(state.buttonLostFocus(count: 5, clicked: true, at: 1), .observing)
        XCTAssertEqual(state.buttonLostFocus(count: 0, clicked: false, at: 1.15), .observing)
        XCTAssertEqual(state.buttonLostFocus(count: 0, clicked: false, at: 1.3), .submit("sendButton"))
        var other = try draft()
        XCTAssertEqual(other.buttonLostFocus(count: 5, clicked: false, at: 1), .discard)
        XCTAssertEqual(other.buttonLostFocus(count: 3, clicked: true, at: 1), .discard)
    }

    @MainActor
    func testOnlySendGesturesAreCandidates() async {
        XCTAssertTrue(OwnerDropJournal.isReturn(36, modifiers: [.command]))
        XCTAssertTrue(OwnerDropJournal.isReturn(76, modifiers: [.numericPad]))
        XCTAssertFalse(OwnerDropJournal.isReturn(36, modifiers: [.shift]))
        XCTAssertFalse(OwnerDropJournal.isReturn(36, modifiers: [.option]))
        XCTAssertFalse(OwnerDropJournal.isReturn(51, modifiers: []))
        XCTAssertTrue(OwnerDropJournal.isSendLabel("Send message (Enter)"))
        XCTAssertTrue(OwnerDropJournal.isSendLabel("Отправить"))
        XCTAssertFalse(OwnerDropJournal.isSendLabel("Send later"))
        XCTAssertFalse(OwnerDropJournal.isSendLabel("Delete"))
    }

    func testExpiredReturnCannotSubmitLaterClear() throws {
        var state = try draft()
        XCTAssertEqual(state.observe("draft", at: 0, trigger: "return"), .observing)
        XCTAssertEqual(state.observe("", at: 2), .observing)
        XCTAssertEqual(state.observe("", at: 2.2), .discard)
    }

    func testEditingInvalidatesReturnEvenForCanonicallyEquivalentText() throws {
        var state = try draft("é")
        XCTAssertEqual(state.observe("é", at: 0, trigger: "return"), .observing)
        XCTAssertEqual(state.observe("e\u{301}", at: 0.1), .observing)
        XCTAssertFalse(state.settling)
        XCTAssertEqual(state.observe("", at: 0.2), .observing)
        XCTAssertEqual(state.observe("", at: 0.4), .discard)
    }

    func testNextMessageAfterClearDoesNotBecomeAnEdit() throws {
        var state = try draft()
        XCTAssertEqual(state.observe("draft", at: 0, trigger: "return"), .observing)
        XCTAssertEqual(state.observe("", at: 0.1), .observing)
        XCTAssertEqual(state.observe("next message", at: 0.13), .discard)
        XCTAssertEqual(state.latest, "draft")
    }

    func testSecondDropAppendsToOriginalBaselineAndKeepsManualEdits() throws {
        var first = try draft("one", left: "[", right: "]")
        XCTAssertEqual(first.observe("[One!]", at: 0), .observing)
        var second = try draft(" two", left: "[One!", right: "]", continuing: first)
        XCTAssertEqual(second.before, "one two")
        XCTAssertEqual(second.latest, "One! two")
        XCTAssertEqual(second.observe("[One! Two.]", at: 1, trigger: "return"), .observing)
        XCTAssertEqual(second.observe("", at: 1.1), .observing)
        XCTAssertEqual(second.observe("", at: 1.2), .submit("return"))
        XCTAssertEqual(second.latest, "One! Two.")
    }

    func testVerifiedVoiceReplacementSupersedesOriginalBaseline() throws {
        let first = try draft("one", left: "[", right: "]")
        var second = try draft("replacement", left: "[", right: "]", continuing: first)
        XCTAssertEqual(second.before, "replacement")
        XCTAssertEqual(second.latest, "replacement")
        XCTAssertEqual(second.observe("[replacement!]", at: 0, trigger: "return"), .observing)
        XCTAssertEqual(second.observe("", at: 0.1), .observing)
        XCTAssertEqual(second.observe("", at: 0.2), .submit("return"))
        XCTAssertEqual(second.latest, "replacement!")
    }
}
#endif
