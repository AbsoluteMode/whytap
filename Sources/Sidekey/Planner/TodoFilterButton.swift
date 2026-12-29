import AppKit
import SwiftUI

/// AppKit tracks the menu outside the host, including a one-row detached
/// panel. It supplies keyboard navigation, Escape, scrolling and VoiceOver.
struct TodoFilterButton: View {
    @ObservedObject var model: TodoHoverModel
    @FocusState private var focused: Bool
    @State private var anchor = TodoFilterAnchor()

    var body: some View {
        Button(action: present) {
            Image(systemName: model.filtersActive
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .symbolRenderingMode(.monochrome)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .background(MenuAnchor(view: anchor).allowsHitTesting(false).accessibilityHidden(true))
        .buttonStyle(TodoHeaderButtonStyle(focused: focused, windowControl: true))
        .focused($focused)
        .onKeyPress(keys: [.return, .downArrow]) { _ in present(); return .handled }
        .accessibilityLabel("Filter tasks")
        .accessibilityValue(model.filterDescription)
        .accessibilityIdentifier("todo.projects")
        .help("Filter tasks · " + model.filterDescription)
    }

    private struct MenuAnchor: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    private func present() {
        guard anchor.window != nil else { return }
        TodoHoverPreviewState.shared.anchor = nil
        let menu = Self.menu(for: model)
        let origin = NSPoint(x: anchor.bounds.midX - menu.size.width / 2, y: anchor.bounds.minY - 5)
        anchor.showMenu(menu, origin, anchor)
    }

    static func menu(for model: TodoHoverModel) -> NSMenu {
        let menu = NSMenu(title: "Filter tasks")
        menu.autoenablesItems = false
        func choice(_ label: String, selected: Bool, action: @escaping () -> Void) {
            let item = IslandHoverToolMenuItem(title: label, run: action)
            item.state = selected ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.sectionHeader(title: "Project"))
        let projects: [TodoHoverModel.ProjectFilter] = [.all, .unassigned] + model.store.projects.map { .named($0) }
        for project in projects {
            choice(project.label, selected: model.filter == project) {
                model.applyFilters(project: project, status: model.statusFilter)
            }
        }
        menu.addItem(IslandHoverToolMenuItem(title: "New project…", enabled: model.store.canWrite) {
            model.showProjects(.filter)
        })

        if !model.showingHistory {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "Status"))
            choice("All statuses", selected: model.statusFilter == nil) {
                model.applyFilters(project: model.filter, status: nil)
            }
            for status in TodoCompactStatus.allCases {
                choice(status.title, selected: model.statusFilter == status) {
                    model.applyFilters(project: model.filter, status: status)
                }
            }
        }

        menu.addItem(.separator())
        menu.addItem(IslandHoverToolMenuItem(title: "Reset filters", enabled: model.filtersActive) {
            model.applyFilters(project: .all, status: nil)
        })
        return menu
    }
}

/// Supplies an attachment point without intercepting the button's hit area.
final class TodoFilterAnchor: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    var showMenu: (NSMenu, NSPoint, NSView) -> Void = { $0.popUp(positioning: nil, at: $1, in: $2) }
}
