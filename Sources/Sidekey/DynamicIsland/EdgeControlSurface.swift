import SwiftUI

private struct IslandEdgeStyleKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var islandEdgeStyle: Bool {
        get { self[IslandEdgeStyleKey.self] }
        set { self[IslandEdgeStyleKey.self] = newValue }
    }
}

/// Shared foreground treatment over the drawer and individual fan backdrops.
struct EdgeControlSurface: View {
    static func tint(opaque: Bool) -> LinearGradient {
        LinearGradient(
            colors: [Color(red: 0.115, green: 0.12, blue: 0.14).opacity(opaque ? 1 : 0.84),
                     Color(red: 0.052, green: 0.054, blue: 0.065).opacity(opaque ? 1 : 0.9)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var radius: CGFloat = EdgeFanLayout.toolRadius
    var highlighted = false
    var pressed = false
    var focused = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        shape.fill(.white.opacity(pressed ? 0.25 : highlighted ? 0.16 : focused ? 0.21 : 0.072))
            .overlay {
                shape.strokeBorder(.white.opacity(0.08), lineWidth: 0.75)
            }
            .allowsHitTesting(false)
    }
}

struct IslandActionButtonStyle: ButtonStyle {
    var radius: CGFloat = 8
    var ink: Color = .white
    var disabledOpacity = 1.0
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.islandHoverNativePressed) private var pressed

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let down = configuration.isPressed || pressed
        let strength = down ? 0.23 : hovered ? 0.10 : focused ? 0.17 : 0
        configuration.label
            .contentShape(shape)
            .background(ink.opacity(enabled ? strength : 0), in: shape)
            .opacity(enabled ? 1 : disabledOpacity)
            .focusEffectDisabled()
            .onHover { hovered = $0 }
    }
}

/// Keep the usual plain style outside Edge. Keyboard, pointer and VoiceOver
/// activation all go through the same native button.
struct EdgeButton: ViewModifier {
    var radius: CGFloat = 7
    var focus: FocusState<Bool>.Binding? = nil
    @Environment(\.islandEdgeStyle) private var edge
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        if edge {
            let binding = focus ?? $focused
            content.buttonStyle(IslandActionButtonStyle(radius: radius))
                .focused(binding)
        } else {
            content.buttonStyle(.plain)
        }
    }
}

/// The insertion point shows which field is active. Only pointer hover and
/// a rejected entry change the field background.
struct IslandFieldSurface: ViewModifier {
    var radius: CGFloat?
    var invalid = false
    var opacity = 0.10
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .focusEffectDisabled()
            .background {
                let shape = radius.map { AnyShape(RoundedRectangle(cornerRadius: $0)) } ?? AnyShape(Capsule())
                let alpha = enabled && hovering ? opacity + 0.06 : opacity
                shape.fill(invalid ? Color.orange.opacity(alpha + 0.12) : IslandInk.color.opacity(alpha))
                    .allowsHitTesting(false)
            }
            .onHover { hovering = $0 }
    }
}

struct EdgeEditorSurface: ViewModifier {
    var invalid = false
    var opacity: Double?
    @Environment(\.islandEdgeStyle) private var edge
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .modifier(IslandFieldSurface(radius: edge ? 9 : nil, invalid: invalid, opacity: opacity ?? (edge ? 0.10 : 0.13)))
            .opacity(enabled ? 1 : 0.48)
    }
}

struct IslandToolSearchSurface: ViewModifier {
    @Environment(\.islandEdgeStyle) private var edge

    func body(content: Content) -> some View {
        if edge {
            content.padding(.horizontal, 6)
                .modifier(IslandFieldSurface(radius: 9))
        } else {
            content.padding(.horizontal, IslandHoverGlass.usesNativeLiquidGlass ? 8 : 0)
                .islandHoverInputLens(cornerRadius: IslandHoverToolSearch.fieldHeight / 2)
        }
    }
}
