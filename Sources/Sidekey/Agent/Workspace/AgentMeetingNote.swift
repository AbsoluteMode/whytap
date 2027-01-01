import Foundation
import WhytapCaseKit

/// An editable copy is bound to its original meeting. The model never
/// supplies a path, server version, transcript or replacement destination.
struct AgentMeetingNote: Equatable, Sendable {
    let id: UUID
    let title: String?
    let version: Int
    let note: String
}

extension MeetingsStore {
    func agentNote(id: UUID) throws -> AgentMeetingNote {
        guard let meta = try list().first(where: { $0.id == id }), meta.progressStatus == .ready,
              let markdown = try markdown(id: id), markdown != MeetingBYOKProcessor.transcriptOnlyMarkdown else {
            throw AgentWorkError.issue("note_unavailable", "This meeting has no completed note to edit.")
        }
        return AgentMeetingNote(id: id, title: meta.title, version: meta.serverVersion,
                                note: NoteMarkdownStripper.stripTranscript(markdown))
    }

    /// Check the stored version AND the exact body, then save inside the
    /// same actor turn. Preserve old embedded transcripts and user titles.
    func commitAgentNote(_ base: AgentMeetingNote, text: String) throws -> AgentMeetingNote {
        try Task.checkCancellation()
        try AgentDraft.validate(text)
        guard text != base.note else { throw AgentWorkError.issue("unchanged", "No changes to save.") }
        guard text != MeetingBYOKProcessor.transcriptOnlyMarkdown,
              NoteMarkdownStripper.stripTranscript(text) == text else { throw AgentWorkError.invalid }
        guard try agentNote(id: base.id) == base, let original = try markdown(id: base.id),
              original.utf8.starts(with: base.note.utf8), base.version < Int.max else { throw AgentWorkError.stale }
        let suffix = original.dropFirst(base.note.count)
        let result = text + suffix
        let next = base.version + 1
        try Task.checkCancellation()
        guard try update(id: base.id, markdown: result, version: next) else { throw AgentWorkError.stale }
        if (base.title == nil || base.title == MeetingTextSearch.heading(of: base.note)),
           let heading = MeetingTextSearch.heading(of: text), base.title != heading {
            try updateTitle(id: base.id, title: heading)
        }
        let stored = try agentNote(id: base.id)
        guard stored.version == next, stored.note == text else {
            throw AgentWorkError.issue("unconfirmed", "Read the meeting again before retrying. Its saved note could not be verified.")
        }
        return stored
    }
}

extension AgentFeatureActions {
    func meetingNote(_ turn: AgentWorkTurn, _ command: AgentWorkCommand, _ args: AgentFields) async throws -> AgentWorkResult {
        guard let store = notes() else { throw AgentWorkError.unavailable }
        if command == .meetingDraft {
            try args.check(["meetingID"])
            guard let id = UUID(uuidString: try args.string("meetingID")) else { throw AgentWorkError.invalid }
            let base = try await store.agentNote(id: id)
            try turn.validate()
            turn.store.references["meeting"] = id.uuidString
            return try turn.createDraft(base.note, meeting: base)
        }
        try args.check(["id", "revision", "meetingID"])
        let draft = turn.store.drafts[try turn.findDraft(args, checkRevision: true)]
        guard let base = draft.meeting, base.id == UUID(uuidString: try args.string("meetingID")) else {
            throw AgentWorkError.issue("wrong_meeting", "Only a draft from that meeting can be saved to it.")
        }
        guard meetings()?.agentNoteIsBusy(base.id) != true else { throw AgentWorkError.busy }
        let stored = try await store.commitAgentNote(base, text: draft.text)
        meetings()?.refreshAgentNote(base.id)
        try turn.validate()
        let index = try turn.findDraft(args, checkRevision: true)
        turn.store.drafts[index].meeting = stored
        turn.store.references["meeting"] = base.id.uuidString
        turn.store.current = draft.id
        return AgentWorkResult(data: ["meetingID": .string(base.id.uuidString), "saved": .bool(true),
                                      "id": .string(draft.id), "revision": .int(draft.revision)], performed: true)
    }
}
