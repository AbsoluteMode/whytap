import SwiftUI

/// A passive overlay on the frozen canvas, separate from the exported pixels.
struct ScreenshotFullDisplayHint: View {
    let shortcut: HotkeyShortcut

    var spokenHint: String {
        let keys = shortcut.contents.map(\.spokenName).joined(separator: ", ")
        return "Press \(keys) again for full screen"
    }

    var body: some View {
        HStack(spacing: 8) {
            Text("Press")
            HotkeyHintView(contents: shortcut.contents, style: .graphite)
            Text("again for full screen")
        }
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.black.opacity(0.84), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .environment(\.colorScheme, .dark) // Graphite keycaps sit on a dark background in both appearances.
        .fixedSize()
        .accessibilityHidden(true) // The canvas announces the instruction in its help.
    }
}
