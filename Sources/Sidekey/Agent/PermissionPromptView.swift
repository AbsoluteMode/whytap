import SwiftUI

/// A compact review in the answer slot. Only the content scrolls. A recipient,
/// a URL or Markdown supplied by a tool must never turn into a clickable link.
struct PermissionPromptView: View {
    let prompt: PermissionPrompt
    let onAllow: () -> Void
    let onDeny: () -> Void
    @Environment(\.islandAnswerHitBridge) private var bridge
    @State private var armed = false
    @State private var height: CGFloat = 110
    @State private var titleHeight: CGFloat = 0

    // Keep the destination visible during review. A very long chat name can
    // scroll with the message instead of crowding the entire message out.
    private var pinned: Bool { titleHeight <= 76 }
    private var bodyLimit: CGFloat { pinned ? 260 - titleHeight : 270 }

    var body: some View {
        Group {
            if let bridge { card.islandHoverHitRegion(bridge: bridge, surface: .agentAnswer) }
            else { card }
        }
        .task(id: prompt.id) {
            armed = false
            do { try await Task.sleep(for: .milliseconds(500)); armed = true } catch {}
        }
    }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 3) {
            let lines = prompt.summary.split(separator: "\n", maxSplits: 1)
            Text(verbatim: prompt.isTelegramChat ? lines.first.map(String.init) ?? prompt.summary : prompt.action)
                .font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if prompt.isTelegramChat, lines.count == 2 {
                Text(verbatim: String(lines[1]))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(white: 0.75))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { titleHeight = $0 }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: prompt.isChatRead ? "text.bubble.fill" :
                        (prompt.isTelegramChat ? "paperplane.fill" : "hand.raised.fill"))
                    .foregroundStyle(Color(red: 0.42, green: 0.82, blue: 1))
                Text(verbatim: prompt.heading)
                    .font(.system(size: 12, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    DecisionButton(title: prompt.isChatRead ? "Read" : (prompt.isTelegramChat ? "Send" : "Accept"),
                                   affirmative: true, request: prompt.id, action: onAllow)
                        .disabled(!armed)
                    DecisionButton(title: "Cancel", affirmative: false, request: prompt.id, action: onDeny)
                }
            }
            if pinned { destination }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !pinned { destination }
                    if let path = prompt.attachmentPath {
                        HStack(spacing: 9) {
                            Image(systemName: "paperclip").font(.system(size: 17))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: (path as NSString).lastPathComponent)
                                    .font(.system(size: 13, weight: .semibold))
                                Text(verbatim: "Server · " + (path as NSString).deletingLastPathComponent)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color(white: 0.76))
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                    }
                    if !prompt.detail.isEmpty {
                        Text(verbatim: prompt.detail)
                            .font(.system(size: prompt.isTelegramChat ? 14 : 12,
                                          design: prompt.isTelegramChat ? .default : .monospaced))
                            .lineSpacing(3)
                            .foregroundStyle(Color(white: 0.92))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .frame(height: min(bodyLimit, ceil(height) + 2))
            .scrollBounceBehavior(.basedOnSize)
            if height > bodyLimit {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.arrow.down")
                    Text("Scroll to review")
                    Spacer()
                    if prompt.isTelegramChat && !prompt.isChatRead {
                        Text("\(prompt.detail.count) characters")
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color(white: 0.74))
            }
        }
        .padding(15)
        .foregroundStyle(.white)
        .background(Color(white: 0.095), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.18)))
        .environment(\.colorScheme, .dark)
    }
}

private struct DecisionButton: View {
    let title: String
    let affirmative: Bool
    let request: String
    let action: () -> Void
    @Environment(\.islandAnswerHitBridge) private var bridge
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool

    var body: some View {
        if let bridge, enabled {
            button.islandHoverHitTarget(bridge: bridge, id: .init(approval: request, affirmative: affirmative),
                                        context: "", action: action)
        } else { button }
    }

    private var button: some View {
        Button(action: action) {
            HotkeyHintView(keys: [affirmative ? "Y" : "N"], style: .keycaps, size: .regular)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(DecisionStyle(affirmative: affirmative, focused: focused))
        .focused($focused)
        .accessibilityLabel(affirmative ? "\(title), Y" : "Cancel, N")
    }
}

private struct DecisionStyle: ButtonStyle {
    let affirmative: Bool
    let focused: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed || nativePressed
        let fill = affirmative ? Color.cyan : Color.white
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        configuration.label
            .background(fill.opacity(enabled ? (pressed ? 0.32 : hovered ? 0.16 : 0) : 0), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(enabled && focused ? 1 : 0), lineWidth: 2))
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 }
    }
}
