import XCTest
@testable import Sidekey

@MainActor
final class MeetingTaskEditTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let id = UUID()
    private let sample = """
    # Exhibition
    <!-- protocol:v1 -->

    ## Tasks
    - Print posters
    - Print posters
    * Check lights — Kim
      + Old comment
    Handwritten line

    ## Decisions
    - Mat paper
    ## Other
    """

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func reader(_ markdown: String) -> MeetingDetailModel {
        let model = MeetingDetailModel()
        model.load(id: id, noteMarkdown: markdown, noteBlocks: [], transcriptBlocks: [.divider],
                   hasTranscript: true, version: 1, transcriptCopyText: "Transcript")
        return model
    }

    func testEditReopenAndAddAcrossMatchingTitlesAndExistingCopies() async throws {
        let store = try MeetingsStore(rootDirectory: folder)
        let plannerURL = folder.appendingPathComponent("planner.json")
        let planner = PlannerStore(url: plannerURL)
        let transcript = [TranscriptSegment(speaker: "A", start: 0, end: 3, text: "Transcript")]
        let tail = "\n\n## Transcript\n\nEmbedded text"
        let meta = MeetingMetaWithLocalState(id: id, startedAt: Date(), endedAt: Date(), durationSeconds: 3,
                                             title: "Exhibition", syncStatus: .new, serverVersion: 1, createdAt: Date())
        try await store.insert(meta: meta, markdown: sample + tail, transcript: transcript)
        let model = reader(sample)
        model.onSaveTask = { try await store.updateTask(id: $0, original: $1, updated: $2) }
        let old = try XCTUnwrap(model.noteProtocol?.tasks)
        let first = MeetingTaskTodo(meetingID: id, task: old[0])
        // The reference written before cards became editable.
        XCTAssertEqual(first.reference, "\(id.uuidString)/jhHwo9RYS4D+yDwC1m2oBYeHWhaEUx1jUj6j01KsWs4=")
        try first.add(to: planner)
        let copy = try XCTUnwrap(planner.archive.tasks.first)
        let edit = MeetingTaskEdit(old[0])
        model.taskEdit = edit
        edit.text = "Print flyers — A4"
        edit.deadline = "Friday"
        // Another surface saved a paragraph after this draft opened.
        try await store.update(id: id, markdown: sample + "\nManual edit" + tail, version: 2)
        await model.saveTaskEdit()
        XCTAssertNil(model.taskEdit)
        XCTAssertEqual(model.version, 3)
        XCTAssertEqual(model.transcriptCopyText, "Transcript")
        XCTAssertEqual(model.transcriptBlocks, [.divider])
        XCTAssertFalse(model.noteMarkdown.contains("Embedded text"))
        let second = MeetingTaskEdit(old[1])
        model.taskEdit = second
        second.text = "Print flyers — A4"
        second.assignee = "  Alex  "
        second.comment = "Two sets\n## Other"
        await model.saveTaskEdit()

        let reopened = try MeetingsStore(rootDirectory: folder)
        let snapshot = try await reopened.detailSnapshot(id: id)
        let markdown = try XCTUnwrap(snapshot?.markdown)
        XCTAssertTrue(markdown.hasSuffix("Manual edit" + tail))
        XCTAssertEqual(snapshot?.transcript?.first?.text, "Transcript")
        XCTAssertFalse(markdown.contains("Print posters"))
        let tasks = try XCTUnwrap(MeetingProtocolParser.parse(markdown)?.tasks)
        XCTAssertEqual(tasks.map(\.id), old.map(\.id))
        XCTAssertEqual(tasks[0], edit.updated)
        XCTAssertEqual(tasks[1], second.updated)
        XCTAssertEqual(tasks[2], old[2])
        let saved = PlannerStore(url: plannerURL)
        let rows = tasks.map { MeetingTaskTodo(meetingID: id, task: $0) }
        XCTAssertEqual(MeetingTaskTodo.savedReferences(in: saved), [rows[0].reference])
        for row in [rows[0], rows[1], rows[1]] { try row.add(to: saved) }
        XCTAssertEqual(saved.archive.tasks.count, 2)
        XCTAssertEqual(saved.archive.tasks[0], copy)
        XCTAssertEqual(saved.archive.tasks[1].title, "Print flyers — A4")
        XCTAssertEqual(saved.archive.tasks[1].details?.summary, "Alex · Two sets ## Other")
    }

    func testCancelInvalidTitleAndFailedSaveKeepNoteAndAllowRetry() async throws {
        let model = reader(sample)
        let original = try XCTUnwrap(model.noteProtocol?.tasks.last)
        var saves = 0
        model.onSaveTask = { _, _, _ in
            saves += 1
            throw CocoaError(.fileWriteOutOfSpace)
        }
        model.taskEdit = MeetingTaskEdit(original)
        model.taskEdit?.text = " \n\t  "
        await model.saveTaskEdit()
        XCTAssertNil(model.taskEdit?.updated)
        XCTAssertEqual(saves, 0)
        model.taskEdit?.text = "Draft"
        model.cancelEdit()
        XCTAssertNil(model.taskEdit)
        XCTAssertEqual(saves, 0)
        model.taskEdit = MeetingTaskEdit(original)
        model.taskEdit?.text = "Corrected"
        await model.saveTaskEdit()
        XCTAssertEqual(saves, 1)
        XCTAssertNotNil(model.taskEdit?.error)
        XCTAssertEqual(model.taskEdit?.text, "Corrected")
        XCTAssertEqual(model.noteMarkdown, sample)
        XCTAssertEqual(model.noteProtocol?.tasks.last, original)
        model.onSaveTask = { [sample] _, original, updated in
            (try XCTUnwrap(MeetingProtocolParser.replacing(original, with: updated, in: sample)), 2)
        }
        await model.saveTaskEdit()
        XCTAssertNil(model.taskEdit)
        XCTAssertEqual(model.noteProtocol?.tasks.last?.task, "Corrected")
    }

    func testOptionalFieldsFullNoteEditAndShareKeepOnlyCurrentContentVisible() throws {
        let source = sample.replacingOccurrences(of: "\n", with: "\r\n")
        let original = try XCTUnwrap(MeetingProtocolParser.parse(source)?.tasks.last)
        let draft = MeetingTaskEdit(original)
        draft.text = "Hang paintings — foyer"
        draft.assignee = ""
        draft.comment = " \t"
        let updated = try XCTUnwrap(draft.updated)
        let result = try XCTUnwrap(MeetingProtocolParser.replacing(original, with: updated, in: source))
        XCTAssertNil(MeetingProtocolParser.replacing(original, with: updated, in: result), "Reject stale drafts")
        let visible = MeetingProtocolParser.editableMarkdown(result)
        XCTAssertFalse(visible.contains("<!-- task:"))
        XCTAssertFalse(result.contains("Check lights"))
        XCTAssertTrue(visible.contains("\r\n* Hang paintings \\— foyer\r\nHandwritten line\r\n"))
        let model = reader(result)
        model.commitEdit(visible.replacingOccurrences(of: "Handwritten line", with: "An update"))
        XCTAssertEqual(model.noteProtocol?.tasks.last, updated)
        let shared = MeetingShareMarkdownFormatter.format(noteMarkdown: model.noteMarkdown)
        XCTAssertTrue(shared.contains("Hang paintings — foyer"))
        XCTAssertFalse(shared.contains(original.id))
        XCTAssertFalse(shared.contains("Old comment"))
        XCTAssertFalse(shared.contains("Kim"))
    }

    func testRenameToMatchingTitleKeepsNeighborAndIDAfterFullNoteReorder() throws {
        let source = "<!-- protocol:v1 -->\n## Tasks\n- A\n- A\n- B"
        let original = try XCTUnwrap(MeetingProtocolParser.parse(source)?.tasks)
        let edit = MeetingTaskEdit(original[0])
        edit.text = "B"
        let patched = try XCTUnwrap(MeetingProtocolParser.replacing(original[0], with: XCTUnwrap(edit.updated), in: source))
        let updated = try XCTUnwrap(MeetingProtocolParser.parse(patched)?.tasks)
        XCTAssertEqual(updated.map(\.id), original.map(\.id))
        XCTAssertEqual(updated.map(\.task), ["B", "A", "B"])
        let model = reader(patched)
        model.commitEdit("<!-- protocol:v1 -->\n## Tasks\n- A\n- B\n- B")
        XCTAssertEqual(model.noteProtocol?.tasks.map(\.id), [original[1].id, original[0].id, original[2].id])
    }
}
