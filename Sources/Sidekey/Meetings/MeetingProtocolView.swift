import AppKit
import SwiftUI
import WhytapCaseKit

/// Structured renderer for a parsed `MeetingProtocol`. Title + description,
/// then Tasks / Decisions / Other. Each task is a discrete card carrying its
/// fields. When Linear is connected the host can provide `onTaskTap`, and each
/// task gets a small action chip that opens Linear's pre-filled issue form.
/// Styled with the shared Settings tokens, same reading column as the note.
@MainActor
struct MeetingProtocolView: View {

    let note: MeetingProtocol
    @ObservedObject var model: MeetingDetailModel
    /// Optional external tracker action, independent of the local To-do list.
    var onTaskTap: ((MeetingTask) -> Void)?

    private static let columnWidth: CGFloat = 680
    private let headingColor = MacSettingsTheme.text
    private let bodyColor = MacSettingsTheme.text
    private let mutedColor = MacSettingsTheme.text2

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(note.name)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(headingColor)
                    .padding(.bottom, note.description.isEmpty ? 8 : 4)

                if !note.description.isEmpty {
                    Text(note.description)
                        .font(.system(size: 15))
                        .foregroundStyle(bodyColor)
                        .lineSpacing(4)
                        .padding(.bottom, 8)
                }

                if !note.tasks.isEmpty {
                    section(note.header(at: 0, fallback: "Tasks")) {
                        VStack(spacing: 8) {
                            if let meetingID = model.currentMeetingId, let todoStore = model.todoStore {
                                MeetingTaskCards(tasks: note.tasks, meetingID: meetingID,
                                                 store: todoStore, model: model, onTap: onTaskTap)
                            } else {
                                ForEach(note.tasks) { task in TaskRow(task: task, model: model, onTap: onTaskTap) }
                            }
                        }
                        .id(model.currentMeetingId)
                        .onAppear { model.todoStore?.refreshFromDisk() }
                    }
                }

                if !note.decisions.isEmpty {
                    section(note.header(at: 1, fallback: "Decisions")) {
                        items(note.decisions)
                    }
                }

                if !note.other.isEmpty {
                    section(note.header(at: 2, fallback: "Other")) {
                        items(note.other)
                    }
                }
            }
            .frame(maxWidth: Self.columnWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 36)
            .padding(.top, 24)
            .padding(.bottom, 96)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        Text(title)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(headingColor)
            .padding(.top, 22)
            .padding(.bottom, 8)
        content()
    }

    private func items(_ list: [MeetingProtocolItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(list) { item in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").font(.system(size: 15)).foregroundStyle(mutedColor)
                        Text(item.text)
                            .font(.system(size: 15))
                            .foregroundStyle(bodyColor)
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let comment = item.comment {
                        Text(comment)
                            .font(.system(size: 12.5))
                            .foregroundStyle(mutedColor)
                            .padding(.leading, 23)
                    }
                }
            }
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
        ForEach(tasks) { task in
            let todo = MeetingTaskTodo(meetingID: meetingID, task: task)
            TaskRow(task: task, model: model, onTap: onTap, added: saved.contains(todo.reference),
                    addTodo: { try todo.add(to: store) })
        }
    }
}

/// One task as a discrete card: text + assignee/deadline chips + comment.
/// `onTap` renders a compact Linear action chip when the integration is live.
private struct TaskRow: View {
    let task: MeetingTask
    @ObservedObject var model: MeetingDetailModel
    var onTap: ((MeetingTask) -> Void)?
    var added = false
    var addTodo: (() throws -> Void)?

    @State private var hovering = false
    @State private var saveError: String?
    @FocusState private var addFocused: Bool
    @FocusState private var editFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let edit = model.taskEdit, edit.original.id == task.id {
                MeetingTaskEditor(edit: edit, added: added, cancel: model.cancelEdit) {
                    Task { await model.saveTaskEdit() }
                }
            } else {
                card
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(hovering && onTap != nil ? MacSettingsTheme.hover : MacSettingsTheme.bgCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(MacSettingsTheme.sep, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering = $0 }
        .onChange(of: task) { saveError = nil }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Text(task.task)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(MacSettingsTheme.text)
                    .lineSpacing(3)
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
                    .buttonStyle(.plain)
                    .help("Open pre-filled Linear issue")
                }
            }

            if let comment = task.comment {
                Text(comment)
                    .font(.system(size: 12.5))
                    .foregroundStyle(MacSettingsTheme.text2)
            }

            if let saveError, !added {
                Text(saveError)
                    .font(.system(size: 12))
                    .foregroundStyle(MacSettingsTheme.red)
            }

            if addTodo != nil || task.assignee != nil || task.deadline != nil {
                HStack(alignment: .bottom, spacing: 6) {
                    if task.assignee != nil || task.deadline != nil {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) { chips }.fixedSize()
                            VStack(alignment: .leading, spacing: 4) { chips }
                        }
                        .frame(minHeight: 24)
                    }
                    Spacer(minLength: 0)
                    if let addTodo { todoButton(addTodo).fixedSize() }
                }
            }
        }
    }

    @ViewBuilder private var chips: some View {
        if let assignee = task.assignee {
            chip(assignee, systemImage: "person.fill", tint: MacSettingsTheme.text2)
        }
        if let deadline = task.deadline {
            chip(deadline, systemImage: "calendar", tint: MacSettingsTheme.accent)
        }
    }

    @ViewBuilder private func todoButton(_ add: @escaping () throws -> Void) -> some View {
        if added {
            Label("Added", systemImage: "checkmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MacSettingsTheme.green)
                .frame(width: 84, height: 24)
                .accessibilityLabel("Added to To-do: \(task.task)")
        } else {
            Button {
                do {
                    try add()
                    saveError = nil
                } catch let error as PlannerTodoFile.Failure where error.code == "title_too_long" {
                    saveError = "Edit this task to fit \(PlannerTodoFile.maxTitleLength) characters."
                } catch {
                    saveError = "Couldn’t save to To-do. Try again."
                }
            } label: {
                Text("Add to-do")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MacSettingsTheme.accent)
                    .frame(width: 84, height: 24)
            }
            .buttonStyle(MacButtonInteractionStyle(background: MacSettingsTheme.accent.opacity(0.05),
                                                   outline: MacSettingsTheme.accent, focused: addFocused,
                                                   cornerRadius: 9))
            .focused($addFocused)
            .accessibilityLabel("Add to-do: \(task.task)")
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

    private func chip(_ text: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
            Text(text).font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(MacSettingsTheme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 11).fill(MacSettingsTheme.controlBg))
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
