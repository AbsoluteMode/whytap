import SwiftUI

extension IslandPosition {
    /// Origin in a SwiftUI view. AppKit windows keep their final frame and hit area.
    var surfaceAnchor: UnitPoint {
        switch self {
        case .left: .leading
        case .right: .trailing
        case .top: .top
        case .bottom: .bottom
        }
    }

    func surfaceOffset(_ distance: CGFloat) -> CGSize {
        switch self {
        case .left: CGSize(width: -distance, height: 0)
        case .right: CGSize(width: distance, height: 0)
        case .top: CGSize(width: 0, height: -distance)
        case .bottom: CGSize(width: 0, height: distance)
        }
    }
}

/// A detached window has no room outside the glass. Unfold inside its
/// final bounds, with the edge facing the light held still throughout.
// WHY: docs/decisions/2026-12-24-edge-panel-motion.md
struct EdgeSurfacePhase: ViewModifier, Animatable {
    let side: IslandPosition
    var progress: CGFloat
    var anchor: UnitPoint? = nil
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    static let arrival = Animation.timingCurve(EdgeCommandMotion.curve, duration: 0.235)
    static let departure = Animation.easeIn(duration: 0.13)

    func body(content: Content) -> some View {
        let t = min(1, max(0, progress))
        let depth = 1 - (1 - t) * (side.horizontal ? 0.16 : 0.065)
        let span = 1 - (1 - t) * 0.018
        content
            .scaleEffect(x: side.horizontal ? span : depth,
                         y: side.horizontal ? depth : span, anchor: anchor ?? side.surfaceAnchor)
            .transaction(value: anchor) { $0.animation = nil }
            .opacity(t)
    }

    static func transition(from side: IslandPosition, reduced: Bool) -> AnyTransition {
        guard !reduced else { return .identity }
        let reveal = AnyTransition.modifier(
            active: Self(side: side, progress: 0), identity: Self(side: side, progress: 1))
        return .asymmetric(insertion: reveal.animation(arrival), removal: reveal.animation(departure))
    }
}

/// The compact row stays mounted for native pointer routing. Hide it in
/// the same frame as the host moves, then reveal a new face as a unit.
struct EdgeCompactReveal: ViewModifier {
    let side: IslandPosition
    let presentation: EdgePresentation
    let compactWidth: CGFloat
    var wingWidth: CGFloat = 0
    @State private var hadRing = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    // Case can use the leading slot. Agent uses the trailing slot.
    // Scale from the visible capsule's edge in either position.
    var anchor: UnitPoint {
        var point = side.surfaceAnchor
        if presentation.rowBesideLight && compactWidth > 0 {
            let width = presentation.rowWidth(in: compactWidth)
            let start = presentation.leading ? 0 : compactWidth - width
            point.x = (start + point.x * (width + wingWidth)) / compactWidth
        }
        return point
    }

    @ViewBuilder func body(content: Content) -> some View {
        // The outgoing voice ring and label occupy the row's new frame
        // until EdgeFanView finishes collapsing them.
        let visible = presentation.showsRow
        let waits = hadRing && presentation.markOnly && presentation.rowBesideLight
        let arrival = waits ? EdgeSurfacePhase.arrival.delay(0.26) : EdgeSurfacePhase.arrival
        content
            .modifier(EdgeSurfacePhase(side: side, progress: visible ? 1 : 0,
                                       anchor: presentation.rowBesideLight ? anchor : nil))
            .animation(visible && !reduced ? arrival : nil, value: visible)
            .onChange(of: presentation.displayedFan?.showsFullRing == true, initial: true) { _, open in
                hadRing = open
            }
    }
}

/// The compact nonactivating panel forwards taps directly. Keep that event
/// path and highlight the full result, even if its label is just one word.
struct EdgeResultAction: ViewModifier {
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @GestureState private var down = false
    @State private var hovered = false
    @FocusState private var focused: Bool

    @ViewBuilder func body(content: Content) -> some View {
        let amount = down ? 0.26 : focused ? 0.20 : hovered ? 0.15 : 0.0
        content
            .frame(width: IslandFrameLayout.rightSideWidth - 4, height: 26)
            .background(.white.opacity(enabled ? amount : 0), in: Capsule())
            .opacity(enabled ? 1 : 0.42)
            .contentShape(Capsule())
            .onHover { hovered = $0 }
            .animation(reduced || down ? nil : .easeOut(duration: 0.1), value: hovered)
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .updating($down) { _, value, _ in value = true })
            .onTapGesture(perform: action)
            .focusable(enabled)
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.space, .return]) { _ in
                guard enabled else { return .ignored }
                action()
                return .handled
            }
    }
}

/// Apply inside a prompt's existing identity. A resize, a timer tick or
/// another popup arriving must never replay it or remount an editor.
struct EdgeSurfaceEntrance: ViewModifier {
    let side: IslandPosition
    @State private var entered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @ViewBuilder func body(content: Content) -> some View {
        content
            .modifier(EdgeSurfacePhase(side: side, progress: reduced || entered ? 1 : 0))
            .onAppear { withAnimation(reduced ? nil : EdgeSurfacePhase.arrival) { entered = true } }
    }
}

/// A rim keeps detached controls legible on both light and dark desktops.
struct EdgePanelSurface: View {
    var radius: CGFloat = 16
    var capsule = false
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        // A continuous rectangle at half-height can leave two short
        // seams in the stroke. Use true semicircles on single-line faces.
        if capsule {
            surface(Capsule(style: .circular))
        } else {
            surface(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    private func surface<S: InsettableShape>(_ shape: S) -> some View {
        shape.fill(EdgeControlSurface.tint(opaque: opaque))
            .background(shape.fill(.black.opacity(0.52)))
            .overlay(shape.strokeBorder(.white.opacity(0.185), lineWidth: 0.8))
            .allowsHitTesting(false)
    }
}

/// Prominent choices stay light. The pointer changes the whole target
/// without changing its size or obscuring the neighboring action.
struct EdgeChoiceStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let down = enabled && configuration.isPressed
        let over = enabled && hovered
        let focus = enabled && focused
        let light = Color(white: down ? 0.73 : over ? 1 : 0.91)
        let dark = Color.white.opacity(down ? 0.28 : over ? 0.19 : 0.095)
        return configuration.label
            .foregroundStyle(primary ? Color(white: 0.07) : .white)
            .background(primary ? light : dark, in: shape)
            .overlay {
                if focus {
                    shape.inset(by: 2).stroke(primary ? Color.black : Color.white, lineWidth: 1.5)
                }
            }
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.42)
            .focusEffectDisabled()
            .animation(reduced || down ? nil : .easeOut(duration: 0.11), value: over)
            .onHover { hovered = $0 }
    }
}
