import Foundation

// WHY: .project-docs/decisions/2026-12-24-compact-tasks.md
/// A transition belongs to the same active root on both sides of a save.
/// A new task, a renamed title, a changed instruction and opening a different
/// list are not status transitions.
struct TodoCompactNotice: Equatable {
    let taskID: UUID
    let title: String
    let from: String?
    let to: String

    var previousLabel: String { Self.label(from) }
    var currentLabel: String { Self.label(to) }

    private static func label(_ status: String?) -> String {
        let text = TodoCompactStatus.displayLabel(status)
        if text.isEmpty { return "No status" }
        return text.contains("_") ? TodoCompactStatus.classify(status)?.title ?? text : text
    }

    static func changes(from before: TodoCompactSnapshot, to tasks: [PlannerTask]) -> [Self] {
        tasks.compactMap { task in
            guard task.parentID == nil, !task.completed, let old = before.entries[task.id],
                  old.status != task.status, let status = task.status else { return nil }
            let group = TodoCompactStatus.classify(status)
            if let group {
                guard old.group != group else { return nil }
            } else {
                // Unknown labels have no counter. Keep them distinct without
                // treating a change to the instructions as a new status.
                guard TodoCompactStatus.label(status) != TodoCompactStatus.label(old.status) else { return nil }
            }
            return Self(taskID: task.id, title: task.title, from: old.status, to: status)
        }
    }
}
