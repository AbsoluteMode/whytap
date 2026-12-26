import SwiftUI
import WhytapCaseKit

// WHY: .project-docs/decisions/2026-10-20-todo-hover.md
// WHY: .project-docs/decisions/2026-11-03-todo-tree.md
// WHY: .project-docs/decisions/2026-11-30-smart-todo.md
/// Ordinary openings retain the draft. Closing a floating panel also retains
/// the current task, editor and History until the next explicit opening.
/// Completed rows stay available for undo during this opening.
@MainActor
final class TodoHoverModel: ObservableObject {
    static let shared = TodoHoverModel(store: .shared, activityChanged: { AppState.shared.todoActive = $0 })
    let store: PlannerStore
    @Published var draft = "" {
        didSet {
            guard draft != oldValue else { return }
            if preferredGroup != nil { preferredGroup = nil }
            validationMessage = nil
            publishActivity()
        }
    }

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    // A counter or a notification explicitly requests the entire group.
    // Keep unsaved text and resume filtering on the next edit.
    var searchText: String { preferredGroup == nil ? trimmedDraft : "" }

    enum ProjectFilter: Hashable {
        case all, unassigned, named(String)

        var name: String? { if case .named(let name) = self { name } else { nil } }
        var label: String {
            switch self {
            case .all: "All projects"
            case .unassigned: "No project"
            case .named(let name): name
            }
        }
    }

    enum ProjectPicker: Hashable { case filter, move(UUID) }
    @Published private(set) var filter: ProjectFilter = .all
    @Published private(set) var statusFilter: TodoCompactStatus?
    var filtersActive: Bool { filter != .all || (!showingHistory && statusFilter != nil) }
    var filterDescription: String {
        if showingHistory { return filter.label }
        return filter.label + " · " + (statusFilter?.title ?? "All statuses")
    }

    /// Menu actions never assign projects, even if a different picker took over.
    func applyFilters(project: ProjectFilter, status: TodoCompactStatus?) {
        guard picker == nil else { return }
        resetCompletion()
        TodoHoverPreviewState.shared.anchor = nil
        preferredGroup = nil
        scrollID = nil
        if project != filter { opened = nil }
        filter = project
        statusFilter = status
    }

    @Published private(set) var picker: ProjectPicker?
    @Published var projectDraft = "" {
        didSet {
            guard projectDraft != oldValue else { return }
            validationMessage = nil
            publishActivity()
        }
    }

    func showProjects(_ mode: ProjectPicker?) {
        resetCompletion()
        TodoHoverPreviewState.shared.anchor = nil
        validationMessage = nil
        projectDraft = ""
        picker = mode
    }

    func chooseProject(_ selection: ProjectFilter) {
        do {
            if case .move(let taskID) = picker {
                try store.editTasks { nodes in
                    let name = try selection.name.map { try TodoTree.projectName($0, in: store.projects) }
                    try TodoTree.update(taskID, project: .set(name), in: &nodes, now: Date())
                }
                if filter != .all && selection != filter { opened = nil }
                showProjects(nil)
            } else {
                showProjects(nil)
                applyFilters(project: selection, status: statusFilter)
            }
        } catch let error as PlannerTodoFile.Failure {
            validationMessage = error.message
        } catch {
            validationMessage = "Couldn’t move the task."
        }
    }

    func createProject() {
        if case .move = picker {
            chooseProject(.named(projectDraft))
            return
        }
        do {
            let name = try store.createProject(projectDraft)
            showingHistory = false
            chooseProject(.named(name))
        } catch let error as PlannerTodoFile.Failure {
            validationMessage = error.message
        } catch {
            validationMessage = "Couldn’t create the project."
        }
    }

    @Published var showingHistory = false {
        didSet { if showingHistory { preferredGroup = nil; resetCompletion() } }
    }
    @Published private(set) var completedThisOpening: Set<UUID> = []
    @Published private(set) var striking: Set<UUID> = []
    private var strokes: Set<UUID> = []
    @Published private(set) var exiting: Set<UUID> = []
    var materialized: Set<UUID> = []
    @Published private(set) var validationMessage: String?
    @Published private(set) var lastAddedID: UUID?
    /// The one top-level task shown with its details and subtasks; every other
    /// task is a single line.
    @Published private(set) var opened: UUID?
    /// One inline editor at a time: a new subtask, a status or a title.
    @Published var editor: TodoInlineEditor? {
        didSet { if editor?.text != oldValue?.text { validationMessage = nil }; publishActivity() }
    }
    private(set) var visible = false
    @Published private(set) var detached = false
    private var resumeOpening = false

    // Each host owns its binding. A disappearing list can still report its
    // last visible row after the other host has taken over.
    @MainActor @Observable final class ListPosition {
        var id: UUID?
    }
    fileprivate let edgePosition = ListPosition()
    fileprivate let floatingPosition = ListPosition()
    private var position: ListPosition { detached ? floatingPosition : edgePosition }
    var scrollID: UUID? {
        get { position.id }
        set { position.id = newValue }
    }

    @Published private(set) var preferredGroup: TodoCompactStatus?

    /// Scope the ordering to this presentation. Persisted task order and
    /// status never change, and children travel with their original parent.
    func prioritize(_ group: TodoCompactStatus?) {
        // A counter requests the whole project with one group first. The
        // chevron simply restores the previous filtered list.
        if group != nil { statusFilter = nil }
        preferredGroup = group
        scrollID = rows.first?.id
    }

    func detach() {
        guard visible, !detached else { return }
        floatingPosition.id = edgePosition.id
        detached = true
        TodoHoverPreviewState.shared.anchor = nil
    }

    func returnToIsland() {
        guard detached else { return }
        resetCompletion()
        preferredGroup = nil
        edgePosition.id = floatingPosition.id
        detached = false
        resumeOpening = true
        visible = false
        publishActivity()
    }

    private let activityChanged: (Bool) -> Void

    init(store: PlannerStore, activityChanged: @escaping (Bool) -> Void = { _ in }) {
        self.store = store
        self.activityChanged = activityChanged
    }

    func begin() {
        guard !visible else { return }
        // Shows tasks agents added through the file while the panel was closed.
        store.refreshFromDisk()
        visible = true
        if resumeOpening {
            resumeOpening = false
            publishActivity()
            return
        }
        if let name = filter.name, !store.projects.contains(name) { filter = .all }
        if projectDraft.isEmpty { picker = nil }
        scrollID = nil
        completedThisOpening = []
        showingHistory = false
        validationMessage = nil
        lastAddedID = nil
        editor = nil
        opened = nil
        TodoHoverPreviewState.shared.anchor = nil
        publishActivity()
    }

    func end() {
        guard !detached else { return }
        resetCompletion()
        visible = false
        TodoHoverPreviewState.shared.anchor = nil
        publishActivity()
    }

    var tasks: [PlannerTask] { rows.map(\.task) }

    /// Active view: top-level tasks, open ones before those closed in this
    /// opening; the opened task is followed by its whole subtree. History:
    /// closed tasks, newest first, each with its parent's title.
    var rows: [TodoHoverRowModel] {
        rows(holding: striking.union(exiting))
    }

    /// Search and status narrow the expanded list only. Compact counts
    /// and notifications still cover the selected project.
    var compactSnapshot: TodoCompactSnapshot {
        TodoCompactSnapshot(rows: rows(holding: [], compact: true))
    }

    private func rows(holding: Set<UUID>, compact: Bool = false) -> [TodoHoverRowModel] {
        let tasks = filter == .all ? store.archive.tasks : store.archive.tasks.filter { $0.project == filter.name }
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if showingHistory {
            return tasks.filter(\.completed).sorted {
                // Legacy completed tasks have no known completion time.
                ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast)
            }.map { TodoHoverRowModel(task: $0, depth: 0, childCount: 0, parentTitle: $0.parentID.flatMap { byID[$0]?.title }) }
        }
        let group = compact ? nil : statusFilter
        let shown: (TodoNode) -> Bool = { node in
            guard !node.completed || self.completedThisOpening.contains(node.id) else { return false }
            // Match the root, retaining its whole subtree in the original order.
            guard let group, node.parentID == nil else { return true }
            return TodoCompactStatus.classify(node.status) == group
        }
        let nodes = tasks.map(\.node)
        let query = compact ? "" : searchText
        var wholeBranch = query.isEmpty ? opened : nil
        var matches: Set<UUID> = []
        var counts: [UUID: Int] = [:]
        for node in nodes where shown(node) {
            if let parent = node.parentID { counts[parent, default: 0] += 1 }
            guard !query.isEmpty, node.title.localizedStandardContains(query) else { continue }
            if opened == node.id { wholeBranch = node.id }
            // Reveal the path to matching steps without changing which task
            // owns the detail editor. Clearing the field restores that tree.
            var next: UUID? = node.id
            while let id = next, matches.insert(id).inserted {
                next = byID[id]?.parentID
            }
        }
        let unfolded = wholeBranch.map { Set(TodoTree.descendants(of: $0, in: nodes) + [$0]) } ?? []
        let included: (TodoNode) -> Bool = { node in
            shown(node) && (query.isEmpty || matches.contains(node.id) || unfolded.contains(node.id))
        }
        let sortedAsDone: (TodoNode) -> Bool = { $0.completed && !holding.contains($0.id) }
        let first = preferredGroup.map { group in
            Set(nodes.lazy.filter { $0.parentID == nil && TodoCompactStatus.classify($0.status) == group }.map(\.id))
        } ?? []
        return TodoTree.ordered(nodes, include: included, descend: { !query.isEmpty || unfolded.contains($0.id) }, before: { lhs, rhs in
            if sortedAsDone(lhs) != sortedAsDone(rhs) { return !sortedAsDone(lhs) }
            if !sortedAsDone(lhs), first.contains(lhs.id) != first.contains(rhs.id) { return first.contains(lhs.id) }
            return nil
        }).compactMap { entry in
            byID[entry.node.id].map {
                TodoHoverRowModel(task: $0, depth: entry.depth,
                                  childCount: counts[entry.node.id, default: 0], parentTitle: nil)
            }
        }
    }

    enum SubtaskEligibility { case allowed, tooDeep, completed }
    static let actionSlotWidth: CGFloat = 18

    /// One rule for the hover "+" and the context menu: open tasks above the
    /// deepest level. The deepest level shows the button disabled.
    static func subtaskEligibility(for row: TodoHoverRowModel) -> SubtaskEligibility {
        if row.task.completed { return .completed }
        return row.depth + 1 < TodoTree.maxDepth ? .allowed : .tooDeep
    }

    /// Opens a top-level task (details, history, subtasks) or closes the open one.
    func toggleOpened(_ id: UUID) {
        guard store.archive.tasks.contains(where: { $0.id == id && $0.parentID == nil }) else { return }
        opened = opened == id ? nil : id
    }

    private func root(of id: UUID) -> UUID {
        let parents = Dictionary(store.archive.tasks.map { ($0.id, $0.parentID) }, uniquingKeysWith: { first, _ in first })
        var current = id
        // A valid archive has no cycles and at most TodoTree.maxDepth levels.
        for _ in 0..<TodoTree.maxDepth { guard let parent = parents[current] ?? nil else { break }; current = parent }
        return current
    }

    func beginEditing(_ kind: TodoInlineEditor.Kind) {
        guard let task = store.archive.tasks.first(where: { $0.id == kind.taskID }) else { return }
        switch kind {
        case .subtask:
            guard !task.completed, TodoTree.depth(of: task.id, in: store.archive.tasks.map(\.node)) < TodoTree.maxDepth else { return }
            editor = TodoInlineEditor(kind: kind, text: ""); opened = root(of: task.id)
        case .status: editor = TodoInlineEditor(kind: kind, text: task.status ?? "")
        case .title: editor = TodoInlineEditor(kind: kind, text: task.title)
        }
    }

    /// Return in an inline field. Keeps the editor and explains a rejected value.
    @discardableResult
    func commitEditor(now: Date = Date()) -> Bool {
        guard let editor else { return false }
        do {
            switch editor.kind {
            case .subtask(let parent):
                let title = editor.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { self.editor = nil; return true }
                let planned = try store.addTasks([title], under: parent, now: now)
                lastAddedID = planned.first?.id
            case .status(let id):
                try store.editTasks { try TodoTree.update(id, status: .set(editor.text), in: &$0, now: now) }
            case .title(let id):
                try store.editTasks { try TodoTree.update(id, title: editor.text, in: &$0, now: now) }
            }
        } catch let failure as PlannerTodoFile.Failure {
            validationMessage = failure.message
            return false
        } catch {
            validationMessage = store.errorMessage ?? "Couldn’t save your changes."
            return false
        }
        self.editor = nil
        return true
    }

    @discardableResult
    func submit() -> Bool {
        let title = trimmedDraft
        guard !title.isEmpty else { return false }
        let task = PlannerTask(title: title, project: filter.name)
        validationMessage = PlannerStore.validationMessage(for: task)
        guard validationMessage == nil, store.saveTask(task) else { return false }
        draft = ""
        lastAddedID = task.id
        return true
    }

    /// Closing a folder closes its open subtasks; they stay visible, struck
    /// through, until the panel closes, so one click undoes both.
    func toggle(_ id: UUID, now: Date = Date(), animated: Bool = false) {
        guard let task = store.archive.tasks.first(where: { $0.id == id }) else { return }
        let animate = animated && !showingHistory && !task.completed
        let token = UUID()
        var transaction = Transaction(animation: animate ? .timingCurve(0.35, 0, 0.2, 1, duration: 0.34) : nil)
        if animate {
            transaction.addAnimationCompletion(criteria: .removed) { [weak self] in
                guard let self, self.strokes.remove(token) != nil, self.strokes.isEmpty else { return }
                self.moveCompleted()
            }
        }
        let before = Set(store.archive.tasks.filter(\.completed).map(\.id))
        // Keep the save and presentation changes in one transaction. Only
        // the sibling sort waits until every overlapping stroke has finished.
        withTransaction(transaction) {
            guard store.setCompleted(id, !task.completed, now: now) else { return }
            let after = Set(store.archive.tasks.filter(\.completed).map(\.id))
            let closed = after.subtracting(before)
            completedThisOpening.formUnion(closed)
            completedThisOpening.subtract(before.subtracting(after))
            striking.formIntersection(after)
            exiting.formIntersection(after)
            if animate, !closed.isEmpty {
                strokes.insert(token)
                striking.formUnion(closed)
            }
        }
    }

    private func moveCompleted() {
        guard !striking.isEmpty else { return }
        let before = rows.map(\.id)
        let after = rows(holding: []).map(\.id)
        guard before != after else { striking.removeAll(); return }

        // LazyVStack drops distant destinations from layout. Let such rows
        // leave through the bottom of the viewport as their slot closes.
        let last = before.lastIndex(where: materialized.contains)
        let distant = last.map { Set(after.dropFirst($0 + 1)).intersection(striking) } ?? []
        if let scrollID, striking.contains(scrollID), let index = before.firstIndex(of: scrollID) {
            self.scrollID = after[index]
        }
        var move = Transaction(animation: .smooth(duration: 0.32))
        if #available(macOS 15, *) { move.scrollContentOffsetAdjustmentBehavior = .disabled }
        if !distant.isEmpty {
            move.addAnimationCompletion(criteria: .logicallyComplete) { [weak self] in
                self?.exiting.subtract(distant)
            }
        }
        withTransaction(move) {
            exiting.formUnion(distant)
            striking.removeAll()
        }
    }

    func resetCompletion() {
        strokes.removeAll()
        striking.removeAll()
        exiting.removeAll()
    }

    private func publishActivity() {
        let typing = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !projectDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(editor?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        activityChanged(visible || typing)
    }
}

struct TodoInlineEditor: Equatable {
    enum Kind: Equatable {
        case subtask(parent: UUID), status(UUID), title(UUID)
        var taskID: UUID {
            switch self { case .subtask(let id), .status(let id), .title(let id): id }
        }
    }
    var kind: Kind
    var text: String
}

struct TodoHoverRowModel: Identifiable, Equatable {
    let task: PlannerTask
    let depth: Int
    let childCount: Int
    let parentTitle: String?
    var id: UUID { task.id }
}

// Keep SwiftUI's scroll binding stable. Recreating a closure binding on
// refresh turns the row last reported by scrolling into a new scroll command.
// Only this modifier needs to observe the visible row, not the task tree.
private struct TodoScrollAnchor: ViewModifier {
    @Bindable var position: TodoHoverModel.ListPosition

    func body(content: Content) -> some View {
        content.scrollPosition(id: $position.id, anchor: .top)
    }
}

struct TodoHoverView: View {
    static let contentHeight: CGFloat = 290
    @Environment(\.islandEdgeStyle) private var edge
    @ObservedObject var model: TodoHoverModel
    @ObservedObject private var store: PlannerStore
    let onBack: () -> Void
    @FocusState private var inputFocused: Bool
    @FocusState private var editorFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let controller: TodoFloatingController?
    let floating: TodoFloatingController?
    @Environment(\.islandHoverNavigation) private var navigation
    @State private var panelWidth: CGFloat = 310
    @State private var listHeight: CGFloat = 0
    @State private var titlePressed = false
    @FocusState private var titleFocused: Bool
    @FocusState private var closeFocused: Bool
    @FocusState private var collapseFocused: Bool
    @State private var showsTaskInput = true

    init(model: TodoHoverModel, controller: TodoFloatingController? = nil, floating: TodoFloatingController? = nil, onBack: @escaping () -> Void) {
        self.model = model
        self.store = model.store
        self.onBack = onBack
        self.controller = controller
        self.floating = floating
    }

    @FocusState private var historyFocused: Bool
    @FocusState private var projectsFocused: Bool

    @ViewBuilder private var projectsButton: some View {
        if model.picker != nil {
            Button { model.showProjects(nil) } label: {
                Text("Cancel")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 6).frame(height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TodoHeaderButtonStyle(focused: projectsFocused))
            .focused($projectsFocused)
            .accessibilityLabel("Cancel project selection")
        } else {
            TodoFilterButton(model: model)
        }
    }

    private func lift(from frame: CGRect, moving: Bool) -> TodoFloatingController? {
        if let floating { return floating }
        guard let controller, !model.detached, model.visible else { return nil }
        controller.detach(from: frame, moving: moving, leaveIsland: onBack)
        return controller.panel == nil ? nil : controller
    }

    @ViewBuilder private var dragTitle: some View {
        let title = model.showingHistory ? "History" : HoverToolRegistry.info(for: .tasks).title
        let label = Text(title).font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, edge ? 4 : 8)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
        if let drag = floating?.panel?.drag ?? (controller == nil ? nil : navigation?.bridge.todoDrag) {
            let detach = {
                if let frame = drag.marker?.sourceFrame { _ = lift(from: frame, moving: false) }
            }
            label
                .opacity(titlePressed ? 0.72 : 1)
                .overlay(alignment: .bottomLeading) {
                    if titleFocused { Capsule().fill(.white.opacity(0.9)).frame(height: 1.5) }
                }
                .background(TodoTitleRegion(drag: drag, width: panelWidth, lift: {
                    guard let frame = drag.marker?.sourceFrame else { return nil }
                    return lift(from: frame, moving: true)
                }, press: { titlePressed = $0 }))
                .contentShape(Rectangle())
                .focusable(floating == nil)
                .focusEffectDisabled()
                .focused($titleFocused)
                .onKeyPress(keys: [.return, .space]) { _ in detach(); return .handled }
                .accessibilityLabel(title)
                .accessibilityHint(floating == nil ? "Drag to keep above windows" : "Drag to move")
                .accessibilityAction(named: Text(floating == nil ? "Detach Tasks" : "Return Tasks to the island")) {
                    if floating == nil { detach() } else { onBack() }
                }
                .help(floating == nil ? "Drag to keep Tasks above windows" : "Drag to move Tasks")
        } else {
            label
        }
    }

    private var emptyMessage: String {
        if !model.showingHistory && !model.searchText.isEmpty {
            return "No matches. Press Return to add a task."
        }
        if model.filtersActive { return "No matching tasks" }
        return model.showingHistory ? "No completed tasks" : "No tasks yet"
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: floating == nil ? 8 : 4) {
                if floating != nil {
                    Button(action: onBack) {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(TodoHeaderButtonStyle(focused: closeFocused, windowControl: true))
                    .focused($closeFocused)
                    .accessibilityLabel("Return Tasks to the island")
                    .accessibilityIdentifier("todo.return")
                    .help("Return Tasks to the island")
                } else {
                    IslandHoverBackButton(destination: "todo", action: onBack)
                        .todoDragPart(.button)
                }
                if let floating, showsTaskInput, !model.showingHistory {
                    Button(action: floating.collapse) {
                        Image(systemName: "minus").font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(TodoHeaderButtonStyle(focused: collapseFocused, windowControl: true))
                    .focused($collapseFocused)
                    .onKeyPress(.return) { floating.collapse(); return .handled }
                    .accessibilityLabel("Collapse Tasks")
                    .accessibilityIdentifier("tasks.collapse")
                    .help("Collapse Tasks")
                }
                dragTitle
                projectsButton
                Button {
                    if model.picker != nil { model.showProjects(nil) }
                    model.showingHistory.toggle()
                    inputFocused = floating == nil && !model.showingHistory && model.editor == nil
                    editorFocused = floating == nil && !model.showingHistory && model.editor != nil
                } label: {
                    Label(model.showingHistory ? HoverToolRegistry.info(for: .tasks).title : "History",
                          systemImage: model.showingHistory ? "checklist" : "clock.arrow.circlepath")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, floating == nil ? 8 : 4).frame(height: 26)
                        .contentShape(Rectangle())
                }
                .fixedSize(horizontal: true, vertical: false)
                .buttonStyle(TodoHeaderButtonStyle(focused: historyFocused))
                .focused($historyFocused)
                .accessibilityLabel(model.showingHistory ? "Show active tasks" : "Show completed task history")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.96))
            .todoDragPart(.header)

            if model.picker != nil && !model.showingHistory {
                TodoNewProjectField(model: model).disabled(!store.canWrite)
            } else
            if !model.showingHistory {
                TextField("Search tasks · Return to add", text: $model.draft)
                    .switchLayoutOnTyping()
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 32)
                    .modifier(IslandFieldSurface(radius: 10))
                    .focused($inputFocused)
                    .onSubmit {
                        guard model.submit() else { return }
                        inputFocused = floating == nil
                        floating?.panel?.endTextEntry()
                    }
                    .onKeyPress(.escape) {
                        guard let floating else { return .ignored }
                        inputFocused = false
                        floating.panel?.endTextEntry()
                        return .handled
                    }
                    .disabled(!store.canWrite)
                    .accessibilityLabel("Search tasks or add a task")
                    .accessibilityHint("Type to filter by title. Press Return to add a new task.")
                    .onAppear { showsTaskInput = true }
                    .onDisappear { showsTaskInput = false }
            }

            if let message = (model.showingHistory && model.picker == nil ? nil : model.validationMessage) ?? store.errorMessage {
                VStack(alignment: .leading, spacing: 4) {
                    Text(message).font(.system(size: 11)).foregroundStyle(.white)
                    if !store.canWrite { Button("Retry") { store.reload() } }
                }
                .fixedSize(horizontal: false, vertical: floating != nil)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(.red.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                .todoDragPart(.message)
                .accessibilityElement(children: .contain)
            }

            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        let rows = model.rows
                        if let picker = model.picker {
                            if model.showingHistory {
                                TodoNewProjectField(model: model).disabled(!store.canWrite).padding(.bottom, 8)
                            }
                            TodoProjectChoices(model: model, picker: picker, projects: store.projects)
                        } else if rows.isEmpty {
                            Text(emptyMessage)
                                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.76))
                                .frame(maxWidth: .infinity).padding(.vertical, edge ? 13 : 28)
                                .todoDragPart(.empty)
                        } else {
                            // Search can expose steps in several branches. Keep the
                            // actions immediately below the one explicitly opened.
                            let opened = model.showingHistory ? nil : rows.first { $0.id == model.opened }?.task
                            let actionsAfter = opened.map { root in
                                rows.drop(while: { $0.id != root.id }).dropFirst()
                                    .prefix(while: { $0.depth > 0 }).last?.id ?? root.id
                            }
                            ForEach(rows) { row in
                                let separated = row.depth == 0 && row.id != rows.first?.id
                                VStack(spacing: 0) {
                                    TodoHoverRow(row: row, showingHistory: model.showingHistory, model: model,
                                                 editorFocused: $editorFocused)
                                        .disabled(!store.canWrite)
                                    if !model.showingHistory, model.editor?.kind == .subtask(parent: row.id) {
                                        TodoInlineField(placeholder: edge ? "Subtask, then Return" : "Subtask, press Enter", depth: row.depth + 1,
                                                        model: model, focused: $editorFocused)
                                    }
                                    if let opened, row.id == actionsAfter {
                                        TodoTaskActions(task: opened, model: model, editorFocused: $editorFocused)
                                            .disabled(!store.canWrite)
                                    }
                                }
                                .todoDragPart(.row)
                                // Keep the gap draggable without covering task controls.
                                .padding(.top, separated ? 3 : 0)
                                .overlay(alignment: .top) {
                                    if separated {
                                        Rectangle().fill(.white.opacity(0.135)).frame(height: 0.5)
                                            .padding(.top, 1).padding(.leading, 27)
                                            .allowsHitTesting(false).accessibilityHidden(true)
                                    }
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(height: model.exiting.contains(row.id) ? 0 : nil, alignment: .top)
                                .offset(y: model.exiting.contains(row.id) ? listHeight + 40 : 0)
                                .onAppear { model.materialized.insert(row.id) }
                                .onDisappear { model.materialized.remove(row.id) }
                                .zIndex(row.task.completed ? 1 : 0)
                            }
                        }
                    }
                    .background {
                        if floating != nil {
                            GeometryReader { proxy in
                                Color.clear.preference(key: TodoPanelMeasurement.self,
                                                       value: .init(rows: proxy.size.height))
                            }
                            .allowsHitTesting(false)
                        }
                    }
                    .scrollTargetLayout()
                    .todoDragPart(.contents)
                    .edgeContentHeight(.tasks, adding: model.showingHistory ? 58 : 98)
                }
                .modifier(TodoScrollAnchor(position: floating == nil ? model.edgePosition : model.floatingPosition))
                .scrollIndicators(.visible)
                .background {
                    if floating != nil {
                        GeometryReader { proxy in
                            let top = proxy.frame(in: .named(HistoryHoverView.hoverZoneSpaceName)).minY
                            Color.clear.preference(key: TodoPanelMeasurement.self,
                                                   value: .init(controls: top + 12))
                        }
                        .allowsHitTesting(false)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .todoDragPart(.viewport)
                .id(model.showingHistory)
                .id(model.filter)
                .id(model.statusFilter)
                .id(model.picker)
                .onChange(of: model.searchText) { _, query in
                    if !query.isEmpty, let first = model.rows.first {
                        scroll.scrollTo(first.id, anchor: .top)
                    }
                }
                .onChange(of: model.lastAddedID) { _, id in
                    if let id, !model.showingHistory { scroll.scrollTo(id, anchor: .bottom) }
                }
            }
        }
        .padding(12)
        .frame(height: floating == nil && !edge ? Self.contentHeight : nil)
        .transformPreference(EdgeContentHeight.self) { size in
            if model.validationMessage != nil || store.errorMessage != nil {
                size = nil
            } else if let height = size?.height, height > Self.contentHeight {
                // Edge already caps Tasks here. Keep changing LazyVStack estimates
                // above that cap from invalidating the entire drawer during scroll.
                size = EdgeContentHeight(mode: .tasks, height: Self.contentHeight)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { panelWidth = $0 }
        .task {
            guard floating == nil else { return }
            await Task.yield()
            guard !Task.isCancelled, !model.detached, !model.showingHistory, model.picker == nil else { return }
            if model.editor != nil { editorFocused = true } else { inputFocused = true }
        }
        .onChange(of: model.picker) { _, picker in
            if let floating {
                if picker == .filter { floating.panel?.beginTextEntry() }
                else if picker == nil { floating.panel?.endTextEntry() }
            } else if picker == nil && !model.showingHistory {
                if model.editor != nil { editorFocused = true } else { inputFocused = true }
            }
        }
        .onChange(of: model.editor?.kind) { _, kind in
            if kind != nil {
                floating?.panel?.beginTextEntry()
                editorFocused = true
            } else {
                floating?.panel?.endTextEntry()
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { model.resetCompletion() }
        }
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
        .todoDragBackground(floating?.panel?.drag ?? (controller == nil ? nil : navigation?.bridge.todoDrag))
    }
}

struct TodoHeaderButtonStyle: ButtonStyle {
    let focused: Bool
    var windowControl = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && hovered
        let pressed = enabled && configuration.isPressed
        let opacity = pressed ? 0.54 : (active || focused ? 1.0 : 0.82)
        configuration.label
            .scaleEffect(!windowControl || reduceMotion ? 1 : pressed ? 0.86 : active ? 1.16 : 1)
            .opacity(windowControl ? opacity : 1)
            .shadow(color: .white.opacity(windowControl && active && !pressed ? 0.48 : 0), radius: 3)
            .animation(reduceMotion || !windowControl ? nil : .easeOut(duration: 0.14), value: active)
            .animation(reduceMotion || !windowControl ? nil : .easeOut(duration: 0.07), value: pressed)
            .contentShape(Rectangle())
            .background(TodoHeaderButtonChrome(windowControl: windowControl,
                                              hovered: active, pressed: pressed,
                                              focused: focused, enabled: enabled))
            .todoDragPart(.button)
            .opacity(enabled ? 1 : 0.42)
            .onHover { hovered = enabled && $0 }
    }
}

private struct TodoHeaderButtonChrome: View {
    let windowControl: Bool
    let hovered: Bool
    let pressed: Bool
    let focused: Bool
    let enabled: Bool

    var body: some View {
        if windowControl {
            RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(focused ? 0.84 : 0))
        } else {
            IslandHoverBackSurface(hovered: hovered, pressed: pressed, focused: focused, enabled: enabled)
        }
    }
}

/// Indent per tree level; five levels still leave room for the title.
private let todoIndent: CGFloat = 14

private struct TodoHoverRow: View {
    @Environment(\.islandEdgeStyle) private var edge
    @FocusState private var addFocused: Bool
    @FocusState private var titleFocused: Bool
    @State private var pendingHandoffRemoval: TodoHandoff?
    @State private var hoveringTitle = false
    @State private var hoveringCheck = false
    @FocusState private var checkFocused: Bool
    @Environment(\.isEnabled) private var enabled
    let row: TodoHoverRowModel
    let showingHistory: Bool
    @ObservedObject var model: TodoHoverModel
    var editorFocused: FocusState<Bool>.Binding
    @State private var hovering = false
    @State private var rowFrame: CGRect = .zero
    @State private var textWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func toggle() {
        model.toggle(task.id, animated: !reduceMotion)
    }

    private var task: PlannerTask { row.task }
    private var isOpen: Bool { !showingHistory && model.opened == task.id }
    /// How many steps the closed row hides, in words: a bare number says nothing.
    private var stepsLabel: String? {
        guard row.childCount > 0, row.depth == 0, !isOpen, !showingHistory else { return nil }
        return row.childCount == 1 ? "1 step" : "\(row.childCount) steps"
    }
    private var preview: TodoTaskPreview {
        TodoTaskPreview(task: task, status: task.status ?? stepsLabel, parent: row.parentTitle)
    }

    private var tooltip: Text {
        let show = model.detached && !isOpen && model.editor == nil && preview.isUseful(textWidth: textWidth)
        return Text(verbatim: show ? preview.text : "")
    }

    private func reportPreview() {
        let show = !model.detached && hovering && model.editor == nil && !isOpen
            && preview.isUseful(textWidth: textWidth)
        TodoHoverPreviewState.shared.schedule(task.id, show ? rowFrame : nil)
    }
    private func activateTitle() {
        // A top-level task opens its details. Its circle completes it.
        if row.depth == 0, !showingHistory { model.toggleOpened(task.id) } else { toggle() }
    }

    private var editingStatus: Bool { model.editor?.kind == .status(task.id) }
    private var editingTitle: Bool { model.editor?.kind == .title(task.id) }

    var body: some View {
        let root = row.depth == 0
        let status = task.status.map(TodoCompactStatus.rowText)
        let review = preview.reviewCaption
        let awaitsReview = review != nil && !task.completed
        let caption = review ?? (root && !showingHistory ? status?.label ?? stepsLabel : task.status)
        let inset: CGFloat = root ? (caption == nil ? 6 : 8) : 2
        HStack(alignment: .top, spacing: root ? 9 : 6) {
            Button(action: toggle) {
                Image(systemName: task.completed ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: root ? 14 : 11.5))
                    .frame(width: root ? 16 : 13, height: root ? 18 : 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TodoCheckStyle(completed: task.completed, hovered: hoveringCheck, focused: checkFocused))
            .focused($checkFocused)
            .focusEffectDisabled()
            .onHover { hoveringCheck = enabled && $0 }
            .onDisappear { hoveringCheck = false }
            .accessibilityLabel(awaitsReview ? "Подтвердить готовность задачи «\(task.title)»"
                                : task.completed ? "Reopen \(task.title)" : "Complete \(task.title)")
            .accessibilityHint(row.childCount > 0 && !task.completed ? "Also completes its subtasks" : "")

            VStack(alignment: .leading, spacing: 2) {
                if editingTitle {
                    TodoInlineField(placeholder: "Task title", depth: 0, model: model, focused: editorFocused)
                } else {
                    Button(action: activateTitle) {
                        TodoCompletionTitle(title: task.title, completed: task.completed)
                            .font(.system(size: root ? 13 : 11.5, weight: root ? .medium : .regular))
                            .lineLimit(isOpen ? nil : caption == nil ? 2 : 1).truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: edge ? .infinity : nil, minHeight: root ? 18 : 16, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TodoTaskTitleStyle(completed: task.completed, hovered: hoveringTitle, focused: titleFocused))
                    .focused($titleFocused)
                    .focusEffectDisabled()
                    .onHover { hoveringTitle = enabled && $0 }
                    .onDisappear { hoveringTitle = false }
                    .accessibilityHint(row.depth == 0 && !showingHistory ? (isOpen ? "Hides details" : "Shows details") : "")
                }
                if editingStatus {
                    TodoInlineField(placeholder: edge ? "Status (leave blank to clear)" : "Status, press Enter (empty clears)", depth: 0, model: model, focused: editorFocused)
                } else if let caption {
                    Text(caption).font(.system(size: 11.5))
                        .lineLimit(isOpen ? nil : awaitsReview ? 3 : 1).truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.white.opacity(task.completed ? 0.55 : awaitsReview ? 0.78 : 0.68))
                        .accessibilityLabel(task.status == nil ? caption : "Status: \(caption)")
                }
                if task.handoff != nil || task.dashID != nil {
                    TodoDashLinks(task: task, store: model.store)
                }
                if isOpen {
                    TodoDetailsBlock(task: task, instruction: editingStatus ? nil : status?.instruction,
                                     instructionInCaption: awaitsReview)
                }
                if showingHistory {
                    Text([task.completedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Completion time unknown",
                          row.parentTitle.map { "in \($0)" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            .help(tooltip)

            if !showingHistory, row.depth == 0 {
                EmptyView()
            } else if !showingHistory {
                // A fixed slot: showing the button on hover never reflows the title.
                let eligibility = TodoHoverModel.subtaskEligibility(for: row)
                Button { model.beginEditing(.subtask(parent: task.id)); editorFocused.wrappedValue = true } label: {
                    Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                        .frame(width: TodoHoverModel.actionSlotWidth, height: 18)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(IslandActionButtonStyle(radius: 9))
                .focused($addFocused)
                .disabled(eligibility != .allowed || model.editor != nil)
                .opacity((hovering || addFocused) && model.editor == nil && eligibility != .completed ? (eligibility == .allowed ? 1 : 0.35) : 0)
                .allowsHitTesting((hovering || addFocused) && eligibility == .allowed && model.editor == nil)
                .help(eligibility == .tooDeep ? "Tasks supports \(TodoTree.maxDepth) levels" : "Add subtask")
                .accessibilityHidden(eligibility == .completed)
                .accessibilityLabel("Add subtask to \(task.title)")
            }
        }
        .padding(.leading, root ? 2 : 27 + CGFloat(row.depth - 1) * todoIndent)
        .padding(.trailing, 2)
        .padding(.top, inset)
        .padding(.bottom, isOpen ? 4 : inset)
        .frame(minHeight: root ? 32 : 0)
        .background {
            TodoMovingRowBackground(progress: task.completed && !model.striking.contains(task.id) ? 1 : 0)
        }
        .contentShape(Rectangle())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(HistoryHoverView.hoverZoneSpaceName)) } action: {
            rowFrame = $0
            if hovering { reportPreview() }
        }
        .onHover { hovering = (!edge || enabled) && $0; reportPreview() }
        .onChange(of: isOpen) { TodoHoverPreviewState.shared.set(task.id, nil) }
        .onChange(of: model.editor) { reportPreview() }
        .onDisappear { TodoHoverPreviewState.shared.set(task.id, nil) }
        .contextMenu {
            if !showingHistory {
                if !task.completed {
                    Button("Add Subtask") { model.beginEditing(.subtask(parent: task.id)); editorFocused.wrappedValue = true }
                        .disabled(TodoHoverModel.subtaskEligibility(for: row) != .allowed)
                }
                Button(task.status == nil ? "Add Status" : "Edit Status") {
                    model.beginEditing(.status(task.id)); editorFocused.wrappedValue = true
                }
                Button("Rename") { model.beginEditing(.title(task.id)); editorFocused.wrappedValue = true }
            }
            Button(task.dashID == nil ? "Attach Dash…" : "Change Dash…") {
                TodoDashControl.fromContextMenu(task: task, store: model.store)
            }
            if task.parentID == nil {
                Button("Move to Project…") { model.showProjects(.move(task.id)) }
            }
            Button(task.completed ? "Reopen" : "Complete", action: toggle)
            if let handoff = task.handoff {
                Button("Remove Handoff…", role: .destructive) {
                    TodoHoverPreviewState.shared.anchor = nil
                    pendingHandoffRemoval = handoff
                }
            }
        }
        .confirmationDialog("Remove this handoff?", isPresented: Binding(
            get: { pendingHandoffRemoval != nil }, set: { if !$0 { pendingHandoffRemoval = nil } }
        ), titleVisibility: .visible, presenting: pendingHandoffRemoval) { snapshot in
            Button("Remove Handoff", role: .destructive) {
                _ = model.store.removeHandoff(for: task.id, replacing: snapshot)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This permanently removes the handoff from “\(task.title)”. The task and any attached Dash will stay.")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(task.title)
        .accessibilityValue(awaitsReview ? "Ожидает подтверждения" : task.completed ? "Completed" : "Active")
        .accessibilityCustomContent(AccessibilityCustomContentKey("Task details"),
                                    preview.attribution.map { Text(verbatim: $0) })
        .accessibilityCustomContent("Completed at", task.completedAt.map {
            $0.formatted(date: .complete, time: .shortened)
        } ?? (task.completed ? "Unknown" : "Not completed"))
    }
}

/// Keep the hit target fixed. Only the circle responds to the pointer.
struct TodoCheckStyle: ButtonStyle {
    let completed: Bool
    let hovered: Bool
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var pressed

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && (hovered || focused)
        let down = enabled && (configuration.isPressed || pressed)
        configuration.label
            .foregroundStyle(.white.opacity(active ? 1 : completed ? 0.65 : 0.82))
            .background {
                if active { Circle().fill(.white.opacity(down ? 0.34 : 0.15)).padding(2) }
            }
            .scaleEffect(down ? 0.9 : active ? 1.1 : 1)
            .overlay {
                if enabled && focused && !hovered {
                    Circle().stroke(.white.opacity(0.9), lineWidth: 1).padding(-2)
                }
            }
            .opacity(enabled ? 1 : 0.42)
            .contentShape(Rectangle())
    }
}

/// Keep feedback on the glyphs so the title never looks like a text selection.
struct TodoTaskTitleStyle: ButtonStyle {
    let completed: Bool
    let hovered: Bool
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var pressed

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && (hovered || focused)
        configuration.label
            .foregroundStyle(.white.opacity(active ? 1 : completed ? 0.76 : 0.88))
            .underline(enabled && focused && !hovered)
            .opacity(!enabled ? 0.48 : (configuration.isPressed || pressed) ? 0.65 : 1)
    }
}

/// Inline subtask/status/title field: Return commits, Escape cancels.
private struct TodoInlineField: View {
    let placeholder: String
    let depth: Int
    @ObservedObject var model: TodoHoverModel
    var focused: FocusState<Bool>.Binding

    var body: some View {
        TextField(placeholder, text: Binding(get: { model.editor?.text ?? "" },
                                             set: { model.editor?.text = $0 }))
            .switchLayoutOnTyping()
            .textFieldStyle(.plain)
            .font(.system(size: 11.5))
            .foregroundStyle(.white)
            .padding(.horizontal, 8).frame(height: 26)
            .modifier(IslandFieldSurface(radius: 7))
            .focused(focused)
            .onSubmit { if model.commitEditor() { focused.wrappedValue = false } }
            .onExitCommand { model.editor = nil }
            .padding(.leading, depth > 0 ? CGFloat(depth) * todoIndent + 22 : 0)
            .accessibilityLabel(placeholder)
    }
}

/// Keep the acceptance instruction directly below its status, ahead of attribution.
private struct TodoDetailsBlock: View {
    let task: PlannerTask
    let instruction: String?
    let instructionInCaption: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !instructionInCaption, let instruction { paragraph(instruction) }
            if let summary = task.details?.summary, summary != instruction { paragraph(summary) }
            if let attribution = TodoTaskPreview.attribution(for: task) {
                Text(attribution).font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let log = task.details?.log, !log.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(log.enumerated()), id: \.offset) { index, entry in
                        TodoLogRow(entry: entry, last: index == log.count - 1)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("History")
            }
        }
        .padding(.top, 3)
    }

    private func paragraph(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).lineSpacing(1.7)
            .foregroundStyle(.white.opacity(0.8))
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct TodoTaskActions: View {
    let task: PlannerTask
    @ObservedObject var model: TodoHoverModel
    var editorFocused: FocusState<Bool>.Binding

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { actions }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 3) { actions }
        }
        .buttonStyle(TodoDetailsButtonStyle())
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 27).padding(.top, 4).padding(.bottom, 7)
    }

    @ViewBuilder private var actions: some View {
        if (!task.completed || model.striking.contains(task.id)) && model.editor?.kind != .subtask(parent: task.id) {
            Button("Add a step") {
                model.beginEditing(.subtask(parent: task.id))
                editorFocused.wrappedValue = true
            }
            .disabled(task.completed)
            .opacity(task.completed ? 0 : 1)
        }
        Button("Move to project") { model.showProjects(.move(task.id)) }
        if task.dashID == nil {
            TodoDashControl(task: task, store: model.store)
        }
        if let link = PlannerTodoFile.safeMeetingURL(task.details?.link) {
            Button(task.details?.source.map { "Open in \($0)" } ?? "Open") { NSWorkspace.shared.open(link) }
                .help(link.absoluteString)
        }
    }
}

private struct TodoDetailsButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .lineLimit(1)
            .frame(height: 22)
            .foregroundStyle(.white.opacity(0.88))
            .underline(enabled && (focused || hovering))
            .opacity(!enabled ? 0.42 : configuration.isPressed ? 0.65 : 1)
            .contentShape(Rectangle())
            .onHover { hovering = enabled && $0 }
    }
}

/// One entry in the history of the open task.
private struct TodoLogRow: View {
    let entry: TodoLogEntry
    let last: Bool

    private var caption: String {
        let time = Calendar.current.isDateInToday(entry.at)
            ? entry.at.formatted(date: .omitted, time: .shortened)
            : entry.at.formatted(date: .abbreviated, time: .shortened)
        return [TodoTaskPreview.source(entry.source, from: entry.from), time].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(entry.text).font(.system(size: 11)).lineSpacing(1.5)
                .foregroundStyle(.white.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
            Text(caption).font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.64))
        }
        .padding(.bottom, last ? 0 : 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The mark of the service a task came from: a bundled brand glyph when
/// Whytap has one, the user's own logo file, else the first letter.
struct TodoSourceIcon: View {
    let source: String
    var size: CGFloat = 12

    var body: some View {
        NotificationSourceIcon(glyph: NotifyLogoStore.resolve(logo: Self.logoName(source), source: source),
                               tint: Self.tint(source), size: size)
            .accessibilityHidden(true)
    }

    private static func key(_ source: String) -> String {
        source.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "-")
    }

    /// Names differ between services and the bundled glyph files.
    static func logoName(_ source: String) -> String {
        let key = key(source)
        return ["calendar": "gcalendar", "google-calendar": "gcalendar", "telegram": "paperplane.fill",
                "mail": "envelope.fill", "drive": "google", "google-drive": "google"][key] ?? key
    }

    static func tint(_ source: String) -> Color {
        switch key(source) {
        case "gmail": Color(red: 0.86, green: 0.27, blue: 0.22)
        case "telegram": Color(red: 0.16, green: 0.62, blue: 0.87)
        case "jira", "confluence", "trello": Color(red: 0.15, green: 0.40, blue: 0.90)
        case "calendar", "google-calendar": Color(red: 0.25, green: 0.52, blue: 0.96)
        case "slack": Color(red: 0.45, green: 0.22, blue: 0.55)
        default: Color(white: 0.42)
        }
    }
}
