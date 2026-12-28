import SwiftUI

/// The shortcut catalog keeps a stable order while the user checks items.
/// Reordering is explicit, and uses the same saved order as the live panel.
@MainActor
struct HoverFeatureView: View {
    let context: FeatureScreenContext
    @ObservedObject private var store: HoverLayoutStore
    @ObservedObject private var selection: SettingsWindowSelection

    init(context: FeatureScreenContext) {
        self.context = context
        self.store = context.environment.hoverStore
        self.selection = context.selection
    }

    var body: some View {
        if selection.detail == .edgeShortcuts {
            ScrollViewReader { reader in
                FeatureScreenScaffold {
                    FeatureScreenHeader(page: .edgeShortcuts, selection: selection)
                    FeatureEdgeAccess(.edgeShortcuts, context: context)
                }
                .onChange(of: selection.focusedTool, initial: true) { _, tool in
                    guard let tool else { return }
                    reader.scrollTo(tool, anchor: .center)
                    selection.focusedTool = nil
                }
            }
        } else {
            FeatureScreenScaffold {
                FeatureScreenHeader(page: .feature(.hover), selection: selection)
                FeatureShortcutsGroup(hotkeys: [.openEdge], preferences: context.environment.hotkeys)
                EdgePositionPreview(preferences: context.environment.edgePlacement, store: store, mode: context.snapshot.dropMode)
                MacCard {
                    SettingsLink(title: "Edge shortcuts", symbol: "square.grid.2x2",
                                 detail: "\(store.edgeTools.count) shown · Choose tools, shortcuts and order.") {
                        selection.follow(.edgeShortcuts)
                    }
                    MacRowSeparator()
                    EdgeBehaviorRows()
                }
            }
        }
    }

    static func feature(for tool: HoverTool) -> AppFeature? {
        SettingsPage.destination(for: tool)?.feature
    }
}

/// Every tool appears once, in saved order if enabled or catalog order otherwise.
struct HoverToolLayout: Equatable {
    let inIsland: [HoverTool]
    let offIsland: [HoverTool]

    init(slots: [HoverTool]) {
        inIsland = slots
        offIsland = HoverTool.allCases.filter { !slots.contains($0) }
    }

    static func countText(_ count: Int) -> String {
        count == 1 ? "1 tool" : "\(count) tools"
    }

    func canMoveUp(_ tool: HoverTool) -> Bool {
        guard let index = inIsland.firstIndex(of: tool) else { return false }
        return index > 0
    }

    func canMoveDown(_ tool: HoverTool) -> Bool {
        guard let index = inIsland.firstIndex(of: tool) else { return false }
        return index < inIsland.count - 1
    }

    @MainActor
    func set(_ tool: HoverTool, on: Bool, in store: HoverLayoutStore) {
        guard store.edgeTools.contains(tool) != on else { return }
        store.toggleEdgeTool(tool)
    }

    /// One place up (-1), down (+1), or to the top (`Int.min`).
    @MainActor
    func move(_ tool: HoverTool, by step: Int, in store: HoverLayoutStore) {
        guard let index = inIsland.firstIndex(of: tool) else { return }
        let target = step == .min ? 0 : index + step
        guard inIsland.indices.contains(target) else { return }
        let window = EdgeFanWindow(selection: inIsland, recording: false, offset: 0)
        store.moveEdgeTool(tool, to: inIsland[target], in: window)
    }
}
