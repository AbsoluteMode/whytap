import SwiftUI

/// The title names the page this button returns to. The host owns navigation
/// and may bind focus to the button when restoring a list selection.
struct SettingsBackButton: View {
    static let height: CGFloat = 30
    static let leadingInset: CGFloat = 24
    static let topInset: CGFloat = 14
    static let titleSpacing: CGFloat = 12

    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
            }
            .padding(.leading, 9)
            .padding(.trailing, 13)
            .frame(height: Self.height)
            .fixedSize()
        }
        .buttonStyle(BackStyle())
        .focusEffectDisabled()
        .accessibilityLabel("Back to \(title)")
    }

    private struct BackStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Surface(configuration: configuration)
        }

        private struct Surface: View {
            let configuration: ButtonStyleConfiguration
            @Environment(\.colorScheme) private var scheme
            @Environment(\.isEnabled) private var enabled
            @Environment(\.isFocused) private var focused
            @Environment(\.accessibilityReduceMotion) private var reduceMotion
            @State private var hovered = false

            private var fill: Color {
                if enabled && configuration.isPressed {
                    return scheme == .dark ? Color(hexCSS: "#515157") : MacSettingsTheme.selection
                }
                if enabled && hovered {
                    return scheme == .dark ? Color(hexCSS: "#414147") : MacSettingsTheme.controlBg
                }
                return scheme == .dark ? Color(hexCSS: "#303033") : MacSettingsTheme.bgCard
            }

            var body: some View {
                let showFocus = enabled && focused
                let edge = MacSettingsTheme.text.opacity(enabled && hovered ? 0.18 : 0.1)
                configuration.label
                    .foregroundStyle(MacSettingsTheme.text.opacity(enabled && hovered ? 1 : 0.9))
                    .background {
                        Capsule(style: .circular).fill(fill)
                            .shadow(color: .black.opacity(enabled ? 0.1 : 0), radius: 1, y: 1)
                    }
                    .overlay {
                        Capsule(style: .circular).strokeBorder(showFocus ? MacSettingsTheme.accent : edge,
                                               lineWidth: showFocus ? 2 : 0.5)
                    }
                    .contentShape(Capsule(style: .circular))
                    .opacity(enabled ? 1 : 0.42)
                    .animation(reduceMotion || !enabled ? nil : .easeOut(duration: 0.12), value: hovered)
                    .onHover { hovered = $0 }
            }
        }
    }
}
