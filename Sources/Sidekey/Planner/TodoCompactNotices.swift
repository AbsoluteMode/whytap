import Combine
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

/// One queue per collapsed session. Only the notice waits for its turn.
/// Counters and their unread indicators always reflect the latest list.
@MainActor
final class TodoCompactNotices {
    @Published private(set) var current: TodoCompactNotice?
    private var pending: [TodoCompactNotice] = []
    private var dismissal: Task<Void, Never>?
    private let duration: Duration

    init(duration: Duration = .seconds(3)) { self.duration = duration }
    deinit { dismissal?.cancel() }

    func receive(_ changes: [TodoCompactNotice], visible: TodoCompactSnapshot,
                 source: TaskStatusNotifications? = nil) {
        guard source?.enabled != false else { return }
        let accepted = changes.filter { visible.entries[$0.taskID] != nil }
        source?.record(accepted, for: self)
        pending.append(contentsOf: accepted)
        pending.removeAll { visible.entries[$0.taskID] == nil }
        if let current, visible.entries[current.taskID] != nil { return }
        guard current != nil || !pending.isEmpty else { return }
        advance()
    }

    func clear() {
        pending.removeAll()
        dismissal?.cancel()
        dismissal = nil
        if current != nil { current = nil }
    }

    private func advance() {
        dismissal?.cancel()
        guard !pending.isEmpty else { clear(); return }
        current = pending.removeFirst()
        dismissal = Task { [weak self, duration] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard !Task.isCancelled else { return }
            self?.advance()
        }
    }
}
