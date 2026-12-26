import SwiftUI

struct TodoMoveProjectButton: View {
    @ObservedObject var model: TodoHoverModel
    let id: UUID
    @FocusState private var focused: Bool

    var body: some View {
        Button {
            model.showProjects(.move(id))
        } label: {
            Text("Move to project")
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 8).frame(height: 22)
                .foregroundStyle(.white.opacity(0.94))
                .contentShape(Rectangle())
        }
        .buttonStyle(TodoHeaderButtonStyle(focused: focused))
        .focused($focused)
        .accessibilityLabel("Move to project")
        .help("Move to project")
    }
}

/// Keep capture and project drafts separate when switching in either host.
struct TodoNewProjectField: View {
    @ObservedObject var model: TodoHoverModel
    @FocusState private var focused: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        TextField("New project, press Return", text: $model.projectDraft)
            .switchLayoutOnTyping()
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(.white)
            .padding(.horizontal, 10).frame(height: 32)
            .background(.white.opacity(hovered && enabled ? 0.15 : 0.1), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.white.opacity(focused && enabled ? 0.7 : 0.18), lineWidth: 1))
            .opacity(enabled ? 1 : 0.42)
            .onHover { hovered = $0 }
            .focused($focused)
            .onSubmit { model.createProject() }
            .onExitCommand { model.showProjects(nil) }
            .task {
                await Task.yield()
                // Moving a task offers destinations without asking to type.
                if !Task.isCancelled, !model.detached || model.picker == .filter { focused = true }
            }
            .accessibilityLabel("New project name. Press Return to create")
    }
}

struct TodoProjectChoices: View {
    @ObservedObject var model: TodoHoverModel
    let picker: TodoHoverModel.ProjectPicker
    let projects: [String]
    @FocusState private var focused: TodoHoverModel.ProjectFilter?

    private var current: TodoHoverModel.ProjectFilter {
        switch picker {
        case .filter: model.filter
        case .move(let id):
            model.store.archive.tasks.first { $0.id == id }?.project.map(TodoHoverModel.ProjectFilter.named) ?? .unassigned
        }
    }

    var body: some View {
        if picker == .filter { choice(.all) }
        choice(.unassigned)
        ForEach(projects, id: \.self) { name in
            choice(.named(name))
        }
    }

    private func choice(_ option: TodoHoverModel.ProjectFilter) -> some View {
        let selected = option == current
        return Button {
            model.chooseProject(option)
        } label: {
            HStack(spacing: 8) {
                Text(option.label).lineLimit(2).truncationMode(.middle)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)) }
            }
            .font(.system(size: 12, weight: selected ? .medium : .regular))
            .foregroundStyle(.white.opacity(0.96))
            .padding(.horizontal, 9).frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(TodoHeaderButtonStyle(focused: focused == option))
        .focused($focused, equals: option)
        .disabled(picker != .filter && !model.store.canWrite)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(option.label)
        .padding(.bottom, 3)
    }
}
