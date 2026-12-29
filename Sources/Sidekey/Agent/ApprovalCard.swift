import SwiftUI

/// Shared review surface. Each caller supplies its actual keycaps and retains
/// ownership of arming, shortcuts and the decision itself.
struct ApprovalCard<Icon: View, Footer: View>: View {
    let heading: String
    let title: String
    let subtitle: String
    let detail: String
    var attachmentPath: String? = nil
    var detailIsProse = false
    var monospaced = false
    var inlineSubtitle = false
    var pendingCount = 0
    var reviewLimit: CGFloat = 270
    var detailLabel: String? = nil
    let choices: ApprovalChoices
    @ViewBuilder let icon: Icon
    @ViewBuilder let footer: Footer
    @State private var height: CGFloat = 110
    @State private var titleHeight: CGFloat = 0
    @Environment(\.islandEdgeStyle) private var edge

    // Keep the destination visible during review. A very long chat name can
    // scroll with the message instead of crowding the entire message out.
    private var pinned: Bool { titleHeight <= 76 && titleHeight + 60 <= reviewLimit }
    private var bodyLimit: CGFloat { pinned ? reviewLimit - 10 - titleHeight : reviewLimit }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 3) {
            if inlineSubtitle {
                let key = Text(verbatim: title).font(.system(size: 15, weight: .semibold))
                let context = Text(verbatim: subtitle.isEmpty ? "" : "  ·  " + subtitle)
                    .font(.system(size: 12, weight: .medium)).foregroundColor(Color(white: 0.75))
                ViewThatFits(in: .horizontal) {
                    (key + context).fixedSize()
                    VStack(alignment: .leading, spacing: 3) {
                        key
                        if !subtitle.isEmpty {
                            Text(verbatim: subtitle).font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color(white: 0.75))
                        }
                    }
                }
                .accessibilityAddTraits(.isHeader)
            } else {
                Text(verbatim: title)
                    .font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            if !inlineSubtitle, !subtitle.isEmpty {
                Text(verbatim: subtitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(white: 0.75))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { titleHeight = $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                icon.accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: heading).fixedSize()
                    Text(verbatim: heading.replacingOccurrences(of: " · ", with: "\n"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                if pendingCount > 0 {
                    Text("+\(pendingCount)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.14), in: Capsule())
                        .fixedSize()
                        .accessibilityLabel("\(pendingCount) more in queue")
                }
                choices.fixedSize()
            }
            if pinned, !title.isEmpty { destination }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !pinned, !title.isEmpty { destination }
                    if let path = attachmentPath {
                        let file = (path as NSString).lastPathComponent
                        let folder = String(path.dropLast(file.count))
                        (Text(verbatim: folder).foregroundColor(Color(white: 0.72))
                         + Text(verbatim: file).fontWeight(.semibold))
                            .font(.system(size: 13))
                            .lineSpacing(2)
                    }
                    if !detail.isEmpty {
                        Text(verbatim: detail)
                            .font(.system(size: detailIsProse ? 14 : 12,
                                          design: monospaced ? .monospaced : .default))
                            .lineSpacing(3)
                            .foregroundStyle(Color(white: 0.92))
                            .accessibilityLabel(Text(verbatim: detailLabel ?? detail))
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
                    if detailIsProse {
                        Text("\(detail.count) characters")
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color(white: 0.74))
            }
            footer
        }
        .padding(15)
        .foregroundStyle(.white)
        .background {
            if edge {
                EdgePanelSurface(radius: 18)
            } else {
                let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
                shape.fill(Color(white: 0.095))
                    .overlay(shape.strokeBorder(.white.opacity(0.18)))
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

struct ApprovalChoices: View {
    static let spacing: CGFloat = 2
    let accept: [KeycapContent]
    let decline: [KeycapContent]
    let allowTitle: String
    let denyTitle: String
    let enabled: Bool
    var armed = true
    var request: String? = nil
    var optionHeld = false
    var selected: Bool? = nil
    var destructive = false
    let choose: (Bool) -> Void

    var body: some View {
        HStack(spacing: Self.spacing) {
            ForEach([true, false], id: \.self) { allow in
                DecisionButton(title: allow ? allowTitle : denyTitle, affirmative: allow,
                               contents: allow ? accept : decline, request: request,
                               optionHeld: optionHeld, selected: selected, destructive: destructive) { choose(allow) }
                    .disabled(!enabled || (allow && !armed))
            }
        }
    }
}

extension HotkeyHintView {
    static func approval(_ contents: [KeycapContent], optionHeld: Bool) -> Self {
        var hint = HotkeyHintView(contents: contents, style: .keycaps, size: .compact)
        if optionHeld {
            hint.highlightedCaps = [.text(HotkeyGlyph.option)]
            hint.highlightColor = Color(white: 0.91)
        }
        return hint
    }
}

private struct DecisionButton: View {
    let title: String
    let affirmative: Bool
    let contents: [KeycapContent]
    let request: String?
    let optionHeld: Bool
    let selected: Bool?
    let destructive: Bool
    let action: () -> Void
    @Environment(\.islandAnswerHitBridge) private var bridge
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let request, let bridge, enabled {
            button.islandHoverHitTarget(bridge: bridge, id: .init(approval: request, affirmative: affirmative),
                                        context: "", action: action)
        } else { button }
    }

    private var hint: HotkeyHintView {
        var hint = HotkeyHintView.approval(contents, optionHeld: selected == nil && optionHeld)
        if destructive && affirmative {
            hint.highlightedCaps = optionHeld ? contents : Array(contents.suffix(1))
            hint.highlightColor = tint
        } else if selected == affirmative {
            hint.highlightedCaps = contents
            hint.highlightColor = tint
        }
        return hint
    }

    private var tint: Color {
        if destructive { return affirmative ? Color(red: 1, green: 0.44, blue: 0.42) : .white }
        return affirmative ? Color(red: 0.38, green: 0.83, blue: 1) : Color(red: 1, green: 0.63, blue: 0.43)
    }

    private var button: some View {
        Button(action: action) {
            hint
                .frame(width: 46, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(DecisionStyle(tint: tint, chosen: selected == affirmative, focused: focused))
        .focused($focused)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.06), value: optionHeld)
        .accessibilityLabel(title + ", " + contents.map(\.spokenName).joined(separator: " "))
    }
}

struct DecisionStyle: ButtonStyle {
    let tint: Color
    let chosen: Bool
    let focused: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed

    static func fillOpacity(enabled: Bool, chosen: Bool, pressed: Bool, hovered: Bool, focused: Bool = false) -> Double {
        if chosen { return 0.34 }
        guard enabled else { return 0 }
        if pressed { return 0.32 }
        return hovered ? 0.16 : focused ? 0.24 : 0
    }

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed || nativePressed
        let fill = Self.fillOpacity(enabled: enabled, chosen: chosen, pressed: pressed, hovered: hovered, focused: focused)
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        configuration.label
            .background(tint.opacity(fill), in: shape)
            .overlay(shape.strokeBorder(chosen ? tint : .clear, lineWidth: 1))
            .focusEffectDisabled()
            .opacity(enabled || chosen ? 1 : 0.45)
            .onHover { hovered = $0 }
    }
}
