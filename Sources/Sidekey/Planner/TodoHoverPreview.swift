import AppKit
import SwiftUI
import WhytapCaseKit

/// Two lines total. A title can use both when there is no status.
// WHY: .project-docs/decisions/2026-11-03-todo-tree.md
enum TodoHoverPreviewPolicy {
    static let bubbleWidth = HistoryHoverPreviewPolicy.bubbleWidth
    static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let statusFont = NSFont.systemFont(ofSize: 11.5)

    /// Lines `text` needs at `width`.
    static func lineCount(_ text: String, font: NSFont, width: CGFloat) -> Int {
        guard width > 0 else { return Int.max }
        let height = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height
        let line = NSLayoutManager().defaultLineHeight(for: font)
        return Int((height / line).rounded(.up))
    }

    static func needsPreview(title: String, status: String?, textWidth: CGFloat) -> Bool {
        let lines = lineCount(title, font: titleFont, width: textWidth)
        guard let status else { return lines > 2 }
        return lines > 1 || TodoCompactStatus.rowText(status).instruction != nil
            || lineCount(TodoCompactStatus.displayText(status), font: statusFont, width: textWidth) > 1
    }
}

/// The island bubble and the detached window's native tooltip present the
/// same details without opening the task or changing the height of the list.
struct TodoTaskPreview {
    let task: PlannerTask
    let status: String?
    let parent: String?

    static func source(_ source: String?, from sender: String?) -> String? {
        guard let sender, sender != source else { return source }
        return source.map { "\(sender) via \($0)" } ?? sender
    }

    static func attribution(for task: PlannerTask) -> String? {
        let project = task.project.map { "Project · \($0)" }
        let origin = source(task.details?.source, from: task.details?.from).map { "From \($0)" }
        let parts = [project, origin].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "   ·   ")
    }

    /// Present review text without changing the status used by filters, the widget or the editor.
    var reviewCaption: String? {
        guard let status, TodoCompactStatus.classify(status) == .review else { return nil }
        let title = TodoCompactStatus.review.title
        guard !task.completed, let instruction = TodoCompactStatus.rowText(status).instruction else { return title }
        return title + " · " + instruction
    }

    var displayStatus: String? { reviewCaption ?? status.map(TodoCompactStatus.displayText) }
    var attribution: String? { Self.attribution(for: task) }
    var summary: String? { task.details?.summary }
    var latest: String? {
        guard let last = task.details?.log.last, last.text != summary else { return nil }
        return last.text
    }
    var original: String? { PlannerTodoFile.safeMeetingURL(task.details?.link)?.host }
    var text: String {
        [parent, task.title, displayStatus, attribution, summary, latest, original]
            .compactMap { $0 }.joined(separator: "\n")
    }

    func isUseful(textWidth: CGFloat) -> Bool {
        attribution != nil || summary != nil || latest != nil || original != nil ||
        TodoHoverPreviewPolicy.needsPreview(title: task.title, status: status, textWidth: textWidth)
    }
}

struct TodoHoverPreviewAnchor: Equatable {
    let taskID: UUID
    /// Hovered row frame in the island hover-zone coordinate space.
    let rowFrame: CGRect
}

/// Only the anchor, so typing in To-do does not re-render the whole island.
@MainActor
final class TodoHoverPreviewState: ObservableObject {
    static let shared = TodoHoverPreviewState()
    @Published var anchor: TodoHoverPreviewAnchor? {
        didSet { cancelPending() }
    }
    private var pending: (id: UUID, work: Task<Void, Never>)?

    private func cancelPending() {
        pending?.work.cancel()
        pending = nil
    }

    /// Fast pointer crossings and scrolling should not flash one preview per row.
    func schedule(_ taskID: UUID, _ frame: CGRect?, after delay: Duration = .milliseconds(220)) {
        guard let frame else { set(taskID, nil); return }
        cancelPending()
        if anchor != nil { anchor = nil }
        pending = (taskID, Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.set(taskID, frame)
        })
    }

    func set(_ taskID: UUID, _ frame: CGRect?) {
        if pending?.id == taskID { cancelPending() }
        if let frame { anchor = TodoHoverPreviewAnchor(taskID: taskID, rowFrame: frame) }
        else if anchor?.taskID == taskID { anchor = nil }
    }
}

/// Non-interactive. Clicking the title still opens the full history and actions.
struct TodoHoverPreviewBubble: View {
    let task: PlannerTask
    let parentTitle: String?
    let subtasks: Int

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        content
            .padding(HistoryHoverPreviewPolicy.contentPadding)
            .background {
                // The preview sits outside the drawer over other apps. Its
                // white text needs the same contrast over any window behind it.
                shape.fill(Color(white: 0.14))
                    .overlay(shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
            }
    }

    private var content: some View {
        let preview = TodoTaskPreview(task: task, status: task.status, parent: parentTitle)
        return VStack(alignment: .leading, spacing: 5) {
            if let parentTitle {
                Text("in \(parentTitle)").font(.system(size: 10)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
            Text(task.title)
                .font(.system(size: 12, weight: .medium)).strikethrough(task.completed)
                .foregroundStyle(.white.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
            if let status = preview.displayStatus {
                Text(status).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.white.opacity(0.75))
            }
            if let attribution = preview.attribution {
                Text(attribution).font(.system(size: 10.5, weight: .medium)).lineLimit(2)
                    .foregroundStyle(.white.opacity(0.72))
            }
            if let summary = preview.summary {
                Text(summary).font(.system(size: 11.5)).lineLimit(5).foregroundStyle(.white.opacity(0.88))
            }
            if let latest = preview.latest {
                Text(latest).font(.system(size: 11)).lineLimit(3).foregroundStyle(.white.opacity(0.74))
            }
            if let host = preview.original {
                Text(host).font(.system(size: 10)).lineLimit(1).foregroundStyle(.white.opacity(0.68))
            }
            if subtasks > 0 {
                Text(subtasks == 1 ? "1 subtask" : "\(subtasks) subtasks")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(width: TodoHoverPreviewPolicy.bubbleWidth - HistoryHoverPreviewPolicy.contentPadding * 2, alignment: .topLeading)
    }
}
