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
        let caps = shortcut.contents.map { cap -> KeycapContent in
            if case .prefixedGlyph(_, let glyph, let label) = cap {
                return .prefixedGlyph(prefix: "R", glyph: glyph, accessibilityLabel: label)
            }
            return cap
        }
        let outline = RoundedRectangle(cornerRadius: 7, style: .continuous)
        HStack(spacing: 8) {
            HotkeyHintView(contents: caps, style: .keycaps, size: caps.count == 1 ? .regular : .compact)
                .environment(\.colorScheme, .dark)
                .background(LinearGradient(colors: [Color(red: 0.15, green: 0.22, blue: 0.30),
                                                     Color(red: 0.21, green: 0.17, blue: 0.30)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing), in: outline)
                .overlay(outline.strokeBorder(Color(red: 0.77, green: 0.80, blue: 1).opacity(0.65)))
                .shadow(color: .purple.opacity(0.32), radius: 5)
            Text(unchanged ? "No changes" : "Edit")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .purple.opacity(0.6), radius: 4)
        }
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
