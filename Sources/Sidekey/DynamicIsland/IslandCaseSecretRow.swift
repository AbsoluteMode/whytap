import SwiftUI

/// One icon action on a Case row. The order of a row's `actions` is the order
/// of its buttons, left to right.
struct IslandCaseRowAction: Equatable, Identifiable {
    let systemImage: String
    let accessibilityIdentifier: String
    let accessibilityLabel: String

    var id: String { accessibilityIdentifier }
}

/// A Case key: monospace name, optional description, then pencil / copy /
/// delete. Never receives or renders the stored value.
struct IslandCaseSecretRow: View {
    static let edit = IslandCaseRowAction(systemImage: "pencil", accessibilityIdentifier: "case.secret.edit", accessibilityLabel: "Edit key")
    static let copy = IslandCaseRowAction(systemImage: "doc.on.doc", accessibilityIdentifier: "case.secret.copy", accessibilityLabel: "Copy key")
    static let delete = IslandCaseRowAction(systemImage: "trash", accessibilityIdentifier: "case.secret.delete", accessibilityLabel: "Delete key")
    /// The copy button for a moment after its key was copied: a checkmark in
    /// the same place, still the copy button (same identifier, same action).
    static let copied = IslandCaseRowAction(systemImage: "checkmark", accessibilityIdentifier: copy.accessibilityIdentifier, accessibilityLabel: "Copied")
    static let actions = [edit, copy, delete]

    /// The row's buttons, left to right; the copy button reads `copied`
    /// while `isCopied`.
    static func actions(isCopied: Bool) -> [IslandCaseRowAction] {
        isCopied ? [edit, copied, delete] : actions
    }
    /// Under a key whose value is too short for `whytap case run` to mask.
    static let notMaskedHint = "Not masked in output"
    static let detectedHint = "Detected in AI chat"

    @Environment(\.colorScheme) private var colorScheme
    let row: CaseDisplayRow
    var detectedInAIChat = false
    var isDropTargeted = false
    /// This key was copied a moment ago: its copy button shows a checkmark.
    var isCopied = false
    var canModify = true
    let onEdit: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    Text(row.displayName)
                        .font(.system(size: IslandCaseVaultStyle.nameFontSize, weight: .semibold, design: .monospaced))
                        .foregroundStyle(IslandInk.color.opacity(0.88))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("case.secret.name")
                    if detectedInAIChat {
                        Circle()
                            .fill(colorScheme == .dark ? Color(red: 1, green: 0.748, blue: 0.333)
                                  : Color(red: 0.69, green: 0.36, blue: 0.02))
                            .frame(width: 6, height: 6)
                            .frame(width: 14, height: 16)
                            .contentShape(Rectangle())
                            .help(Self.detectedHint)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Self.detectedHint)
                            .accessibilityIdentifier("case.secret.detected")
                    }
                }

                if !row.description.isEmpty {
                    Text(row.description)
                        .font(.system(size: IslandCaseVaultStyle.descriptionFontSize, weight: .medium))
                        .foregroundStyle(IslandInk.color.opacity(0.46))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if row.valueNotMasked {
                    Label(Self.notMaskedHint, systemImage: "eye")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: IslandCaseVaultStyle.descriptionFontSize, weight: .medium))
                        .foregroundStyle(Color.orange.opacity(0.78))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityIdentifier("case.secret.notMasked")
                        .help("This value is under 4 bytes, so whytap case run can’t mask it in output")
                }
            }
            .layoutPriority(-1)

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                ForEach(Self.actions(isCopied: isCopied)) { action in
                    IslandCaseIconButton(action: action, isConfirmation: action == Self.copied, perform: perform(action))
                        .disabled(!canModify && action.accessibilityIdentifier != Self.copy.accessibilityIdentifier)
                }
            }
            .fixedSize()
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, row.description.isEmpty && !row.valueNotMasked ? 0 : 3)
        .frame(minHeight: IslandCaseVaultStyle.childRowHeight)
        .background(RoundedRectangle(cornerRadius: IslandCaseVaultStyle.rowCornerRadius, style: .continuous)
            .fill(IslandInk.color.opacity(isDropTargeted ? 0.14 : 0.06)))
        .overlay(RoundedRectangle(cornerRadius: IslandCaseVaultStyle.rowCornerRadius, style: .continuous)
            .stroke(IslandInk.color.opacity(0.08), lineWidth: 0.7))
        .contentShape(Rectangle())
    }

    /// What a button does, by its identifier, so the checkmark shown after
    /// a copy is still the copy button and never falls through to delete.
    func perform(_ action: IslandCaseRowAction) -> () -> Void {
        switch action.accessibilityIdentifier {
        case Self.edit.accessibilityIdentifier: return onEdit
        case Self.copy.accessibilityIdentifier: return onCopy
        case Self.delete.accessibilityIdentifier: return onDelete
        default: return {}
        }
    }
}

/// "+ Key in <project>": the first row of an expanded project, above its keys.
struct IslandCaseAddKeyRow: View {
    let projectName: String
    let action: () -> Void

    static func title(projectName: String) -> String {
        "+ Key in \(projectName)"
    }

    var body: some View {
        Button(action: action) {
            Text(Self.title(projectName: projectName))
                .font(.system(size: IslandCaseVaultStyle.nameFontSize, weight: .medium))
                .foregroundStyle(.white.opacity(0.52))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: IslandCaseVaultStyle.childRowHeight, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: IslandCaseVaultStyle.rowCornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.16), style: StrokeStyle(lineWidth: 0.8, dash: [3, 2])))
                .contentShape(Rectangle())
        }
        .buttonStyle(CaseAccessButtonStyle(cornerRadius: IslandCaseVaultStyle.rowCornerRadius))
        .accessibilityIdentifier("case.project.addKey")
    }
}

struct IslandCaseIconButton: View {
    let action: IslandCaseRowAction
    /// Draws the icon as a confirmation (green), for the checkmark after a copy.
    var isConfirmation = false
    let perform: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var buttonFill: Color {
        if isConfirmation { return Color.green.opacity(0.16) }
        return colorScheme == .dark ? .white.opacity(0.10) : IslandInk.color.opacity(0.62)
    }

    var body: some View {
        Button(action: perform) {
            Image(systemName: action.systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isConfirmation ? Color.green.opacity(0.92) : Color.white.opacity(0.74))
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .frame(width: IslandCaseVaultStyle.iconButtonSize, height: IslandCaseVaultStyle.iconButtonSize)
                .background(Circle().fill(buttonFill))
                .contentShape(Rectangle())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isConfirmation)
        }
        .buttonStyle(IconStyle())
        .help(action.accessibilityLabel)
        .accessibilityLabel(action.accessibilityLabel)
        .accessibilityIdentifier(action.accessibilityIdentifier)
    }

    private struct IconStyle: ButtonStyle {
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @State private var hovered = false

        func makeBody(configuration: Configuration) -> some View {
            let highlight = enabled && (configuration.isPressed || hovered)
            configuration.label
                .background(Circle().fill(.white.opacity(highlight ? (configuration.isPressed ? 0.38 : 0.21) : 0)))
                .overlay(Circle().strokeBorder(.white.opacity(enabled && focused ? 0.85 : 0), lineWidth: 1)
                    .allowsHitTesting(false))
                .opacity(enabled ? 1 : 0.4)
                .background(CaseHoverRegion(active: $hovered))
        }
    }
}

/// Keep hover live in the non-activating panel even while another app is key.
/// The tracking area follows clipping and leaves all clicks to the SwiftUI button.
struct CaseHoverRegion: NSViewRepresentable {
    @Binding var active: Bool

    func makeNSView(context: Context) -> Target {
        let target = Target()
        // Without clipping, visibleRect can be the entire scroll viewport.
        target.clipsToBounds = true
        target.addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: target, userInfo: nil))
        return target
    }

    func updateNSView(_ view: Target, context: Context) {
        view.setHovered = { active = $0 }
    }

    final class Target: NSView {
        var setHovered: (Bool) -> Void = { _ in }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { setHovered(true) }
        override func mouseExited(with event: NSEvent) { setHovered(false) }
    }
}
