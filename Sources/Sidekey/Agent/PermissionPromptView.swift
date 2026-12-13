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

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: prompt.isTelegramMessage ? "paperplane.fill" : "hand.raised.fill")
                    .foregroundStyle(Color(red: 0.42, green: 0.82, blue: 1))
                Text(verbatim: prompt.isTelegramMessage ? "Telegram" : prompt.toolName)
                    .font(.system(size: 12, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    VStack(alignment: .leading, spacing: 3) {
                        let lines = prompt.summary.split(separator: "\n", maxSplits: 1)
                        Text(verbatim: prompt.isTelegramMessage ? lines.first.map(String.init) ?? prompt.summary : prompt.action)
                            .font(.system(size: 16, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        if prompt.isTelegramMessage, lines.count == 2 {
                            Text(verbatim: String(lines[1]))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color(white: 0.75))
                        }
                    }
                    Text(verbatim: prompt.detail)
                        .font(.system(size: prompt.isTelegramMessage ? 14 : 12,
                                      design: prompt.isTelegramMessage ? .default : .monospaced))
                        .lineSpacing(3)
                        .foregroundStyle(Color(white: 0.92))
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .frame(height: min(280, ceil(height) + 2))
            .scrollBounceBehavior(.basedOnSize)
            HStack(spacing: 8) {
                DecisionButton(title: "Cancel", affirmative: false, request: prompt.id, action: onDeny)
                DecisionButton(title: prompt.isTelegramMessage ? "Send" : "Accept", affirmative: true,
                               request: prompt.id, action: onAllow)
                    .disabled(!armed)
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
            HStack(spacing: 7) {
                Text(title).font(.system(size: 13, weight: .semibold))
                HotkeyHintView(keys: [affirmative ? "Y" : "N"], style: .keycaps, size: .compact)
            }
            .frame(maxWidth: .infinity, minHeight: 34)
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
        let fill = affirmative ? Color(red: 0.02, green: 0.36, blue: 0.72) : Color(white: 0.20)
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        configuration.label
            .background(fill, in: shape)
            .overlay(shape.fill(pressed ? Color.black.opacity(0.22) : .white.opacity(enabled && hovered ? 0.10 : 0)))
            .overlay(shape.strokeBorder(.white.opacity(enabled && focused ? 1 : 0.38), lineWidth: focused ? 2 : 1))
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 }
    }
}
