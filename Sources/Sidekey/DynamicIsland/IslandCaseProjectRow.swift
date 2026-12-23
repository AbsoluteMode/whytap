import SwiftUI

/// Each header has its own add action, even when the project is collapsed.
/// Dropping a dragged key on it moves the key here.
struct IslandCaseProjectRow: View {
    static let add = IslandCaseRowAction(systemImage: "plus", accessibilityIdentifier: "case.project.addKey", accessibilityLabel: "Add key")
    static let edit = IslandCaseRowAction(systemImage: "pencil", accessibilityIdentifier: "case.project.edit", accessibilityLabel: "Edit project")
    static let delete = IslandCaseRowAction(systemImage: "trash", accessibilityIdentifier: "case.project.delete", accessibilityLabel: "Delete project")

    static let star = IslandCaseRowAction(systemImage: "star", accessibilityIdentifier: "case.project.star", accessibilityLabel: "Star project")
    static let unstar = IslandCaseRowAction(systemImage: "star.fill", accessibilityIdentifier: star.id, accessibilityLabel: "Unstar project")

    static func actions(isStarred: Bool) -> [IslandCaseRowAction] {
        [isStarred ? unstar : star, add, edit, delete]
    }

    /// "Delete project <name> and N keys?" with "key" for exactly one.
    static func deleteConfirmation(name: String, keyCount: Int) -> String {
        "Delete project \(name) and \(keyCount) \(keyNoun(keyCount))?"
    }

    static func keyNoun(_ count: Int) -> String {
        abs(count) == 1 ? "key" : "keys"
    }

    let section: CaseProjectSection
    let isExpanded: Bool
    let isDropTargeted: Bool
    let onToggle: () -> Void
    var onStar: () -> Void = {}
    var canAdd = true
    var onAdd: () -> Void = {}
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        let actions = Self.actions(isStarred: section.isStarred)
        let shape = RoundedRectangle(cornerRadius: IslandCaseVaultStyle.rowCornerRadius, style: .continuous)
        let actionsWidth = CGFloat(actions.count) * (IslandCaseVaultStyle.iconButtonSize + 4)
        return HStack(spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 5) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(IslandInk.color.opacity(0.52))
                        .frame(width: 10)

                    Text(section.name)
                        .font(.system(size: IslandCaseVaultStyle.nameFontSize, weight: .semibold))
                        .foregroundStyle(IslandInk.color.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(-1)

                    Text("\(section.keyCount)")
                        .font(.system(size: IslandCaseVaultStyle.descriptionFontSize, weight: .medium))
                        .foregroundStyle(IslandInk.color.opacity(0.46))
                        .fixedSize()

                    Spacer(minLength: 4)
                }
                .padding(.leading, 8)
                .frame(height: IslandCaseVaultStyle.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(CardPressStyle(trailing: actionsWidth + 6))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(section.name)
            .accessibilityValue("\(section.keyCount)")
            .accessibilityIdentifier("case.project.header")

            HStack(spacing: 4) {
                ForEach(actions) { action in
                    IslandCaseIconButton(action: action, isStarred: action == Self.unstar) {
                        if action.id == Self.star.id { onStar() }
                        else if action == Self.add { onAdd() }
                        else if action == Self.edit { onEdit() }
                        else if action == Self.delete { onDelete() }
                    }
                    .disabled(action == Self.add && !canAdd)
                }
            }
            .fixedSize()
        }
        .padding(.trailing, 6)
        .frame(height: IslandCaseVaultStyle.rowHeight)
        .background(shape.fill(IslandInk.color.opacity(isDropTargeted || (hovering && isEnabled) ? 0.19 : 0.10)))
        .overlay(shape.strokeBorder(IslandInk.color.opacity(isDropTargeted ? 0.30 : 0.10), lineWidth: 0.7)
            .allowsHitTesting(false))
        .contentShape(shape)
        .background(CaseHoverRegion(active: $hovering))
    }

    /// The press and focus fills span the card without extending the toggle's
    /// hit target underneath any of the action buttons.
    private struct CardPressStyle: ButtonStyle {
        let trailing: CGFloat
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.background {
                CaseAccessInteractionOverlay(hovering: false, pressed: configuration.isPressed,
                                             focused: focused, enabled: enabled,
                                             cornerRadius: IslandCaseVaultStyle.rowCornerRadius)
                    .padding(.trailing, -trailing)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Inline confirm under a project header; deleting removes its keys too.
struct IslandCaseProjectDeleteConfirmation: View {
    let name: String
    let keyCount: Int
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(IslandCaseProjectRow.deleteConfirmation(name: name, keyCount: keyCount))
                .font(.system(size: IslandCaseVaultStyle.nameFontSize, weight: .medium))
                .foregroundStyle(.white.opacity(0.86))
                .lineLimit(2)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button(action: onCancel) {
                    pill(.no, fill: .white.opacity(0.13))
                }
                .buttonStyle(CaseAccessButtonStyle(cornerRadius: 13))
                .accessibilityLabel("Cancel project deletion")
                .accessibilityHint("Option N")
                .accessibilityIdentifier("case.project.delete.cancel")

                Button(action: onConfirm) {
                    pill(.yes, fill: .red.opacity(0.68))
                }
                .buttonStyle(CaseAccessButtonStyle(cornerRadius: 13))
                .accessibilityLabel("Delete project \(name)")
                .accessibilityHint("Option Y")
                .accessibilityIdentifier("case.project.delete.confirm")
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: IslandCaseVaultStyle.rowCornerRadius, style: .continuous)
            .fill(Color.red.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: IslandCaseVaultStyle.rowCornerRadius, style: .continuous)
            .stroke(Color.red.opacity(0.30), lineWidth: 0.7))
    }

    private func pill(_ key: CaseApprovalKey, fill: Color) -> some View {
        HotkeyHintView(contents: key.contents, style: .keycaps, size: .compact)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
    }
}

/// A new question always gets its own identity, even for the same project.
/// A delayed click cannot confirm a replacement question or different count.
struct CaseProjectDeletion: Identifiable, Equatable {
    let id = UUID()
    let projectID: UUID
    let name: String
    let count: Int

    init(_ project: CaseProjectSection) {
        projectID = project.id
        name = project.name
        count = project.keyCount
    }

    func matches(_ project: CaseProjectSection) -> Bool {
        project.id == projectID && project.name == name && project.keyCount == count
    }
}

/// Shortcuts live only in the window showing this question. A global hotkey
/// here would compete with active Agent and Case approval prompts.
struct CaseProjectDeleteKeys: NSViewRepresentable {
    let handle: (CaseApprovalKey) -> Bool

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.handle = handle }
    static func dismantleNSView(_ view: Target, coordinator: ()) { view.stop() }

    final class Target: NSView {
        var handle: ((CaseApprovalKey) -> Bool)?
        private var monitor: Any?
        private var presentedAt = ProcessInfo.processInfo.systemUptime

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            presentedAt = ProcessInfo.processInfo.systemUptime
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, window.isKeyWindow, window.alphaValue > 0,
                      self.route(event, in: window) else { return event }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        func route(_ event: NSEvent, in focusedWindow: NSWindow) -> Bool {
            guard monitor != nil, event.type == .keyDown, !event.isARepeat, event.timestamp >= presentedAt,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .option,
                  let key = CaseApprovalKeyFilter.key(forKeyCode: Int64(event.keyCode)),
                  key == .yes || key == .no,
                  window === focusedWindow, event.window === focusedWindow, focusedWindow.isVisible,
                  focusedWindow.attachedSheet == nil, NSApp.modalWindow == nil,
                  !isHiddenOrHasHiddenAncestor, !bounds.isEmpty,
                  visibleRect.insetBy(dx: -0.5, dy: -0.5).contains(bounds) else { return false }
            return handle?(key) ?? false
        }
    }
}
