import Combine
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
    var closeEdge: HorizontalEdge = .trailing
    private static let gap: CGFloat = 8
    // Crossing one answer on the way to the other should not open it.
    private static let openDelay = Duration.milliseconds(110)
    private static let closeDelay = Duration.milliseconds(240)
    @Environment(\.islandAnswerHitBridge) private var bridge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var extents: [UUID: AnswerExtent] = [:]
    @State private var hovered: UUID?
    @State private var opened: UUID?

    var body: some View {
        let cards = store.visibleLiveCards
        let pending = store.showsPendingAnswer
        let keys = cards.map(\.content.closeButtonID) + (pending ? [store.closeButtonID] : [])
        let whole = !cards.isEmpty || store.standaloneCloseID != nil
        VStack(alignment: .leading, spacing: Self.gap) {
            ForEach(cards) { card in
                let latest = card === store.currentLiveCard
                let key = card.content.closeButtonID
                AgentAnswerBodyView(
                    store: latest ? store : card.content,
                    usefulLinksSelectionState: latest ? usefulLinksSelectionState : card.selection,
                    contentMaxWidth: contentMaxWidth,
                    contentMaxHeight: limit(for: key, among: keys),
                    onExtent: { extents[key] = $0 }
                )
                .modifier(AnswerDismissal(store: store, id: store.approvalFeedback == nil ? key : nil,
                                          edge: closeEdge, onHover: { hover(key, $0) }))
                .background { LiveCardSurface(card: card).allowsHitTesting(false) }
            }
            if pending {
                let key = store.closeButtonID
                AgentAnswerBodyView(
                    store: store,
                    usefulLinksSelectionState: usefulLinksSelectionState,
                    contentMaxWidth: contentMaxWidth,
                    contentMaxHeight: limit(for: key, among: keys),
                    onExtent: { extents[key] = $0 }
                )
                .modifier(AnswerDismissal(store: store, id: store.standaloneCloseID,
                                          edge: closeEdge, onHover: { hover(key, $0) }))
                .id(store.answerTurnID)
            }
        }
        .onChange(of: keys) { extents = extents.filter { keys.contains($0.key) } }
        .task(id: hovered) {
            guard opened != hovered else { return }
            try? await Task.sleep(for: hovered == nil ? Self.closeDelay : Self.openDelay)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) { opened = hovered }
        }
        // The native bridge stores one region per surface. A second text
        // viewport must not unregister the first card's Shot controls.
        .environment(\.hasLiveAnswerRegion, whole)
        .background {
            if let bridge, whole {
                // The region also covers the × beside the cards.
                Color.clear.islandHoverHitRegion(bridge: bridge, surface: .agentAnswer)
                    .padding(closeEdge == .trailing ? .trailing : .leading, -IslandFrameLayout.answerCloseReach)
            }
        }
    }

    private func limit(for key: UUID, among keys: [UUID]) -> CGFloat {
        guard let other = keys.last(where: { $0 != key }) else { return contentMaxHeight }
        let focus: AnswerRoom.Focus = opened == key ? .own : opened == other ? .other : .none
        return AnswerRoom.limit(in: contentMaxHeight - Self.gap, own: extents[key] ?? .unknown,
                                other: extents[other] ?? .unknown, focus: focus)
    }

    // The next answer can report its enter before this one reports its exit.
    private func hover(_ key: UUID, _ inside: Bool) {
        if inside { hovered = key } else if hovered == key { hovered = nil }
    }
}

/// How tall one answer wants to be, and the least it needs beside another
/// that the user opened: its question, links and two lines of the reply.
struct AnswerExtent: Equatable {
    static let unknown = AnswerExtent(full: .infinity, brief: .infinity)
    static let briefSteps: CGFloat = 44
    static let briefShot: CGFloat = 80
    /// Links under a Shot scroll inside this share of a short card.
    static let sharedBlocks: CGFloat = 0.23
    private static let briefText: CGFloat = 46
    private static let stepsPadding: CGFloat = 8

    let full: CGFloat
    let brief: CGFloat

    init(full: CGFloat, brief: CGFloat) {
        self.full = full
        self.brief = brief
    }

    /// Steps, the Shot and its links already follow the height they are given.
    /// Take their smallest size here, or the limit would chase itself down.
    init(header: CGFloat, steps: CGFloat, text: CGFloat, shot: CGFloat, blocks: CGFloat,
         padding: CGFloat, spacing: CGFloat) {
        func total(_ parts: [CGFloat]) -> CGFloat {
            let shown = parts.filter { $0 > 0 }
            return padding + shown.reduce(0, +) + spacing * CGFloat(max(0, shown.count - 1))
        }
        full = total([header, text, shot, blocks])
        let short = [header - max(0, steps - Self.briefSteps - Self.stepsPadding),
                     min(text, Self.briefText), min(shot, Self.briefShot)]
        let least = shot > 0 && blocks > 0
            ? ((total(short) + spacing) / (1 - Self.sharedBlocks)).rounded(.up)
            : total(short + [blocks])
        brief = min(full, least)
    }
}

/// Two answers share a fixed height, so opening one never resizes the island
/// or moves the card from under the pointer.
enum AnswerRoom {
    enum Focus { case none, own, other }

    static func limit(in room: CGFloat, own: AnswerExtent, other: AnswerExtent, focus: Focus) -> CGFloat {
        let half = room / 2
        return switch focus {
        // Split two long results evenly. A short one gives the rest away.
        case .none: room - min(half, other.full)
        case .own: room - min(half, other.brief)
        case .other: room - min(other.full, room - min(half, own.brief))
        }
    }
}

extension EnvironmentValues {
    @Entry var hasLiveAnswerRegion = false
}

/// Hover the entire answer to reveal its own close button beside the card. The
/// island is non-activating, so the first click must also work through its
/// native bridge.
private struct AnswerDismissal: ViewModifier {
    let store: AskResponseStore
    let id: UUID?
    let edge: HorizontalEdge
    let onHover: (Bool) -> Void
    @Environment(\.islandAnswerHitBridge) private var bridge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @State private var inside = false
    @State private var hovered = false
    @State private var approached = false
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        let near = inside || hovered || approached || focused
        content
            .background(CaseHoverRegion(active: $inside))
            .overlay(alignment: edge == .trailing ? .topTrailing : .topLeading) {
                if let id {
                    let close = { store.dismissAnswer(id) }
                    let side: CGFloat = edge == .trailing ? 1 : -1
                    Button(action: close) {
                        Color.clear
                            .frame(width: AnswerCloseGeometry.size, height: AnswerCloseGeometry.size)
                            .contentShape(Circle())
                    }
                    .buttonStyle(AnswerCloseStyle(hovered: hovered, focused: focused, shown: near,
                                                  entry: reduceMotion ? 0 : -5 * side))
                    .focused($focused)
                    .focusEffectDisabled()
                    .accessibilityLabel("Close answer")
                    .background(CaseHoverRegion(active: $hovered))
                    .modifier(CloseTarget(bridge: bridge, id: id, visible: near, action: close))
                    .opacity(near ? 1 : 0)
                    .allowsHitTesting(enabled && near)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: near)
                    .offset(x: side * (AnswerCloseGeometry.size + AnswerCloseGeometry.gap))
                }
            }
            .onChange(of: near) { onHover($1) }
            .onReceive(bridge?.answerClose.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) {
                approached = id.map { [target = $0] in $0 == target } ?? false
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
