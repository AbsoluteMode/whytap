import SwiftUI

struct IslandHoverNavigationContext {
    let bridge: IslandHoverHitBridge
    let context: String
}

private struct IslandHoverNavigationKey: EnvironmentKey {
    static let defaultValue: IslandHoverNavigationContext? = nil
}

extension EnvironmentValues {
    var islandHoverNavigation: IslandHoverNavigationContext? {
        get { self[IslandHoverNavigationKey.self] }
        set { self[IslandHoverNavigationKey.self] = newValue }
    }
}

/// Keep the native Button for keyboard/accessibility, and report its complete
/// label bounds to the window's existing first-mouse dispatcher. The destination
/// identifies the current page so a press cannot navigate a replacement page.
struct IslandHoverBackButton: View {
    let destination: String
    var accessibilityLabel: String?
    let action: () -> Void
    @Environment(\.islandHoverNavigation) private var navigation
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandEdgeStyle) private var edge
    @FocusState private var focused: Bool

    private var label: String { accessibilityLabel ?? (edge ? "Close panel" : "Back to tools") }

    var body: some View {
        Group {
            if let navigation, enabled {
                button.islandHoverHitTarget(bridge: navigation.bridge, id: .init(back: destination),
                    context: navigation.context, action: action)
            } else {
                button
            }
        }
    }

    static var arrow: some View {
        Image(systemName: "arrow.left")
            .font(.system(size: 14, weight: .medium))
    }

    private var button: some View {
        Button(action: action) { Self.arrow }
            .buttonStyle(IslandHoverBackButtonStyle(focused: focused))
            .focused($focused)
            .focusEffectDisabled()
            .accessibilityLabel(label)
            .help(label)
    }
}

struct IslandHoverBackButtonStyle: ButtonStyle {
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && (configuration.isPressed || nativePressed)
        let active = enabled && (hovered || focused || pressed)
        let fill = pressed ? 0.23 : focused ? 0.17 : 0.10
        let motion: Animation? = reduceMotion ? nil : .easeOut(duration: 0.12)
        // Only the arrow travels. The hit area and adjacent title stay still.
        configuration.label
            .foregroundStyle(.white.opacity(active ? 1 : 0.82))
            .offset(x: !reduceMotion && enabled && hovered && !pressed ? -1.5 : 0)
            .frame(width: 32, height: 24)
            .background(.white.opacity(active ? fill : 0), in: Capsule())
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.42)
            .onHover { hovered = enabled && $0 }
            .animation(motion, value: hovered)
            .animation(motion, value: pressed)
    }
}

struct IslandHoverBackSurface: View {
    var hovered = false
    var pressed = false
    var focused = false
    var enabled = true

    var body: some View {
        RoundedRectangle(cornerRadius: 7)
            .fill(.white.opacity(enabled && pressed ? 0.25 : enabled && hovered ? 0.15 : enabled && focused ? 0.20 : 0.06))
            .allowsHitTesting(false)
    }
}
