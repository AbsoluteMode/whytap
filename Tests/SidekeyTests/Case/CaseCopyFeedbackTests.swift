import XCTest
@testable import Sidekey

/// The checkmark on a Case key's copy button after its value was copied.
@MainActor
final class CaseCopyFeedbackTests: XCTestCase {
    /// Collects the scheduled "hide" work so a test decides when time passes.
    private final class Timers {
        var pending: [(delay: TimeInterval, work: () -> Void)] = []
        func fireAll() {
            let due = pending
            pending.removeAll()
            due.forEach { $0.work() }
        }
    }

    private func makeFeedback(timers: Timers, announced: @escaping () -> Void = {}) -> CaseCopyFeedback {
        CaseCopyFeedback(
            schedule: { delay, work in timers.pending.append((delay, work)) },
            announce: announced
        )
    }

    func testACopiedKeyShowsTheCheckmarkThenGoesBack() {
        let timers = Timers()
        var announcements = 0
        let feedback = makeFeedback(timers: timers) { announcements += 1 }
        let key = UUID()
        XCTAssertNil(feedback.copiedSecretID)

        feedback.copied(key)
        XCTAssertEqual(feedback.copiedSecretID, key)
        XCTAssertEqual(announcements, 1, "VoiceOver is told once per copy")
        XCTAssertEqual(timers.pending.map(\.delay), [CaseCopyFeedback.shownFor])

        timers.fireAll()
        XCTAssertNil(feedback.copiedSecretID)
    }

    /// Copy one key, then another before the first checkmark is gone: the
    /// first key's timer must not take the second key's checkmark away.
    func testCopyingAnotherKeyMovesTheCheckmarkAndKeepsItsFullTime() {
        let timers = Timers()
        let feedback = makeFeedback(timers: timers)
        let first = UUID(), second = UUID()

        feedback.copied(first)
        feedback.copied(second)
        XCTAssertEqual(feedback.copiedSecretID, second)

        timers.pending.removeFirst().work()   // the first key's timer
        XCTAssertEqual(feedback.copiedSecretID, second)

        timers.fireAll()                      // the second key's timer
        XCTAssertNil(feedback.copiedSecretID)
    }

    /// The same key copied twice in a row keeps its checkmark for the full
    /// time after the second copy.
    func testCopyingTheSameKeyAgainRestartsTheTime() {
        let timers = Timers()
        let feedback = makeFeedback(timers: timers)
        let key = UUID()

        feedback.copied(key)
        feedback.copied(key)
        timers.pending.removeFirst().work()
        XCTAssertEqual(feedback.copiedSecretID, key)
        timers.fireAll()
        XCTAssertNil(feedback.copiedSecretID)
    }

    // MARK: - The row

    private func row(isCopied: Bool, pressed: @escaping (String) -> Void) -> IslandCaseSecretRow {
        IslandCaseSecretRow(
            row: CaseDisplayRow(id: UUID(), kind: .secret, displayName: "API_KEY", description: "", projectID: UUID()),
            isCopied: isCopied,
            onEdit: { pressed("edit") },
            onCopy: { pressed("copy") },
            onDelete: { pressed("delete") }
        )
    }

    func testTheCopyButtonBecomesACheckmarkInTheSamePlace() {
        XCTAssertEqual(IslandCaseSecretRow.actions(isCopied: false), IslandCaseSecretRow.actions)
        let shown = IslandCaseSecretRow.actions(isCopied: true)
        XCTAssertEqual(shown.map(\.systemImage), ["pencil", "checkmark", "trash"])
        XCTAssertEqual(shown.map(\.accessibilityLabel), ["Edit key", "Copied", "Delete key"])
        XCTAssertEqual(shown.map(\.id), IslandCaseSecretRow.actions.map(\.id), "buttons keep their identity")
    }

    /// Pressing the checkmark copies again. It must never reach delete,
    /// which is what an unknown button used to fall through to.
    func testEveryButtonDoesItsOwnActionWhileTheCheckmarkIsShown() {
        for isCopied in [false, true] {
            for highlighted in [false, true] {
                var pressed: [String] = []
                var view = row(isCopied: isCopied) { pressed.append($0) }
                view.detectedInAIChat = highlighted
                for action in IslandCaseSecretRow.actions(isCopied: isCopied) {
                    view.perform(action)()
                }
                XCTAssertEqual(pressed, ["edit", "copy", "delete"], "isCopied=\(isCopied), highlighted=\(highlighted)")
            }
        }
    }

    func testAnUnknownButtonDoesNothing() {
        var pressed: [String] = []
        let view = row(isCopied: false) { pressed.append($0) }
        view.perform(IslandCaseRowAction(systemImage: "bolt", accessibilityIdentifier: "case.secret.unknown", accessibilityLabel: "?"))()
        XCTAssertEqual(pressed, [])
    }
}
