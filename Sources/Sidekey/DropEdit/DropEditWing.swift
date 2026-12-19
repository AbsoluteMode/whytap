import SwiftUI

/// Passive hotkey legend. It never takes keyboard focus away from the editor.
struct DropEditHint: View {
    let shortcut: HotkeyShortcut

    static func width(for shortcut: HotkeyShortcut) -> CGFloat {
        let count = shortcut.contents.count
        return count == 1 ? 92 : 56 + CGFloat(count) * 20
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
            Text("Edit")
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
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var levels: [Float] = []

    static func width(for text: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let measured = (text as NSString).size(withAttributes: [.font: font]).width
        return min(IslandFrameLayout.agentWingRecordingWidth, max(104, ceil(measured) + 60))
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(0..<7, id: \.self) { i in
                    let amplitude = reduced || levels.isEmpty ? 0.5 : CGFloat(levels[min(levels.count - 1, i * levels.count / 7)])
                    let shape = CGFloat(4 - abs(i - 3))
                    Capsule().frame(width: 2.4, height: 3 + shape * (1.2 + min(3.2, max(0, amplitude * 5))))
                }
            }
            .foregroundStyle(.white)
            .overlay(LinearGradient(colors: [.cyan, .indigo, .purple, .pink], startPoint: .leading, endPoint: .trailing)
                .blendMode(.sourceAtop))
            .compositingGroup()
            .animation(reduced ? nil : .easeOut(duration: 0.1), value: levels)
            .accessibilityHidden(true)
            Text(transcript.isEmpty ? IslandAgentWingView.recordingPlaceholder : transcript)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(transcript.isEmpty ? 0.68 : 1))
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.horizontal, 8)
        .onReceive(AppState.shared.$audioLevels) { if !reduced { levels = $0 } }
        .allowsHitTesting(false)
    }
}
