import SwiftUI

/// Passive Drop shortcut legend. The editor keeps keyboard focus.
struct DropEditHint: View {
    let shortcut: HotkeyShortcut
    let gesture: HotkeyGesture

    var hotkey: HotkeyHintView {
        HotkeyHintView(label: gesture == .hold ? gesture.voiceTitle : nil,
                       contents: shortcut.contents, style: .graphite,
                       size: shortcut.contents.count == 1 ? .regular : .compact)
    }

    var width: CGFloat {
        let hint = hotkey
        // Keep the original breathing room for a single key. Each additional
        // cap uses the compact spacing, including Hold when present.
        let base = max(hint.compact ? 0 : 92, 60 + hint.graphiteCapsWidth)
        return base + (hint.label == nil ? 0 : (hint.compact ? 28 : 32))
    }

    var body: some View {
        HStack(spacing: 8) {
            hotkey
                .environment(\.colorScheme, .dark)
            Text("Edit")
                .font(.system(size: 13, weight: .medium))
                .tracking(-0.12)
                .foregroundStyle(Color(hexCSS: "#E6E5E3"))
        }
        .padding(.trailing, 9)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }
}
