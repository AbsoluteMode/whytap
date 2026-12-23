import SwiftUI

/// The recorder fits one grid row. The instruction or error gets the
/// existing footer, so neither the grid nor the panel's hit band grows.
struct IslandHoverHotkeyCell: View {
    @ObservedObject var editor: IslandHoverHotkeyEditor
    let bridge: IslandHoverHitBridge
    let context: String
    let width: CGFloat
    var expandLeft = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var readsKeys: Bool

    static func transitionAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.15)
    }

    private var reviewing: Bool { editor.draft != nil }
    private var accent: Color { editor.warning == nil ? .cyan : .orange }

    var body: some View {
        Group {
            if editor.surface == .moreTools || editor.surface == .edgeShortcuts {
                compactCell
            } else {
                pinnedCell
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { editor.cancel() }
        .onAppear { readsKeys = true }
        .animation(Self.transitionAnimation(reduceMotion: reduceMotion), value: reviewing)
    }

    private var pinnedCell: some View {
        VStack(spacing: 4) {
            Group {
                if editor.keys.isEmpty {
                    Image(systemName: "keyboard")
                        .font(.system(size: 17, weight: .medium))
                } else {
                    IslandHoverHotkeyHint(contents: editor.keys, width: width - 10, saved: false)
                }
            }
            .frame(height: 18)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Set hotkey for \(editor.title)")
            .accessibilityValue(editor.keys.isEmpty ? "Press keys" : HotkeySettingRow.spokenKeys(editor.keys))
            .accessibilityFocused($readsKeys)
            if reviewing {
                HStack(spacing: 8) {
                    button(.cancel)
                    button(.confirm)
                        .disabled(!editor.canConfirm)
                }
                .transition(.opacity)
            } else {
                Text(editor.keys.isEmpty ? "Press keys" : editor.warning == nil ? "Release" : "Try again")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(height: 16)
            }
        }
        .foregroundStyle(.white)
        .frame(width: width, height: 62)
        .background {
            let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
            shape.fill(.black.opacity(0.52))
                .overlay(shape.fill(accent.opacity(0.12)))
                .overlay(shape.strokeBorder(accent.opacity(0.85), lineWidth: 1.25))
        }
        .islandHoverHitRegion(bridge: bridge, surface: .hotkeyEditor)
    }

    /// Keep a normal chord in a single 30 pt chip. For long chords the
    /// recorder covers one disabled neighbour, without moving any grid cell.
    private var compactCell: some View {
        let expanded = editor.surface == .moreTools && editor.keys.count > 2
        let actualWidth = expanded ? width * 2 + IslandHoverControlsLayout.columnSpacing : width
        return HStack(spacing: 4) {
            Group {
                if editor.keys.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "keyboard")
                        Text("Press keys")
                    }
                    .font(.system(size: 11, weight: .medium))
                } else {
                    IslandHoverHotkeyHint(contents: editor.keys, width: actualWidth - (reviewing ? 58 : 14), saved: false)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Bind hotkey for \(editor.title)")
            .accessibilityValue(editor.keys.isEmpty ? "Press keys" : HotkeySettingRow.spokenKeys(editor.keys))
            .accessibilityFocused($readsKeys)
            if reviewing {
                button(.cancel)
                button(.confirm)
                    .disabled(!editor.canConfirm)
            }
        }
        .foregroundStyle(.white)
        .frame(width: actualWidth, height: IslandHoverMoreToolsLayout.rowHeight)
        .background {
            Capsule().fill(Color(white: 0.13))
                .overlay(Capsule().fill(accent.opacity(0.13)))
                .overlay(Capsule().strokeBorder(accent.opacity(0.9), lineWidth: 1.25))
        }
        .clipShape(Capsule())
        .islandHoverHitRegion(bridge: bridge, surface: .hotkeyEditor)
        .frame(width: width, alignment: expandLeft ? .trailing : .leading)
        .animation(Self.transitionAnimation(reduceMotion: reduceMotion), value: expanded)
    }

    private func button(_ action: IslandHoverHotkeyEditor.Action) -> some View {
        let save = action == .confirm
        let compact = editor.surface == .moreTools || editor.surface == .edgeShortcuts
        let size: CGFloat = compact ? 21 : 26
        let label = save ? "Save hotkey for \(editor.title)" : "Cancel"
        return Button { editor.perform(action) } label: {
            Image(systemName: save ? "checkmark" : "xmark")
                .font(.system(size: compact ? 10 : 12, weight: .bold))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(HotkeyActionStyle(save: save, focused: editor.focused == action))
        .islandHoverHitTarget(bridge: bridge, id: .init(hotkey: action, surface: editor.surface), context: context,
                              action: { editor.perform(action) })
        .help(label)
        .accessibilityLabel(label)
    }

    private struct HotkeyActionStyle: ButtonStyle {
        let save: Bool
        let focused: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.islandHoverNativePressed) private var nativePressed

        func makeBody(configuration: Configuration) -> some View {
            let pressed = configuration.isPressed || nativePressed
            let tint = save ? Color.cyan : .white
            return configuration.label
                .foregroundStyle(save ? Color.black : Color.white)
                .background {
                    Circle().fill(tint.opacity(save ? 1 : 0.18))
                        .overlay(Circle().fill(enabled && pressed ? .black.opacity(0.28)
                                              : enabled && hovering ? .white.opacity(0.35) : .clear))
                        .overlay(Circle().strokeBorder(.white.opacity(save ? 0.25 : 0.6), lineWidth: 0.75))
                }
                .overlay {
                    if enabled && focused {
                        Circle().strokeBorder(.white, lineWidth: 1.5).padding(-3)
                    }
                }
                .opacity(enabled ? 1 : 0.36)
                .onHover { hovering = $0 }
        }
    }
}

struct IslandHoverHotkeyHint: View {
    let contents: [KeycapContent]
    let width: CGFloat
    let saved: Bool
    static let savedScale: CGFloat = 0.80
    static var savedOffset: CGFloat { KeycapView.compactSize * savedScale + 2 }

    /// A named key such as Forward Delete can join all four modifiers.
    /// Keep its spoken name and use the standard keyboard symbol in the cap.
    private static let symbols = [
        "Forward Delete": "delete.forward", "Delete": "delete.left", "Space": "space",
        "Page Up": "arrow.up.to.line", "Page Down": "arrow.down.to.line",
        "Home": "arrow.up.left", "End": "arrow.down.right", "Tab": "arrow.right.to.line"
    ]

    static func compactKeys(_ contents: [KeycapContent]) -> [KeycapContent] {
        contents.map { key in
            guard case .text(let name) = key else { return key }
            guard let symbol = Self.symbols[name] else { return key }
            return .symbol(symbol, accessibilityLabel: key.spokenName)
        }
    }

    static func naturalWidth(_ keys: [KeycapContent]) -> CGFloat {
        CGFloat(keys.count) * (KeycapView.compactSize + 4) - 4
    }

    var body: some View {
        let caps = Self.compactKeys(contents)
        let natural = Self.naturalWidth(contents)
        let scale = min(saved ? Self.savedScale : 1, width / max(1, natural))
        HotkeyHintView(contents: caps, style: .keycaps, size: .compact)
            .fixedSize()
            .scaleEffect(scale)
            .frame(width: width, height: KeycapView.compactSize * scale)
            .allowsHitTesting(false)
    }
}

struct IslandHoverHotkeyFooter: View {
    @ObservedObject var editor: IslandHoverHotkeyEditor
    @AccessibilityFocusState private var readsWarning: Bool

    var body: some View {
        HStack(spacing: 5) {
            if let warning = editor.warning {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(warning)
            } else if let draft = editor.draft, let caption = HotkeysSettingsView.bareKeyCaption(for: draft) {
                Text(caption)
            } else {
                Text(editor.tool == .meetingRecord ? "Extra hotkey for Record" : "Hotkey for \(editor.title)")
                if editor.draft == nil {
                    HotkeyHintView(keys: ["Esc"], style: .keycaps, size: .compact)
                    Text("to cancel")
                }
            }
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(2)
        .multilineTextAlignment(.center)
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 10)
        .accessibilityElement(children: .combine)
        .accessibilityFocused($readsWarning)
        .onChange(of: editor.warning) { _, value in readsWarning = value != nil }
    }
}
