import AppKit
import XCTest
import WhytapCaseKit
@testable import Sidekey

@MainActor
final class AgentFeatureTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testFeatureOperationsAreActuallyReachableOnlyFromInteractiveCatalog() throws {
        let controls = NativeAgentAppControl.tools.map(\.name)
        let operations = AgentWorkCommand.allCases.map(\.name)
        XCTAssertTrue(Set(controls).isDisjoint(with: operations))
        XCTAssertEqual(operations.count, Set(operations).count)
        let index = AgentFeatureIndex.index
        let features = try XCTUnwrap(index["features"]?.array)
        XCTAssertEqual(features.count, AppFeature.allCases.count)
        for feature in features {
            let names = try XCTUnwrap(feature.object?["operations"]?.array?.compactMap(\.string))
            XCTAssertFalse(names.isEmpty)
            for name in names { XCTAssertTrue((controls + operations).contains(name), "Missing \(name)") }
        }
        XCTAssertEqual(index["tools"]?.array?.count, HoverTool.allCases.count)
        for feature in AppFeature.allCases {
            XCTAssertEqual(try AgentFeatureActions.Destination(["feature": .string(feature.rawValue)]), .feature(feature))
        }
        for tool in HoverTool.allCases {
            let args: AgentFields = ["tool": .string(tool.rawValue)]
            let action = HoverSlotRouter.effect(for: tool)
            switch action {
            case .toggleMeetingRecord, .toggleDropMode, .openSubtitles, .quit, .comingSoon:
                XCTAssertThrowsError(try AgentFeatureActions.Destination(args))
            default:
                XCTAssertNoThrow(try AgentFeatureActions.Destination(args))
            }
        }
        let work = AgentWorkspace(ports: .init())
        let conversation = NativeAgentConversation(id: "id", route: "route", updatedAt: Date(), pairs: [])
        let root = try directory()
        var options = AgentRunOptions()
        options.onlyTools = []
        XCTAssertNil(work.begin(conversation: conversation, directory: root, options: options))
        var privateSession = conversation
        privateSession.sourceReads = ["provider"]
        XCTAssertNil(work.begin(conversation: privateSession, directory: root, options: AgentRunOptions()))
    }

    func testHistoryLatestImageSkipsNewerTextAndCannotWriteHistory() async throws {
        let root = try directory()
        let history = try SQLiteHistoryStore(path: root.appendingPathComponent("history.db").path)
        let image = try AgentFixture.screen()
        let png = try await AgentShotOutput.png(image.image, scale: 2)
        let uuid = UUID()
        let now = Date()
        try history.insertClipboardImageEntry(createdAt: now, uuid: uuid, imageData: png,
                                              imageExtension: "png", thumbnailData: Data(), assetsDirectory: root)
        try history.insertClipboardTextEntry(createdAt: now.addingTimeInterval(1), text: "New text")
        let turn = try AgentFixture.begin(AgentWorkspace(ports: .init()))
        let access = AgentHistoryAccess(store: history, assets: root)
        let args: AgentFields = ["kind": .string("clipboard"), "id": .string("latest_image")]
        let result = try await access.perform(turn, .historyRead, args)
        XCTAssertEqual(result.data["width"], .int(image.image.width))
        let mark: AppControlValue = .object(["op": .string("rectangle"), "rect": .array([.int(15), .int(25), .int(350), .int(80)])])
        _ = try await turn.shot(.shotEdit, ["id": try XCTUnwrap(result.data["id"]), "revision": .int(1), "edits": .array([mark])])
        let saved = root.appendingPathComponent(uuid.uuidString + ".png")
        XCTAssertEqual(try Data(contentsOf: saved), png)
        let text = try await access.perform(turn, .historyRead, ["kind": .string("clipboard"), "id": .string("latest")])
        XCTAssertEqual(text.data["text"], .string("New text"))
        let original = root.appendingPathComponent("original")
        try FileManager.default.moveItem(at: saved, to: original)
        try FileManager.default.createSymbolicLink(at: saved, withDestinationURL: original)
        do {
            _ = try await access.perform(turn, .historyRead, args)
            XCTFail("followed a symlink")
        } catch let error as AgentWorkError {
            XCTAssertEqual(error.response.data.object?["code"], .string("image_unavailable"))
        }
    }

    func testMeetingEditsStayOnOriginalAndDoNotTouchTranscriptOrOverwriteManualChanges() async throws {
        let store = try MeetingsStore(rootDirectory: directory())
        let id = UUID()
        let meta = MeetingMetaWithLocalState(id: id, startedAt: Date(), endedAt: Date(), durationSeconds: 120,
            title: "Manual title", syncStatus: .new, serverVersion: 1, createdAt: Date())
        let note = "# Standup\nFriday at ten"
        let suffix = "\n\n## Transcript\nDo not send this"
        try await store.insert(meta: meta, markdown: note + suffix)
        let actions = AgentFeatureActions(notes: { store })
        let workspace = AgentWorkspace(ports: .init(feature: { try await actions.perform($0, $1, $2) }))
        let turn = try AgentFixture.begin(workspace)
        let meeting = AppControlValue.string(id.uuidString)
        let initial = try await actions.meetingNote(turn, .meetingDraft, ["meetingID": meeting])
        XCTAssertEqual(initial.data["text"], .string(note))
        let draftID = try XCTUnwrap(initial.data["id"])
        let next = try AgentFixture.begin(workspace)
        let edit = try next.draft(.draftEdit, ["id": draftID, "revision": .int(1), "op": .string("replace"),
                                              "find": .string("Friday"), "text": .string("Monday")])
        let before = try await store.markdown(id: id)
        XCTAssertEqual(before, note + suffix)
        let preview = next.approval(.meetingSave, input: ["id": draftID.string!, "revision": 2])
        XCTAssertEqual(preview["Draft"] as? String, edit.data["text"]?.string)
        XCTAssertEqual(preview["Meeting"] as? String, "Manual title")
        let wrong = await next.execute(.meetingSave, ["id": draftID, "revision": .int(2), "meetingID": .string(UUID().uuidString)])
        XCTAssertFalse(try AgentFixture.decode(wrong).ok)
        let save = try await actions.meetingNote(next, .meetingSave, ["id": draftID, "revision": .int(2), "meetingID": meeting])
        XCTAssertTrue(save.performed)
        let stored = try await store.markdown(id: id)
        XCTAssertEqual(stored, "# Standup\nMonday at ten" + suffix)
        let title = try await store.list().first?.title
        XCTAssertEqual(title, "Manual title")
        _ = try next.draft(.draftEdit, ["id": draftID, "revision": .int(2), "op": .string("undo")])
        try await store.update(id: id, markdown: "Changed in editor", version: 3)
        let stale = await next.execute(.meetingSave, ["id": draftID, "revision": .int(3), "meetingID": meeting])
        XCTAssertEqual(try AgentFixture.decode(stale).data.object?["code"], .string("conflict"))
        let after = try await store.markdown(id: id)
        XCTAssertEqual(after, "Changed in editor")
    }

    func testLocalCalendarMovesByThirtyMinutesAndChecksFileAfterExternalEdit() throws {
        let url = try directory().appendingPathComponent("planner.json")
        let store = PlannerStore(url: url)
        let workspace = AgentWorkspace(ports: .init())
        let first = try AgentFixture.begin(workspace)
        let event = try AgentDayView.save(first, ["title": .string("Design review"),
            "start": .string("2026-12-29T10:00:00Z"), "end": .string("2026-12-29T11:00:00Z")], store: store)
        let id = try XCTUnwrap(event.data["id"])
        let after = try AgentFixture.begin(workspace)
        XCTAssertEqual(after.store.references["event"], id.string)
        let edit: AgentFields = ["id": id, "revision": try XCTUnwrap(event.data["revision"]),
            "start": .string("2026-12-29T10:30:00Z"), "end": .string("2026-12-29T11:30:00Z")]
        let moved = try AgentDayView.save(after, edit, store: store)
        XCTAssertNotEqual(moved.data["revision"], event.data["revision"])
        XCTAssertThrowsError(try AgentDayView.save(after, edit, store: store))
        let another = PlannerStore(url: url)
        var changed = try XCTUnwrap(after.store.events.values.first?.event)
        XCTAssertEqual(changed.title, "Design review")
        XCTAssertEqual(ISO8601DateFormatter().string(from: changed.start), "2026-12-29T10:30:00Z")
        changed.title = "External edit"
        XCTAssertTrue(another.saveEvent(changed))
        let override: AgentFields = ["id": id, "revision": try XCTUnwrap(moved.data["revision"]), "title": .string("Stale title")]
        XCTAssertThrowsError(try AgentDayView.save(after, override, store: store)) {
            XCTAssertEqual($0 as? AgentWorkError, .stale)
        }
    }

    func testTranslationRevisesCurrentDraftAndUndoRestoresOriginal() async throws {
        let actions = AgentFeatureActions(translate: { text, _ in
            XCTAssertEqual(text, "Первый текст")
            return "First text"
        })
        let turn = try AgentFixture.begin(AgentWorkspace(ports: .init()))
        let draft = try turn.createDraft("Первый текст")
        let id = try XCTUnwrap(draft.data["id"])
        let translated = try await actions.translation(turn, ["id": id, "revision": .int(1), "target": .string("en")])
        XCTAssertEqual(translated.data["id"], id)
        XCTAssertEqual(translated.data["text"], .string("First text"))
        let undone = try turn.draft(.draftEdit, ["id": id, "revision": .int(2), "op": .string("undo")])
        XCTAssertEqual(undone.data["text"], .string("Первый текст"))
    }
}
