import SwiftUI

// WHY: .project-docs/decisions/2026-12-26-agent-live.md
/// Keep the standard renderer (including its links, Shot and scrolling) and
/// the existing island hit area. Only one result owns keyboard selection.
@MainActor
struct LiveAnswerStack: View {
    @ObservedObject var store: AskResponseStore
    @ObservedObject var usefulLinksSelectionState: UsefulLinksSelectionState
    let contentMaxWidth: CGFloat
    let contentMaxHeight: CGFloat
    private static let gap: CGFloat = 8
    @Environment(\.islandAnswerHitBridge) private var bridge
    @State private var topHeight: CGFloat = .infinity
    @State private var bottomHeight: CGFloat = .infinity

    // Split two long results evenly. A short result can give the remaining
    // room to the other without growing the island's hit area.
    private func room(beside other: CGFloat) -> CGFloat {
        let available = contentMaxHeight - Self.gap
        return available - min(available / 2, other)
    }

    var body: some View {
        let cards = store.visibleLiveCards
        let pending = store.showsPendingAnswer
        let split = cards.count + (pending ? 1 : 0) > 1
        let height = split ? room(beside: topHeight) : contentMaxHeight
        let whole = !cards.isEmpty
            || (store.displayedPermission == nil && store.streamCompleted && store.status != .failed)
        VStack(alignment: .leading, spacing: Self.gap) {
            ForEach(cards) { card in
                let latest = card === store.currentLiveCard
                let bottom = !pending && card === cards.last
                AgentAnswerBodyView(
                    store: latest ? store : card.content,
                    usefulLinksSelectionState: latest ? usefulLinksSelectionState : card.selection,
                    contentMaxWidth: contentMaxWidth,
                    contentMaxHeight: bottom ? height : room(beside: bottomHeight)
                )
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured in
                    if bottom { bottomHeight = measured } else { topHeight = measured }
                }
                .background { LiveCardSurface(card: card).allowsHitTesting(false) }
            }
            if pending {
                AgentAnswerBodyView(
                    store: store,
                    usefulLinksSelectionState: usefulLinksSelectionState,
                    contentMaxWidth: contentMaxWidth,
                    contentMaxHeight: height
                )
                .id(store.answerTurnID)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomHeight = $0 }
            }
        }
        // The native bridge stores one region per surface. A second text
        // viewport must not unregister the first card's Shot controls.
        .environment(\.hasLiveAnswerRegion, whole)
        .background {
            if let bridge, whole {
                Color.clear.islandHoverHitRegion(bridge: bridge, surface: .agentAnswer)
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var hasLiveAnswerRegion = false
}

/// Query AppKit on demand. A SwiftUI onAppear alone can be an offscreen
/// measurement. Neither visibility nor a tap constitutes a read receipt.
@MainActor
private struct LiveCardSurface: NSViewRepresentable {
    let card: LiveAnswerCard

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        card.surface = view
        card.isVisible = { [weak view] in
            guard let view, let window = view.window, window.isVisible, window.alphaValue > 0,
                  window.occlusionState.contains(.visible), !view.isHiddenOrHasHiddenAncestor,
                  view.alphaValue > 0 else { return false }
            let visible = view.bounds.intersection(view.visibleRect)
            guard !visible.isEmpty else { return false }
            let frame = window.convertToScreen(view.convert(visible, to: nil))
            return NSScreen.screens.contains { $0.frame.intersects(frame) }
        }
    }
}
