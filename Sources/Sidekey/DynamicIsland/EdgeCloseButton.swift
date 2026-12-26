import SwiftUI

/// One key hint and cross. The fan already owns a button and a drag gesture,
/// so it uses the same label inside its existing control.
struct EdgeCloseLabel: View {
    var showsEscape: Bool
    var stacked = false
    var hovered = false
    var pressed = false
    @Environment(\.isEnabled) private var enabled
    var keyboardFocus = false
    @Environment(\.isFocused) private var systemFocus
    @Environment(\.islandHoverNativePressed) private var nativePress
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let focused = keyboardFocus || systemFocus
        let active = enabled && (hovered || focused)
        let down = enabled && (pressed || nativePress)
        Group {
            if stacked {
                VStack(spacing: 3) {
                    cross
                    if showsEscape { keycap }
                }
            } else {
                HStack(spacing: 7) {
                    if showsEscape { keycap }
                    cross
                }
            }
        }
        .fixedSize()
        .overlay(alignment: .bottom) {
            if enabled && focused && !showsEscape {
                Rectangle().fill(.white).frame(height: 1).offset(y: 2)
            }
        }
        .opacity(!enabled ? 0.4 : down ? 0.68 : active ? 1 : 0.88)
        .scaleEffect(reduceMotion ? 1 : down ? 0.90 : active ? 1.07 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: active)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: down)
        .accessibilityHidden(true)
    }

    private var cross: some View {
        Image(systemName: "xmark")
            .font(.system(size: stacked && !showsEscape ? 14 : 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 14, height: 14)
    }

    private var keycap: some View {
        Self.escape.overlay {
            if enabled && (keyboardFocus || systemFocus) {
                RoundedRectangle(cornerRadius: 5).strokeBorder(.white, lineWidth: 1)
            }
        }
    }

    static var escape: some View {
        // The graphite cap stays dark even when the host uses light appearance.
        HotkeyHintView(keys: ["Esc"], style: .graphite, size: .compact)
            .environment(\.colorScheme, .dark)
    }
}

struct EdgeCloseButton: View {
    let width: CGFloat
    let height: CGFloat
    let showsEscape: Bool
    let label: String
    var pressed = false
    let action: () -> Void
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            EdgeCloseLabel(showsEscape: showsEscape, hovered: hovered, pressed: pressed, keyboardFocus: focused)
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .focused($focused)
        .background(CaseHoverRegion(active: $hovered))
        .focusEffectDisabled()
        .accessibilityLabel(Text(label))
    }

    private struct PressStyle: ButtonStyle {
        @Environment(\.islandHoverNativePressed) private var nativePress

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.environment(\.islandHoverNativePressed, nativePress || configuration.isPressed)
        }
    }
}
