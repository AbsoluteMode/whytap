import AppKit
import SwiftUI

/// A handoff remains one click away when its task is collapsed or in History.
/// Read the board directory only when someone requests the chooser.
struct TodoDashControl: View {
    let task: PlannerTask
    let store: PlannerStore
    var ink: Color = .white
    var open: (String) -> Void = { DashPresenter.open(id: $0) }
    var choices: @MainActor () async -> [(id: String, title: String)] = { await DashPresenter.choices() }
    private static var pendingMenu: Task<Void, Never>?
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focus: Action?
    @State private var hoveringOpen = false
    @State private var hoveringChooser = false
    @State private var anchor = TodoFilterAnchor()
    private enum Action { case open, choose }

    var body: some View {
        HStack(spacing: 2) {
            if let id = task.dashID {
                Button { show(id) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.right.square")
                        Text("Open Dash")
                    }
                }
                .buttonStyle(TodoDashButtonStyle(ink: ink, hovered: hoveringOpen, focused: focus == .open))
                .onHover { hoveringOpen = enabled && $0 }
                .focused($focus, equals: .open)
                .onKeyPress(.return) { show(id); return .handled }
                .accessibilityLabel("Open Dash for \(task.title)")
                .accessibilityIdentifier("todo.dash.open")
            }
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
            .onKeyPress(keys: [.return, .downArrow]) { _ in present(); return .handled }
            .accessibilityLabel(task.dashID == nil ? "Attach Dash to \(task.title)" : "Change or detach Dash for \(task.title)")
            .accessibilityIdentifier("todo.dash.choose")
            .help(task.dashID == nil ? "Attach Dash" : "Change or detach Dash")
        }
        .focusEffectDisabled()
    }

    private func show(_ id: String) {
        guard enabled else { return }
        TodoHoverPreviewState.shared.anchor = nil
        Self.pendingMenu?.cancel()
        open(id)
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
            // A handoff may have replaced this result while the menu was tracking.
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
