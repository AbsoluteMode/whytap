import SwiftUI

/// Switch's two word lists in the island hover: type a word the way it comes
/// out, see what it is in the other layout, and put it on "Always replace" or
/// "Never replace". The same lists as in Settings -> Switch.
// WHY: .project-docs/decisions/2026-11-29-layout-switch.md
@MainActor
struct IslandSwitchWordsPanel: View {
    @ObservedObject var controller: LayoutSwitchController
    @Environment(\.islandEdgeStyle) private var edge
    @State private var focused = true
    @State private var draft = ""
    @State private var refused = false

    private var typed: String { draft.trimmingCharacters(in: .whitespaces) }

    static func pair(_ typed: String, _ other: String?) -> String {
        other.map { "\(typed) → \($0)" } ?? typed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ZStack(alignment: .leading) {
                    if draft.isEmpty {
                        Text(edge ? "Word, e.g. ддь" : "Type a word as it comes out, e.g. ддь")
                            .lineLimit(edge ? 1 : nil)
                            .font(.system(size: edge ? 11.5 : 10.5, weight: .medium))
                            .foregroundStyle(IslandInk.color.opacity(edge ? 0.66 : 0.42))
                            .padding(.leading, 10)
                            .allowsHitTesting(false)
                    }
                    IslandFillerInputField(text: $draft, isFocused: !edge || focused,
                                           onSubmit: { add(always: true) },
                                           onFocusChange: { if edge { focused = $0 } })
                        .accessibilityLabel("Word typed in the wrong keyboard layout")
                        .padding(.horizontal, 10)
                }
                .frame(height: 30)
                .modifier(EdgeEditorSurface(focused: focused, invalid: refused,
                    border: refused ? Color.red.opacity(0.62) : IslandInk.color.opacity(0.18)))
                IslandSwitchWordsButton(title: "Always", enabled: !typed.isEmpty) { add(always: true) }
                IslandSwitchWordsButton(title: "Never", enabled: !typed.isEmpty) { add(always: false) }
            }
            Text(hint)
                .font(.system(size: edge ? 11 : 10, weight: .medium))
                .foregroundStyle(edge && refused ? Color.orange : IslandInk.color.opacity(edge ? 0.74 : 0.55))
                .lineLimit(1)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    group("Always replace", controller.always, remove: controller.removeAlways)
                    group("Never replace", controller.exceptions, remove: controller.removeException)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .edgeContentHeight(.switchWords, adding: 80)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: draft) { _, _ in refused = false }
    }

    private var hint: String {
        if refused { return "That word reads the same in both layouts." }
        if typed.isEmpty { return edge ? "Press Return to always replace this word." : "Enter adds to Always replace." }
        return Self.pair(typed, controller.counterpart(of: typed))
    }

    @ViewBuilder
    private func group(_ title: String, _ words: [String], remove: @escaping (String) -> Void) -> some View {
        if !words.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(IslandInk.color.opacity(edge ? 0.72 : 0.5))
                IslandFillerFlowLayout(spacing: 6) {
                    ForEach(words, id: \.self) { word in
                        IslandFillerChip(term: Self.pair(word, controller.counterpart(of: word))) { remove(word) }
                    }
                }
            }
        }
    }

    private func add(always: Bool) {
        guard !typed.isEmpty else { return }
        if always {
            refused = !controller.addAlways(typed)
        } else {
            controller.addException(typed)
            refused = false
        }
        if !refused { draft = "" }
    }
}

private struct IslandSwitchWordsButton: View {
    let title: String
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(IslandInk.color.opacity(enabled ? 0.92 : 0.4))
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Capsule().fill(IslandInk.color.opacity(hovering && enabled ? 0.22 : 0.13)))
                .contentShape(Capsule())
        }
        .modifier(EdgeButton(radius: 15))
        .disabled(!enabled)
        .onHover { hovering = $0 }
    }
}
