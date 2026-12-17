import CryptoKit
import Foundation
import WhytapCaseKit

/// One reference per card, even when two meetings use the same task title.
/// A digest fits To-do's 200-character reference limit without clipping the ID.
struct MeetingTaskTodo {
    static let source = "Meeting Notes"
    let task: MeetingTask
    let reference: String

    init(meetingID: UUID, task: MeetingTask) {
        self.task = task
        let digest = SHA256.hash(data: Data(task.id.precomposedStringWithCanonicalMapping.utf8))
        reference = "\(meetingID.uuidString)/\(Data(digest).base64EncodedString())"
    }

    @MainActor
    static func savedReferences(in store: PlannerStore) -> Set<String> {
        Set(store.archive.tasks.compactMap { task in
            task.details?.source == source ? task.details?.ref : nil
        })
    }

    @MainActor
    func add(to store: PlannerStore) throws {
        if !store.canWrite { store.refreshFromDisk() }
        let title = try PlannerTodoFile.validatedTitles([task.task])[0]
        let metadata = [task.assignee, task.deadline, task.comment].compactMap { $0 }.joined(separator: " · ")
        let summary = PlannerTodoFile.normalizedTitle(String(metadata.prefix(TodoDetails.maxSummaryLength)))
        let details = TodoDetails(source: Self.source, ref: reference, summary: summary.isEmpty ? nil : summary)
        let item = TodoItem(title: title, details: details)
        try store.editTasks {
            try TodoTree.add([item], under: nil, to: &$0, now: Date(), matchByTitle: false)
        }
    }
}
