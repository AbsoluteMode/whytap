import AppKit
import SwiftUI
import WhytapCaseKit

/// The same reading order as the HTML copy. Storage keeps protocol:v1 order.
/// WHY: docs/DESIGN.md — Meeting minutes.
@MainActor
struct MeetingProtocolView: View {
    let note: MeetingProtocol
    @ObservedObject var model: MeetingDetailModel
    var onTaskTap: ((MeetingTask) -> Void)?

    static let columnWidth: CGFloat = 630
    static let inset: CGFloat = 30

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !note.name.isEmpty {
                    Text(note.name)
                        .font(.system(size: 31, weight: .semibold, design: .serif))
                        .tracking(-0.45)
                        .foregroundStyle(MacSettingsTheme.text)
                        .accessibilityAddTraits(.isHeader)
                        .textSelection(.enabled)
                        .padding(.bottom, note.description.isEmpty ? 0 : 10)
                }
                if !note.description.isEmpty {
                    Text(note.description)
                        .font(.system(size: 16))
                        .lineSpacing(5)
                        .foregroundStyle(MacSettingsTheme.text)
                        .textSelection(.enabled)
                }
                if !note.decisions.isEmpty {
                    section(note.header(at: 1, fallback: "Decisions"))
                    items(note.decisions)
                }
                if !note.tasks.isEmpty {
                    section(note.header(at: 0, fallback: "Tasks"))
                    VStack(spacing: 0) {
                        if let meetingID = model.currentMeetingId, let todoStore = model.todoStore {
                            MeetingTaskCards(tasks: note.tasks, meetingID: meetingID,
                                             store: todoStore, model: model, onTap: onTaskTap)
                        } else {
                            ForEach(Array(note.tasks.enumerated()), id: \.element.id) { index, task in
                                TaskRow(number: index + 1, task: task, model: model, onTap: onTaskTap)
                            }
                        }
                    }
                    .id(model.currentMeetingId)
                    .onAppear { model.todoStore?.refreshFromDisk() }
                }
                if !note.other.isEmpty {
                    section(note.header(at: 2, fallback: "Other"))
                    items(note.other)
                }
            }
            .frame(maxWidth: Self.columnWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, Self.inset)
            .padding(.top, 18)
            .padding(.bottom, 50)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func section(_ title: String) -> some View {
        HStack(spacing: 12) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.05)
                .foregroundStyle(MacSettingsTheme.text2)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            Rectangle().fill(MacSettingsTheme.rowSeparator).frame(height: 0.5)
        }
        .padding(.top, 25)
        .padding(.bottom, 3)
    }

    private func items(_ list: [MeetingProtocolItem]) -> some View {
        ForEach(list) { item in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("—")
                    .foregroundStyle(MacSettingsTheme.text2)
                    .frame(width: 20, alignment: .leading)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.text).lineSpacing(4).foregroundStyle(MacSettingsTheme.text)
                    if let comment = item.comment {
                        Text(comment).font(.system(size: 13)).lineSpacing(3)
                            .foregroundStyle(MacSettingsTheme.text2)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 15))
            .padding(.top, 8)
        }
    }
}

/// Read the saved references once for the section. A failed write never
/// changes the archive, and completing or renaming a To-do keeps its reference.
private struct MeetingTaskCards: View {
    let tasks: [MeetingTask]
    let meetingID: UUID
    @ObservedObject var store: PlannerStore
    let model: MeetingDetailModel
    let onTap: ((MeetingTask) -> Void)?

    var body: some View {
        let saved = MeetingTaskTodo.savedReferences(in: store)
        ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
            let todo = MeetingTaskTodo(meetingID: meetingID, task: task)
            TaskRow(number: index + 1, task: task, model: model, onTap: onTap, added: saved.contains(todo.reference),
                    addTodo: { try todo.add(to: store) })
        }
    }
}

private struct TaskRow: View {
    let number: Int
    let task: MeetingTask
    @ObservedObject var model: MeetingDetailModel
    var onTap: ((MeetingTask) -> Void)?
    var added = false
    var addTodo: (() throws -> Void)?

    @State private var hovering = false
    @State private var saveError: String?
    @FocusState private var addFocused: Bool
    @FocusState private var editFocused: Bool

    @FocusState private var linearFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if number > 1 {
                Rectangle().fill(MacSettingsTheme.sep).frame(height: 0.5).padding(.leading, 28)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(String(format: "%02d", number))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .frame(minWidth: 20, alignment: .leading)
                if let edit = model.taskEdit, edit.original.id == task.id {
                    MeetingTaskEditor(edit: edit, added: added, cancel: model.cancelEdit) {
                        Task { await model.saveTaskEdit() }
                    }
                } else {
                    card
                }
            }
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onChange(of: task) { saveError = nil }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(task.task)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(MacSettingsTheme.text)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if model.onSaveTask != nil && model.taskEdit == nil {
                    Button {
                        model.taskEdit = MeetingTaskEdit(task)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(MacSettingsTheme.text2)
                            .opacity(hovering || editFocused ? 1 : 0)
                            .frame(width: 26, height: 24)
                    }
                    .buttonStyle(MacButtonInteractionStyle(focused: editFocused))
                    .focused($editFocused)
                    .accessibilityLabel("Edit task: \(task.task)")
                    .help("Edit task")
                }

                if let onTap {
                    Button {
                        onTap(task)
                    } label: {
                        HStack(spacing: 5) {
                            LinearTaskActionLogo()
                            Text("Linear")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(Color.white.opacity(0.86))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color(red: 0.369, green: 0.416, blue: 0.824).opacity(0.86)))
                    }
                    .buttonStyle(MacButtonInteractionStyle(outline: MacSettingsTheme.accent, focused: linearFocused))
                    .focused($linearFocused)
                    .help("Open pre-filled Linear issue")
                }
            }

            if let comment = task.comment {
                Text(comment)
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                    .foregroundStyle(MacSettingsTheme.text2)
            }

            if let saveError, !added {
                Text(saveError)
                    .font(.system(size: 12))
                    .foregroundStyle(MacSettingsTheme.red)
            }

            if addTodo != nil || task.assignee != nil || task.deadline != nil {
                HStack(alignment: .center, spacing: 8) {
                    if !task.metadata.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            Text(task.metadata).fixedSize()
                            VStack(alignment: .leading, spacing: 3) {
                                if let assignee = task.assignee { Text(assignee) }
                                if let deadline = task.deadline { Text(deadline) }
                            }
                        }
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(MacSettingsTheme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    }
                    Spacer(minLength: 0)
                    if let addTodo { todoButton(addTodo).fixedSize() }
                }
            }
        }
    }

    @ViewBuilder private func todoButton(_ add: @escaping () throws -> Void) -> some View {
        if added {
            Label("Added", systemImage: "checkmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MacSettingsTheme.green)
                .frame(width: 84, height: 24)
                .accessibilityLabel("Added to Tasks: \(task.task)")
        } else {
            Button {
                do {
                    try add()
                    saveError = nil
                } catch let error as PlannerTodoFile.Failure where error.code == "title_too_long" {
                    saveError = "Edit this task to fit \(PlannerTodoFile.maxTitleLength) characters."
                } catch {
                    saveError = "Couldn’t save to Tasks. Try again."
                }
            } label: {
                Text("Add to Tasks")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MacSettingsTheme.accent)
                    .frame(width: 84, height: 24)
            }
            .buttonStyle(MacButtonInteractionStyle(outline: MacSettingsTheme.accent, focused: addFocused))
            .focused($addFocused)
            .accessibilityLabel("Add to Tasks: \(task.task)")
        }
    }

    private struct LinearTaskActionLogo: View {
        var body: some View {
            Group {
                if let image = UsefulLinkIconAsset.image(for: "linear") {
                    Image(nsImage: image)
                        .resizable()
                        .renderingMode(.template)
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    LinearTaskFallbackLogo()
                }
            }
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)
        }
    }

    private struct LinearTaskFallbackLogo: View {
        var body: some View {
            ZStack {
                Circle()
                    .strokeBorder(Color.white.opacity(0.86), lineWidth: 1.1)
                VStack(alignment: .leading, spacing: 1.2) {
                    Capsule().frame(width: 5.5, height: 1.1)
                    Capsule().frame(width: 8.5, height: 1.1)
                    Capsule().frame(width: 6.5, height: 1.1)
                }
                .rotationEffect(.degrees(45))
                .foregroundStyle(Color.white.opacity(0.86))
            }
        }
    }

}

private struct MeetingTaskEditor: View {
    @ObservedObject var edit: MeetingTaskEdit
    let added: Bool
    let cancel: () -> Void
    let save: () -> Void
    @FocusState private var focus: Field?
    @State private var hovered: Field?

    private enum Field: String {
        case text = "Task", assignee = "Assignee", deadline = "Deadline", comment = "Comment"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            field(.text, text: $edit.text)
            HStack(spacing: 8) {
                field(.assignee, text: $edit.assignee, icon: "person.fill")
                field(.deadline, text: $edit.deadline, icon: "calendar")
            }
            field(.comment, text: $edit.comment, icon: "text.bubble")
            if let error = edit.error {
                Text(error).font(.system(size: 12)).foregroundStyle(MacSettingsTheme.red)
            }
            HStack(spacing: 8) {
                if added {
                    Label("Added", systemImage: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MacSettingsTheme.green)
                }
                Spacer(minLength: 0)
                MacButton(title: "Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                MacButton(title: "Save", style: .primary, isEnabled: edit.updated != nil, action: save)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 2)
        }
        .disabled(edit.saving)
        .onAppear { focus = .text }
        .onSubmit { if !edit.saving && edit.updated != nil { save() } }
        .onExitCommand { if !edit.saving { cancel() } }
    }

    private func field(_ field: Field, text: Binding<String>, icon: String? = nil) -> some View {
        let focused = focus == field
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .accessibilityHidden(true)
            }
            TextField(field.rawValue, text: text, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .font(.system(size: field == .text ? 15 : 13, weight: field == .text ? .medium : .regular))
                .foregroundStyle(MacSettingsTheme.text)
                .focused($focus, equals: field)
                .accessibilityLabel(field.rawValue)
                .switchLayoutOnTyping()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(MacSettingsTheme.fieldBg, in: shape)
        .overlay(shape.strokeBorder(focused ? MacSettingsTheme.accent : MacSettingsTheme.switchBorder,
                                    lineWidth: focused ? 2 : hovered == field && !edit.saving ? 1 : 0.5))
        .contentShape(shape)
        .onHover { hovering in
            if hovering { hovered = field } else if hovered == field { hovered = nil }
        }
        .onTapGesture { focus = field }
    }
}
