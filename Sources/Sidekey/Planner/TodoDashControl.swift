import AppKit
import SwiftUI
import WhytapCaseKit

/// Keep each document beside its own share target, even on a deeply indented step.
struct TodoDashLinks: View {
    let task: PlannerTask
    let store: PlannerStore
    var open: @MainActor (DashLink) -> Void = { DashPresenter.open($0) }

    var body: some View {
        if task.handoff != nil, task.dashID != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { links }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 2) { links }
            }
        } else {
            links
        }
    }

    @ViewBuilder private var links: some View {
        if task.handoff != nil {
            TodoDashControl(task: task, store: store, kind: .handoff, open: open)
        }
        if task.dashID != nil {
            TodoDashControl(task: task, store: store, open: open)
        }
    }
}

/// A handoff remains one click away when its task is collapsed or in History.
/// Read the board directory only when someone requests the chooser.
struct TodoDashControl: View {
    let task: PlannerTask
    let store: PlannerStore
    enum Kind { case personal, handoff }
    var kind: Kind = .personal
    var ink: Color = .white
    var open: @MainActor (DashLink) -> Void = { DashPresenter.open($0) }
    var choices: @MainActor () async -> [(id: String, title: String)] = { await DashPresenter.choices() }
    private static var pendingMenu: Task<Void, Never>?
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focus: Action?
    @State private var hoveringOpen = false
    @State private var hoveringChooser = false
    @State private var anchor = TodoFilterAnchor()
    private enum Action { case open, choose }

    private var link: DashLink? {
        switch kind {
        case .handoff: task.handoff == nil ? nil : .task(task.id)
        case .personal: task.dashID.map { .board($0, taskID: task.id) }
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            if let link {
                Button { show(link) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: kind == .handoff ? "doc.richtext" : "arrow.up.right.square")
                        Text(kind == .handoff ? "Open file" : "Open Dash")
                    }
                }
                .buttonStyle(TodoDashButtonStyle(ink: ink, hovered: hoveringOpen, focused: focus == .open))
                .onHover { hoveringOpen = enabled && $0 }
                .focused($focus, equals: .open)
                .focusEffectDisabled()
                .onKeyPress(.return) { show(link); return .handled }
                .accessibilityLabel(kind == .handoff ? "Open file for \(task.title)" : "Open Dash for \(task.title)")
                .accessibilityIdentifier(kind == .handoff ? "todo.handoff.open" : "todo.dash.open")
            }
            if kind == .personal { chooser }
            if let link {
                DashShareButton(link: link, title: task.title, ink: ink)
            }
        }
    }

    private var chooser: some View {
        Button(action: present) {
            if task.dashID == nil {
                Text("Attach Dash…")
            } else {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 22)
            }
        }
        .buttonStyle(TodoDashButtonStyle(ink: ink, hovered: hoveringChooser, focused: focus == .choose))
        .onHover { hoveringChooser = enabled && $0 }
        .background(TodoMenuAnchor(view: anchor).allowsHitTesting(false).accessibilityHidden(true))
        .focused($focus, equals: .choose)
        .focusEffectDisabled()
        .onKeyPress(keys: [.return, .downArrow]) { _ in present(); return .handled }
        .accessibilityLabel(task.dashID == nil ? "Attach Dash to \(task.title)" : "Change or detach Dash for \(task.title)")
        .accessibilityIdentifier("todo.dash.choose")
        .help(task.dashID == nil ? "Attach Dash" : "Change or detach Dash")
    }

    private func show(_ link: DashLink) {
        guard enabled else { return }
        TodoHoverPreviewState.shared.anchor = nil
        Self.pendingMenu?.cancel()
        open(link)
    }

    private func present() {
        guard enabled, anchor.window != nil else { return }
        TodoHoverPreviewState.shared.anchor = nil
        Self.loadMenu(task: task, store: store, choices: choices) { [anchor] menu in
            guard anchor.window?.isVisible == true else { return }
            anchor.showMenu(menu, NSPoint(x: 0, y: anchor.bounds.minY - 4), anchor)
        }
    }

    private static func loadMenu(task: PlannerTask, store: PlannerStore,
                                 choices: @escaping @MainActor () async -> [(id: String, title: String)],
                                 present: @escaping (NSMenu) -> Void) {
        pendingMenu?.cancel()
        pendingMenu = Task { @MainActor in
            let boards = await choices()
            guard !Task.isCancelled,
                  store.archive.tasks.contains(where: { $0.id == task.id && $0.dashID == task.dashID }) else { return }
            present(menu(task: task, store: store, choices: boards))
        }
    }

    static func menu(task: PlannerTask, store: PlannerStore, choices: [(id: String, title: String)]) -> NSMenu {
        let menu = NSMenu(title: "Attach Dash")
        menu.autoenablesItems = false
        func choose(_ id: String?) {
            // Another edit may have replaced this link while the menu was tracking.
            store.setDash(id, for: task.id, replacing: task.dashID)
        }
        let names = Dictionary(grouping: choices, by: \.title)
        for choice in choices {
            let label = names[choice.title]?.count == 1 ? choice.title : "\(choice.title) · \(choice.id)"
            let item = IslandHoverToolMenuItem(title: label, enabled: store.canWrite) { choose(choice.id) }
            item.state = choice.id == task.dashID ? .on : .off
            menu.addItem(item)
        }
        if choices.isEmpty {
            menu.addItem(withTitle: "No boards available", action: nil, keyEquivalent: "").isEnabled = false
        }
        if task.dashID != nil {
            menu.addItem(.separator())
            menu.addItem(IslandHoverToolMenuItem(title: "Detach Dash", enabled: store.canWrite) { choose(nil) })
        }
        return menu
    }

    static func fromContextMenu(task: PlannerTask, store: PlannerStore) {
        TodoHoverPreviewState.shared.anchor = nil
        let point = NSEvent.mouseLocation
        // Let the row's context menu finish tracking before the chooser opens.
        loadMenu(task: task, store: store, choices: { await DashPresenter.choices() }) { menu in
            menu.popUp(positioning: nil, at: point, in: nil)
        }
    }
}

struct TodoDashButtonStyle: ButtonStyle {
    let ink: Color
    let hovered: Bool
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .lineLimit(1)
            .frame(height: 22)
            .foregroundStyle(ink.opacity(enabled && (hovered || focused) ? 1 : 0.78))
            .underline(enabled && hovered)
            .overlay {
                if enabled && focused {
                    RoundedRectangle(cornerRadius: 5).stroke(ink.opacity(0.85)).padding(-1)
                }
            }
            .opacity(!enabled ? 0.42 : (configuration.isPressed || nativePressed) ? 0.56 : 1)
            .contentShape(Rectangle())
    }
}
