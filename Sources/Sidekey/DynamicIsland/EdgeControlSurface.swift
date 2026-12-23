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
    var invalid = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        shape.fill(.white.opacity(pressed ? 0.25 : highlighted ? 0.16 : 0.072))
            .overlay {
                shape.strokeBorder(invalid ? .orange : focused ? Color(red: 0.51, green: 0.77, blue: 1)
                    : .white.opacity(highlighted || pressed ? 0.32 : 0.08), lineWidth: focused || invalid ? 1.5 : 0.75)
            }
            .allowsHitTesting(false)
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
            content.buttonStyle(MacButtonInteractionStyle(highlight: .white, focused: binding.wrappedValue, cornerRadius: radius))
                .focused(binding)
        } else {
            content.buttonStyle(.plain)
        }
    }
}

struct EdgeEditorSurface: ViewModifier {
    let focused: Bool
    var invalid = false
    var border: Color = IslandInk.color.opacity(0.18)
    @Environment(\.islandEdgeStyle) private var edge
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        if edge {
            content
                .background(EdgeControlSurface(radius: 9, highlighted: enabled && hovering,
                                               focused: enabled && focused, invalid: invalid))
                .opacity(enabled ? 1 : 0.48)
                .onHover { hovering = enabled && $0 }
        } else {
            content
                .background(Capsule().fill(IslandInk.color.opacity(0.13)))
                .overlay(Capsule().stroke(border, lineWidth: 0.8))
        }
    }
}

struct IslandToolSearchSurface: ViewModifier {
    let focused: Bool
    @Environment(\.islandEdgeStyle) private var edge
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        if edge {
            content.padding(.horizontal, 6)
                .background(EdgeControlSurface(radius: 9, highlighted: enabled && hovering,
                                               focused: enabled && focused))
                .onHover { hovering = $0 }
        } else {
            content.padding(.horizontal, IslandHoverGlass.usesNativeLiquidGlass ? 8 : 0)
                .islandHoverInputLens(cornerRadius: IslandHoverToolSearch.fieldHeight / 2)
        }
    }
}
