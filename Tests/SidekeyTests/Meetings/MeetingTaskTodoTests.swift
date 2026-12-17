import XCTest
import WhytapCaseKit
@testable import Sidekey

@MainActor
final class MeetingTaskTodoTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var url: URL { folder.appendingPathComponent("planner.json") }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func cards(_ lines: String, meeting: UUID) throws -> [MeetingTaskTodo] {
        let note = try XCTUnwrap(MeetingProtocolParser.parse("<!-- protocol:v1 -->\n# Exhibition\n\n## Tasks\n" + lines))
        return note.tasks.map { MeetingTaskTodo(meetingID: meeting, task: $0) }
    }

    func testOneCardAtATimeWithRetryAndRelaunch() throws {
        let id = UUID()
        let rows = try cards("- Print posters — Designer — Friday\n  - Use recycled paper\n- Check lights", meeting: id)
        let store = PlannerStore(url: url)
        XCTAssertTrue(MeetingTaskTodo.savedReferences(in: store).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try rows[1].add(to: store)
        try rows[1].add(to: store)
        XCTAssertEqual(store.archive.tasks.map(\.title), ["Check lights"])
        XCTAssertEqual(MeetingTaskTodo.savedReferences(in: store), [rows[1].reference])

        let reopened = PlannerStore(url: url)
        let reordered = try cards("- New task\n- Check lights\n- Print posters — Designer — Friday", meeting: id)
        XCTAssertEqual(MeetingTaskTodo.savedReferences(in: reopened), [reordered[1].reference])
        try rows[0].add(to: reopened)
        let task = try XCTUnwrap(reopened.archive.tasks.last)
        XCTAssertEqual(task.details?.source, "Meeting Notes")
        XCTAssertEqual(task.details?.summary, "Designer · Friday · Use recycled paper")
        XCTAssertEqual(task.title, "Print posters")
        XCTAssertEqual(reopened.archive.tasks.count, 2)

        var renamed = task
        renamed.title = "Print after approval"
        XCTAssertTrue(reopened.saveTask(renamed))
        XCTAssertTrue(reopened.setCompleted(renamed.id, true))
        // Rechecking under the file lock must also handle a stale second window.
        try rows[0].add(to: store)
        XCTAssertEqual(store.archive.tasks.count, 2)
        XCTAssertEqual(store.archive.tasks.last?.title, renamed.title)
        XCTAssertEqual(store.archive.tasks.last?.completed, true)
        XCTAssertEqual(MeetingTaskTodo.savedReferences(in: store), Set(rows.map(\.reference)))
        XCTAssertTrue(store.deleteTask(renamed.id))
        XCTAssertEqual(MeetingTaskTodo.savedReferences(in: store), [rows[1].reference])
    }

    func testSecondWindowAddingSameCardBeforeRefreshReusesTaskWithoutWriting() throws {
        let row = try XCTUnwrap(cards("- Print posters", meeting: UUID()).first)
        let first = PlannerStore(url: url)
        let second = PlannerStore(url: url, write: { _, _ in
            XCTFail("An already saved meeting reference should not rewrite the planner")
        })
        try row.add(to: first)
        let id = try XCTUnwrap(first.archive.tasks.first?.id)
        XCTAssertTrue(second.archive.tasks.isEmpty)

        try row.add(to: second)
        XCTAssertEqual(second.archive.tasks.map(\.id), [id])
        XCTAssertEqual(MeetingTaskTodo.savedReferences(in: second), [row.reference])
        XCTAssertEqual(PlannerStore(url: url).archive.tasks.map(\.id), [id])
    }

    func testMatchingTitlesDoNotMergeAcrossCardsMeetingsOrManualEntries() throws {
        let store = PlannerStore(url: url)
        _ = try store.addTasks(["Check lights", "Check lights"])
        let rows = try cards("- Check lights\n- Check lights\n- Check lights — Designer", meeting: UUID())
            + cards("- Check lights", meeting: UUID())
        for row in rows {
            try row.add(to: store)
            try row.add(to: store)
        }
        XCTAssertEqual(store.archive.tasks.count, 5)
        XCTAssertNil(store.archive.tasks.first?.details)
        XCTAssertEqual(MeetingTaskTodo.savedReferences(in: store).count, 4)
    }

    func testFailedSaveDoesNotClaimSuccessAndSameCardCanRetry() throws {
        var fail = true
        let store = PlannerStore(url: url, write: { data, url in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        })
        let task = try XCTUnwrap(cards("- Print posters", meeting: UUID()).first)
        XCTAssertThrowsError(try task.add(to: store))
        XCTAssertTrue(MeetingTaskTodo.savedReferences(in: store).isEmpty)
        XCTAssertTrue(PlannerStore(url: url).archive.tasks.isEmpty)
        fail = false
        try task.add(to: store)
        XCTAssertEqual(MeetingTaskTodo.savedReferences(in: PlannerStore(url: url)), [task.reference])
    }

    func testLongLabelsFitArchiveAndExcessiveTitleCannotBeSilentlyClipped() throws {
        let store = PlannerStore(url: url)
        let long = String(repeating: "abc ", count: 260)
        let rows = try cards("- Print posters — \(long) — Friday\n- \(long)", meeting: UUID())
        try rows[0].add(to: store)
        XCTAssertThrowsError(try rows[1].add(to: store))
        let reopened = PlannerStore(url: url)
        XCTAssertEqual(MeetingTaskTodo.savedReferences(in: reopened), [rows[0].reference])
        XCTAssertLessThanOrEqual(rows[0].reference.count, TodoDetails.maxRefLength)
        XCTAssertLessThanOrEqual(try XCTUnwrap(reopened.archive.tasks.first?.details?.summary).count, TodoDetails.maxSummaryLength)
    }
}
