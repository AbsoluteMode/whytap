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
    var radius: CGFloat = EdgeFanLayout.toolRadius
    var highlighted = false
    var pressed = false
    var focused = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        shape.fill(.white.opacity(pressed ? 0.26 : highlighted ? 0.16 : 0.065))
            .overlay {
                shape.strokeBorder(focused ? Color(red: 0.51, green: 0.77, blue: 1)
                    : .white.opacity(highlighted || pressed ? 0.36 : 0.095), lineWidth: focused ? 1.5 : 1)
            }
            .allowsHitTesting(false)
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
