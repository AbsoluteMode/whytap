import SwiftUI

/// Passive hotkey legend. It never takes keyboard focus away from the editor.
struct DropEditHint: View {
    let shortcut: HotkeyShortcut
    let gesture: HotkeyGesture
    var unchanged = false

    var hotkey: HotkeyHintView {
        HotkeyHintView(label: !unchanged && gesture == .hold ? gesture.voiceTitle : nil,
                       contents: shortcut.contents, style: .graphite,
                       size: shortcut.contents.count == 1 ? .regular : .compact)
    }

    var width: CGFloat {
        let count = shortcut.contents.count
        let base: CGFloat = count == 1 ? 92 : 56 + CGFloat(count) * 20
        if unchanged { return base + 54 }
        // Include the Hold label and its gap at the regular or compact keycap size.
        return base + (hotkey.label == nil ? 0 : (count == 1 ? 32 : 28))
    }

    var body: some View {
        HStack(spacing: 8) {
            hotkey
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
