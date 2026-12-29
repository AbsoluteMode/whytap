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
        let whole = !cards.isEmpty || store.standaloneCloseID != nil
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
                .modifier(AnswerDismissal(store: store, id: store.approvalFeedback == nil ? card.content.closeButtonID : nil))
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
                .modifier(AnswerDismissal(store: store, id: store.standaloneCloseID))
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
    @Entry var reservesAnswerClose = false
}

/// Hover the entire answer to reveal its own close button. The island is
/// non-activating, so the first click must also work through its native bridge.
private struct AnswerDismissal: ViewModifier {
    let store: AskResponseStore
    let id: UUID?
    @Environment(\.islandAnswerHitBridge) private var bridge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @State private var inside = false
    @State private var hovered = false
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .environment(\.reservesAnswerClose, id != nil)
            .background {
                if id != nil { CaseHoverRegion(active: $inside) }
            }
            .overlay(alignment: .topTrailing) {
                if let id {
                    let visible = inside || focused
                    let close = { store.dismissAnswer(id) }
                    Button(action: close) {
                        EdgeCloseLabel(showsEscape: false, hovered: hovered, keyboardFocus: focused)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CloseStyle(hovered: hovered, focused: focused))
                    .focused($focused)
                    .focusEffectDisabled()
                    .accessibilityLabel("Close answer")
                    .background(CaseHoverRegion(active: $hovered))
                    .modifier(CloseTarget(bridge: bridge, id: id, visible: visible, action: close))
                    .opacity(visible ? 1 : 0)
                    .allowsHitTesting(enabled && visible)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: visible)
                    .padding(.top, 4)
                    .padding(.trailing, 7)
                }
            }
    }

    private struct CloseTarget: ViewModifier {
        let bridge: IslandHoverHitBridge?
        let id: UUID
        let visible: Bool
        let action: () -> Void

        func body(content: Content) -> some View {
            if let bridge {
                content.islandHoverHitTarget(bridge: bridge, id: .init(agentControl: id),
                                             context: "", active: visible, action: action)
            } else { content }
        }
    }

    private struct CloseStyle: ButtonStyle {
        let hovered: Bool
        let focused: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.islandHoverNativePressed) private var nativePress

        func makeBody(configuration: Configuration) -> some View {
            let pressed = enabled && (configuration.isPressed || nativePress)
            configuration.label
                .environment(\.islandHoverNativePressed, pressed)
                .background(Circle().fill(.white.opacity(pressed ? 0.25 : enabled && hovered ? 0.16 : 0.06)))
                .overlay { if enabled && focused { Circle().strokeBorder(.white, lineWidth: 1.5) } }
        }
    }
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
