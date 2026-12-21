import SwiftUI

/// Passive hotkey legend. It never takes keyboard focus away from the editor.
struct DropEditHint: View {
    let shortcut: HotkeyShortcut
    var unchanged = false

    static func width(for shortcut: HotkeyShortcut, unchanged: Bool = false) -> CGFloat {
        let count = shortcut.contents.count
        return (count == 1 ? 92 : 56 + CGFloat(count) * 20) + (unchanged ? 54 : 0)
    }

    var body: some View {
        HStack(spacing: 8) {
            HotkeyHintView(contents: shortcut.contents, style: .graphite,
                           size: shortcut.contents.count == 1 ? .regular : .compact)
                .environment(\.colorScheme, .dark)
            Text(unchanged ? "No changes" : "Edit")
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

struct DropEditVoice: View {
    let transcript: String

    static func width(for text: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let measured = (text as NSString).size(withAttributes: [.font: font]).width
        return min(IslandFrameLayout.agentWingRecordingWidth, max(92, ceil(measured) + 20))
    }

    var body: some View {
        Text(transcript.isEmpty ? IslandAgentWingView.recordingPlaceholder : transcript)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(transcript.isEmpty ? 0.68 : 1))
            .lineLimit(1)
            .truncationMode(.head)
            .padding(.horizontal, 8)
            .allowsHitTesting(false)
    }
}
