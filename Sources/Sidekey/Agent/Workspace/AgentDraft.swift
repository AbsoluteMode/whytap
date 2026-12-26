import Foundation
import WhytapCaseKit

/// Keep the original and a bounded edit history. A revision only increases,
/// including for undo. Replaying a previously approved edit therefore fails.
struct AgentVersions<State> {
    private(set) var revision = 1
    private(set) var value: State
    private var undo: [State] = []
    private var redo: [State] = []
    var canUndo: Bool { !undo.isEmpty }
    var canRedo: Bool { !redo.isEmpty }

    init(_ value: State) { self.value = value }

    mutating func replace(_ newValue: State) {
        undo = Array((undo + [value]).suffix(20))
        value = newValue
        redo.removeAll()
        revision += 1
    }

    mutating func step(back: Bool) throws {
        if back {
            guard let previous = undo.popLast() else { throw AgentWorkError.issue("no_undo", "No earlier edit.") }
            redo.append(value)
            value = previous
        } else {
            guard let next = redo.popLast() else { throw AgentWorkError.issue("no_redo", "No later edit.") }
            undo.append(value)
            value = next
        }
        revision += 1
    }
}

struct AgentDraft {
    static let limit = 24_000
    let id = "draft-" + UUID().uuidString.prefix(12)
    var history: AgentVersions<String>
    var meeting: AgentMeetingNote?
    var revision: Int { history.revision }
    var text: String { history.value }

    init(_ text: String) throws {
        try Self.validate(text)
        history = AgentVersions(text)
    }

    static func validate(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !text.utf8.contains(0) else {
            throw AgentWorkError.invalid
        }
        guard text.utf8.count <= limit else {
            throw AgentWorkError.issue("too_long", "Choose a shorter excerpt. A draft can contain up to 24000 UTF-8 bytes.")
        }
    }

    var metadata: AgentFields {
        var data: AgentFields = ["id": .string(id), "revision": .int(revision), "text": .string(text),
         "canUndo": .bool(history.canUndo), "canRedo": .bool(history.canRedo)]
        if let meeting { data["meetingID"] = .string(meeting.id.uuidString) }
        return data
    }

    mutating func edit(_ args: AgentFields) throws {
        let base: Set<String> = ["id", "revision", "op"]
        let op = try args.choice("op", ["undo", "redo", "replace", "append"])
        if op == "undo" || op == "redo" {
            try args.check(base)
            try history.step(back: op == "undo")
            return
        }
        try args.check(base.union(op == "replace" ? ["text", "find"] : ["text"]))
        guard let replacement = args["text"]?.string else { throw AgentWorkError.invalid }
        let result: String
        if args["find"] != nil {
            let fragment = try args.string("find", max: Self.limit)
            guard let range = text.range(of: fragment, options: .literal),
                  text.range(of: fragment, options: [.backwards, .literal]) == range else {
                throw AgentWorkError.issue("ambiguous_text", "The exact text must occur once. Read the current draft and narrow the edit.")
            }
            result = text.replacingCharacters(in: range, with: replacement)
        } else {
            result = op == "append" ? text + replacement : replacement
        }
        try Self.validate(result)
        guard result != text else { throw AgentWorkError.issue("unchanged", "The draft already has this text.") }
        history.replace(result)
    }
}

extension AgentWorkTurn {
    func createDraft(_ text: String, meeting: AgentMeetingNote? = nil) throws -> AgentWorkResult {
        try validate()
        var item = try AgentDraft(text)
        item.meeting = meeting
        store.drafts = Array((store.drafts + [item]).suffix(8))
        store.current = String(item.id)
        return AgentWorkResult(data: item.metadata, performed: true)
    }

    func findDraft(_ args: AgentFields, checkRevision: Bool) throws -> Int {
        let id = try args.string("id")
        guard let index = store.drafts.firstIndex(where: { $0.id == id }) else { throw AgentWorkError.expired }
        if checkRevision, store.drafts[index].revision != args["revision"]?.int { throw AgentWorkError.stale }
        return index
    }

    func draft(_ command: AgentWorkCommand, _ args: AgentFields) throws -> AgentWorkResult {
        if command == .draft {
            try args.check(["text"])
            return try createDraft(args.string("text", max: AgentDraft.limit))
        }
        let index = try findDraft(args, checkRevision: command != .draftRead)
        switch command {
        case .draftRead: try args.check(["id"])
        case .draftEdit: try store.drafts[index].edit(args)
        case .draftCopy:
            try args.check(["id", "revision"])
            try store.ports.copy(store.drafts[index].text)
        default: throw AgentWorkError.invalid
        }
        let item = store.drafts[index]
        store.current = String(item.id)
        return AgentWorkResult(data: item.metadata, performed: command != .draftRead)
    }
}

extension AgentWorkTurn {
    /// Whytap's normal Insert card may be the first draft in a conversation.
    /// Explicit draft tools own all subsequent revisions and the Undo stack.
    func rememberInsert(_ card: ActionItem?) {
        guard allowActions, case let .copy(text, _) = card, (try? validate()) != nil else { return }
        if let existing = store.drafts.last(where: { $0.text == text }) {
            store.current = String(existing.id)
        } else if editedDraft == nil {
            _ = try? createDraft(text)
        }
    }

    var preparedText: String? {
        guard let editedDraft, (try? validate()) != nil else { return nil }
        return store.drafts.first(where: { $0.id == editedDraft })?.text
    }
}
