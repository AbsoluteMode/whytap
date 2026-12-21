import Foundation
import Combine

/// One editor session. The rendered note and its To-do stay unchanged until
/// the store has accepted the correction.
@MainActor
final class MeetingTaskEdit: ObservableObject {
    let original: MeetingTask
    @Published var text: String
    @Published var assignee: String
    @Published var deadline: String
    @Published var comment: String
    @Published var saving = false
    @Published var error: String?

    init(_ task: MeetingTask) {
        original = task
        text = task.task
        assignee = task.assignee ?? ""
        deadline = task.deadline ?? ""
        comment = task.comment ?? ""
    }

    var updated: MeetingTask? {
        // A pasted line break must not become a new bullet or section.
        func field(_ value: String) -> String? {
            let line = value.split(whereSeparator: \.isNewline).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return line.isEmpty ? nil : line
        }
        guard let title = field(text) else { return nil }
        return MeetingTask(id: original.id, task: title, assignee: field(assignee),
                           deadline: field(deadline), comment: field(comment))
    }
}

extension MeetingsStore {
    /// Patch the current file inside one store turn. This also preserves any
    /// embedded transcript hidden by the reader and edits from the other host.
    func updateTask(id: UUID, original: MeetingTask, updated: MeetingTask) throws -> (markdown: String, version: Int)? {
        guard let current = try list().first(where: { $0.id == id }),
              let markdown = try markdown(id: id),
              let result = MeetingProtocolParser.replacing(original, with: updated, in: markdown) else { return nil }
        let version = current.serverVersion + 1
        guard try update(id: id, markdown: result, version: version) else { return nil }
        return (result, version)
    }
}
