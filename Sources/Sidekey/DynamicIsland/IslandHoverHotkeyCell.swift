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
                .overlay(shape.fill(accent.opacity(0.18)))
        }
        .islandHoverHitRegion(bridge: bridge, surface: .hotkeyEditor)
    }

    /// Keep a normal chord in a single 30 pt chip. For long chords the
    /// recorder covers one disabled neighbour, without moving any grid cell.
    private var compactCell: some View {
        let expanded = editor.surface == .moreTools && editor.keys.count > 2
        let actualWidth = expanded ? width * 2 + IslandHoverControlsLayout.columnSpacing : width
        let showsAnswers = reviewing && editor.surface == .edgeShortcuts && actualWidth >= 220
        let hintsWidth = actualWidth - (showsAnswers ? 106 : reviewing ? 58 : 14)
        return HStack(spacing: showsAnswers ? 5 : 4) {
            Group {
                if editor.keys.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "keyboard")
                        Text("Press keys")
                    }
                    .font(.system(size: 11, weight: .medium))
                } else {
                    IslandHoverHotkeyHint(contents: editor.keys, width: hintsWidth, saved: false)
                        .frame(height: showsAnswers ? 28 : nil)
                        .background {
                            if showsAnswers { ConfirmationSurface(radius: 14) }
                        }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Bind hotkey for \(editor.title)")
            .accessibilityValue(editor.keys.isEmpty ? "Press keys" : HotkeySettingRow.spokenKeys(editor.keys))
            .accessibilityFocused($readsKeys)
            if reviewing {
                button(.cancel, showsHint: showsAnswers)
                button(.confirm, showsHint: showsAnswers)
                    .disabled(!editor.canConfirm)
            }
        }
        .foregroundStyle(.white)
        .frame(width: actualWidth, height: IslandHoverMoreToolsLayout.rowHeight)
        .background {
            if !showsAnswers {
                Capsule().fill(Color(white: 0.13))
                    .overlay(Capsule().fill(accent.opacity(0.18)))
            }
        }
        .clipShape(Capsule())
        .islandHoverHitRegion(bridge: bridge, surface: .hotkeyEditor)
        .frame(width: width, alignment: expandLeft ? .trailing : .leading)
        .animation(Self.transitionAnimation(reduceMotion: reduceMotion), value: expanded)
    }

    private func button(_ action: IslandHoverHotkeyEditor.Action, showsHint: Bool = false) -> some View {
        let save = action == .confirm
        let compact = editor.surface == .moreTools || editor.surface == .edgeShortcuts
        let size: CGFloat = showsHint ? 28 : compact ? 21 : 26
        let returnTarget = editor.focused ?? .confirm
        let label = save ? "Save hotkey for \(editor.title)" : "Cancel"
        return Button { editor.perform(action) } label: {
            HStack(spacing: 4) {
                Image(systemName: save ? "checkmark" : "xmark")
                    .font(.system(size: compact ? 10 : 12, weight: .bold))
                if showsHint {
                    // Return follows keyboard focus. Escape always cancels.
                    if !save && returnTarget != .cancel {
                        HotkeyHintView.confirmation([.symbol("escape", accessibilityLabel: "Escape")])
                    } else if action == returnTarget && (!save || editor.canConfirm) {
                        HotkeyHintView.confirmation([.symbol("return", accessibilityLabel: "Return")])
                    }
                }
            }
            .frame(width: showsHint ? 48 : size, height: size)
            .contentShape(Rectangle())
        }
        .buttonStyle(ConfirmationButtonStyle(focused: editor.focused == action, radius: size / 2))
        .islandHoverHitTarget(bridge: bridge, id: .init(hotkey: action, surface: editor.surface), context: context,
                              action: { editor.perform(action) })
        .help(label)
        .accessibilityLabel(label)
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
        "Home": "arrow.up.left", "End": "arrow.down.right", "Tab": "arrow.right.to.line",
        "Return": "return", "Enter": "arrow.turn.down.left"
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
