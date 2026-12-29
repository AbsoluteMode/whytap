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
        VStack(spacing: 7) {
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
            .confirmationSurface()
            choices
        }
        .environment(\.colorScheme, .dark)
    }
}

/// Equal-width targets let the nonactivating Adaptive Dictation panel
/// forward first clicks exactly, even with different bindings on each side.
struct ApprovalChoices: View {
    static let spacing: CGFloat = 7
    let accept: [KeycapContent]
    let decline: [KeycapContent]
    let allowTitle: String
    let denyTitle: String
    let enabled: Bool
    var optionHeld = false
    var selected: Bool? = nil
    var destructive = false
    var named = false
    let choose: (Bool) -> Void

    var body: some View {
        let width = max(ConfirmationKeyLabel.width(accept), ConfirmationKeyLabel.width(decline))
        HStack(spacing: Self.spacing) {
            ForEach(destructive ? [false, true] : [true, false], id: \.self) { allow in
                let keys = allow ? accept : decline
                let title = allow ? allowTitle : denyTitle
                Button { choose(allow) } label: {
                    if named || destructive {
                        ConfirmationLabel(title: title, contents: keys, optionHeld: optionHeld,
                                          selected: selected == allow)
                    } else {
                        ConfirmationKeyLabel(affirmative: allow, keys: keys,
                                             selected: selected == allow, optionHeld: optionHeld)
                    }
                }
                .frame(width: destructive ? nil : named ? max(146, min(156, width + 90)) : width)
                .buttonStyle(ConfirmationButtonStyle(selected: selected == allow, destructive: allow && destructive))
                .accessibilityLabel(title)
                .accessibilityHint(keys.map(\.spokenName).joined(separator: " "))
                .help(title)
                .disabled(!enabled)
            }
        }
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
