import SwiftUI

/// Custom documents open at their own size. Native readings remain available
/// for a quick glance in the island, with the same window available on demand.
@MainActor
struct MonitorHoverPanel: View {
    @Environment(\.islandEdgeStyle) private var edge
    @StateObject private var store: MonitorStore
    @State private var selectedID: String?
    @State private var refreshTask: Task<Void, Never>?
    @State private var deleting = false
    @StateObject private var confirmation = MonitorDeletionConfirmation()
    let onBack: () -> Void

    init(store: MonitorStore? = nil, onBack: @escaping () -> Void) {
        self._store = StateObject(wrappedValue: store ?? MonitorStore())
        self.onBack = onBack
    }

    /// Where the panel goes after a delete: an open board that is gone
    /// returns to the picker; any other selection stays.
    static func selection(afterDeleting deletedID: String, outcome: MonitorDashboardDeletion.Outcome,
                          selectedID: String?) -> String? {
        outcome.removesDashboard && selectedID == deletedID ? nil : selectedID
    }

    /// WHY: .project-docs/decisions/2026-11-21-monitor-dashboard-delete.md
    private func delete(id: String, title: String) {
        guard !deleting else { return }
        deleting = true
        Task { @MainActor in
            let outcome = await MonitorDashboardDeletion(store: store, prompts: confirmation.prompts)
                .delete(id: id, title: title)
            selectedID = Self.selection(afterDeleting: id, outcome: outcome, selectedID: selectedID)
            deleting = false
        }
    }

    private var selectedDashboard: MonitorDashboard? {
        store.dashboards.first { $0.id == selectedID }
    }

    private var title: String {
        if selectedID == MonitorStore.serverStatusID, store.serverStatusListed { return "Server status" }
        return selectedDashboard?.title ?? "Dash"
    }

    var body: some View {
        VStack(spacing: 10) {
            // Equal side slots center the title without overlapping navigation.
            HStack(spacing: 8) {
                IslandHoverBackButton(destination: "monitor:\(selectedID ?? "picker")",
                    accessibilityLabel: selectedID == nil ? nil : "Back to dashboards") {
                    if selectedID == nil { onBack() }
                    else { selectedID = nil }
                }
                .frame(width: edge ? 32 : 88, alignment: .leading)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: edge ? .leading : .center)
                HStack(spacing: 4) {
                    if let selectedID {
                        headerButton("arrow.up.left.and.arrow.down.right", "Open Dash in a window") {
                            MonitorWindowController.shared.show(id: selectedID)
                        }
                        headerButton("arrow.clockwise", "Refresh dashboard") {
                            refreshTask?.cancel()
                            refreshTask = Task {
                                await store.reloadFiles()
                                guard !Task.isCancelled else { return }
                                store.requestRefresh()
                            }
                        }
                    }
                }
                .frame(width: edge ? (selectedID == nil ? 0 : 52) : 88, alignment: .trailing)
            }
            .frame(height: 26)
            .padding(.horizontal, edge ? 2 : 0)

            Rectangle().fill(IslandInk.color.opacity(0.12)).frame(height: 1)

            if let error = store.dashboardError {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Group {
                if selectedID == nil {
                    dashboardPicker
                } else if selectedID == MonitorStore.serverStatusID, store.serverStatusListed {
                    MonitorServersView(store: store, allowsOpeningFolder: false, showsHeader: false,
                                       compactPresentation: true)
                } else if let dashboard = selectedDashboard {
                    if dashboard.html != nil {
                        // A collector may replace an open native board with a document.
                        MonitorDashboardRowButton(title: "Open Dash", action: { MonitorWindowController.shared.show(id: dashboard.id) }) {
                            Label("Open Dash", systemImage: "arrow.up.right.square").padding(10)
                        }
                    } else {
                        MonitorCustomDashboardView(dashboard: dashboard, showsTitle: false,
                                                   compactPresentation: true)
                    }
                } else {
                    Text("This dashboard is no longer available. Choose another dashboard.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { confirmationOverlay }
        .task { store.start() }
        .onDisappear {
            refreshTask?.cancel()
            confirmation.answer(delete: false)
            confirmation.dismissFailure()
            store.stop()
        }
    }

    private func headerButton(_ image: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandActionButtonStyle(radius: 7))
        .accessibilityLabel(label)
        .help(label)
    }

    /// The delete question, or a failed delete, over the whole panel so
    /// nothing else can be clicked until it is answered.
    @ViewBuilder private var confirmationOverlay: some View {
        if let request = confirmation.request {
            MonitorConfirmationCard(
                message: MonitorDeletionConfirmation.question(title: request.title),
                cancelTitle: "Cancel", confirmTitle: "Delete",
                onCancel: { confirmation.answer(delete: false) },
                onConfirm: { confirmation.answer(delete: true) })
        } else if confirmation.failed {
            MonitorConfirmationCard(
                message: MonitorDeletionConfirmation.failureText,
                cancelTitle: "OK", confirmTitle: nil,
                onCancel: { confirmation.dismissFailure() }, onConfirm: {})
        }
    }

    /// The scroller sits in the panel's right margin, beside the cards
    /// instead of over their edge.
    static let scrollerGutter: CGFloat = 10

    /// Nothing to choose: no custom board and no servers set up.
    static let emptyTitle = "No dashboards yet"
    static let emptyText = "Ask your coding agent to create a dashboard for your metrics."

    static func pickerIsEmpty(serverStatusListed: Bool, dashboardCount: Int) -> Bool {
        !serverStatusListed && dashboardCount == 0
    }

    @ViewBuilder private var dashboardPicker: some View {
        if Self.pickerIsEmpty(serverStatusListed: store.serverStatusListed,
                              dashboardCount: store.dashboards.count) {
            VStack(spacing: 6) {
                Image(systemName: "rectangle.3.group")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(Self.emptyTitle).font(.system(size: 12, weight: .semibold))
                Text(Self.emptyText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    // No fixedSize: it would give the panel a minimum height
                    // its host has to grow to.
                    .lineLimit(4)
            }
            .padding(.horizontal, 12)
            .edgeContentHeight(.monitor, adding: store.dashboardError == nil ? 91 : 128)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            dashboardList
        }
    }

    private var dashboardList: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 8) {
                // Every board, Server status included, has the same row and ×.
                // Server status is listed only once servers.json names a server.
                // WHY: .project-docs/decisions/2026-11-23-monitor-server-status-optional.md
                if store.serverStatusListed {
                    dashboardRow(id: MonitorStore.serverStatusID, title: "Server status",
                                 image: "server.rack", subtitle: "CPU, memory and GPU readings",
                                 onDelete: { delete(id: MonitorStore.serverStatusID, title: "Server status") })
                }
                ForEach(store.dashboards) { dashboard in
                    dashboardRow(id: dashboard.id, title: dashboard.title,
                                 image: dashboard.systemImage, subtitle: dashboard.subtitle,
                                 document: dashboard.html != nil, accent: dashboard.accentHex,
                                 onDelete: { delete(id: dashboard.id, title: dashboard.title) })
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.trailing, Self.scrollerGutter)
            .edgeContentHeight(.monitor, adding: store.dashboardError == nil ? 67 : 108)
        }
        .padding(.trailing, -Self.scrollerGutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// A whole row opens its board; custom boards carry a separate × that
    /// asks before deleting. No context menu: the island has no right-click
    /// interactions. WHY: .project-docs/decisions/2026-11-21-monitor-dashboard-delete.md
    private func dashboardRow(id: String, title: String, image: String, subtitle: String,
                              document: Bool = false, accent: String? = nil,
                              onDelete: @escaping () -> Void) -> some View {
        MonitorDashboardRowButton(title: title, action: {
            if document { MonitorWindowController.shared.show(id: id) }
            else { selectedID = id }
        }) {
            HStack(spacing: 8) {
                Image(systemName: image)
                    .font(.system(size: 16, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 30, height: 30)
                    .background((accent.map { Color(hexCSS: $0) } ?? IslandInk.color)
                        .opacity(accent == nil ? 0.08 : 0.28), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if document {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(10)
            // Room for the × so long titles never run under it.
            .padding(.trailing, MonitorDashboardDeleteButton.size)
        }
        .overlay(alignment: .trailing) {
            MonitorDashboardDeleteButton(title: title, action: onDelete)
                .disabled(deleting)
                .padding(.trailing, 6)
        }
    }
}

/// How the picker's controls look in each state. Pure, so tests pin every
/// state: hover, press and focus only show while the control is enabled, so
/// a × disabled under the pointer looks like a disabled ×, not a hovered one.
struct MonitorPickerControlAppearance: Equatable {
    var fill: Double
    var symbol: Double

    static func deleteCross(hovered: Bool, pressed: Bool, focused: Bool, enabled: Bool) -> Self {
        guard enabled else { return Self(fill: 0, symbol: 0.25) }
        let fill = pressed ? 0.2 : hovered ? 0.12 : 0
        return Self(fill: fill + (focused ? 0.16 : 0),
                    symbol: pressed || hovered || focused ? 0.95 : 0.5)
    }

    static func confirmButton(hovered: Bool, pressed: Bool, focused: Bool, enabled: Bool) -> Self {
        guard enabled else { return Self(fill: 0.06, symbol: 0.4) }
        let fill = pressed ? 0.26 : hovered ? 0.19 : 0.12
        return Self(fill: fill + (focused ? 0.10 : 0),
                    symbol: 1)
    }

    static func row(hovered: Bool, pressed: Bool, focused: Bool, enabled: Bool) -> Self {
        guard enabled else { return Self(fill: 0.03, symbol: 0.42) }
        let fill = pressed ? 0.14 : hovered ? 0.09 : 0.05
        return Self(fill: fill + (focused ? 0.12 : 0),
                    symbol: 1)
    }
}

/// A dashboard row: the whole card opens the board and shows hover, press and
/// keyboard focus itself, since it has no chevron.
struct MonitorDashboardRowButton<Label: View>: View {
    let title: String
    /// Starts as if the pointer were over it; offscreen render tests only.
    var initiallyHovered = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action, label: label)
            .buttonStyle(MonitorDashboardRowStyle(focused: focused, initiallyHovered: initiallyHovered))
            .focused($focused)
            .focusEffectDisabled()
            .accessibilityLabel(title)
    }
}

private struct MonitorDashboardRowStyle: ButtonStyle {
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: Bool

    init(focused: Bool, initiallyHovered: Bool) {
        self.focused = focused
        self._hovered = State(initialValue: initiallyHovered)
    }

    func makeBody(configuration: Configuration) -> some View {
        let look = MonitorPickerControlAppearance.row(hovered: hovered,
            pressed: configuration.isPressed || nativePressed, focused: focused, enabled: enabled)
        let shape = RoundedRectangle(cornerRadius: 12)
        return configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(look.symbol)
            .background(IslandInk.color.opacity(look.fill), in: shape)
            .overlay(shape.strokeBorder(IslandInk.color.opacity(0.14), lineWidth: 0.7))
            .contentShape(shape)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: look)
    }
}

/// The × on a custom dashboard row.
struct MonitorDashboardDeleteButton: View {
    static let size: CGFloat = 24

    let title: String
    /// Starts as if the pointer were over it; offscreen render tests only.
    var initiallyHovered = false
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: Self.size, height: Self.size)
        }
        .buttonStyle(MonitorDashboardDeleteStyle(focused: focused, initiallyHovered: initiallyHovered))
        .focused($focused)
        .focusEffectDisabled()
        .help("Delete dashboard")
        .accessibilityLabel("Delete \(title)")
    }
}

private struct MonitorDashboardDeleteStyle: ButtonStyle {
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: Bool

    init(focused: Bool, initiallyHovered: Bool) {
        self.focused = focused
        self._hovered = State(initialValue: initiallyHovered)
    }

    func makeBody(configuration: Configuration) -> some View {
        let look = MonitorPickerControlAppearance.deleteCross(hovered: hovered,
            pressed: configuration.isPressed || nativePressed, focused: focused, enabled: enabled)
        return configuration.label
            .foregroundStyle(IslandInk.color.opacity(look.symbol))
            .background(Circle().fill(IslandInk.color.opacity(look.fill)))
            .contentShape(Circle())
            // The pointer is still tracked while disabled; the look ignores it.
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: look)
    }
}

/// A question in the Monitor panel: Cancel first (Escape), Delete red and
/// without a key, the meeting and clipboard order.
struct MonitorConfirmationCard: View {
    let message: String
    let cancelTitle: String
    let confirmTitle: String?
    let onCancel: () -> Void
    let onConfirm: () -> Void
    /// In the island, clicks reach the window's first-mouse dispatcher
    /// before SwiftUI: the card registers its buttons there and hides the
    /// targets under it (Back), so only Cancel and Delete answer.
    @Environment(\.islandHoverNavigation) private var navigation

    var body: some View {
        ZStack {
            // Covers the panel so rows and × cannot be clicked meanwhile.
            Rectangle().fill(IslandInk.plate(0.5))
                .contentShape(Rectangle())
                .onTapGesture {}
                .accessibilityHidden(true)
            VStack(spacing: 14) {
                Text(message)
                    .font(.system(size: 13, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    nativeTarget(Button(cancelTitle, action: onCancel)
                        .buttonStyle(MonitorConfirmButtonStyle(destructive: false))
                        .keyboardShortcut(.cancelAction), action: .cancel, perform: onCancel)
                    if let confirmTitle {
                        nativeTarget(Button(confirmTitle, action: onConfirm)
                            .buttonStyle(MonitorConfirmButtonStyle(destructive: true)),
                            action: .confirm, perform: onConfirm)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 260)
            .background(IslandInk.row, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(IslandInk.color.opacity(0.14), lineWidth: 0.7))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .modifier(MonitorModalRegistration(navigation: navigation))
    }

    @ViewBuilder
    private func nativeTarget<B: View>(_ button: B, action: IslandHoverHitTargetID.ModalAction,
                                       perform: @escaping () -> Void) -> some View {
        if let navigation {
            button.islandHoverHitTarget(bridge: navigation.bridge, id: .init(modal: action),
                                        context: navigation.context, action: perform)
        } else {
            button
        }
    }
}

private struct MonitorModalRegistration: ViewModifier {
    let navigation: IslandHoverNavigationContext?

    func body(content: Content) -> some View {
        if let navigation {
            content.islandHoverHitModal(bridge: navigation.bridge)
        } else {
            content
        }
    }
}

private struct MonitorConfirmButtonStyle: ButtonStyle {
    let destructive: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let look = MonitorPickerControlAppearance.confirmButton(hovered: hovered,
            pressed: configuration.isPressed || nativePressed, focused: focused, enabled: enabled)
        let tint = destructive ? Color.red : IslandInk.color
        return configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(destructive ? Color.red.opacity(look.symbol) : IslandInk.color.opacity(look.symbol))
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(tint.opacity(look.fill), in: Capsule())
            .contentShape(Capsule())
            .focused($focused)
            .focusEffectDisabled()
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: look)
    }
}
