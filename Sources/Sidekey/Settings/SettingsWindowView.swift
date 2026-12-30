import AppKit
import Combine
import SwiftUI

/// Settings shell: one predictable home for every user-facing preference.
@MainActor
struct SettingsWindowView: View {
    @ObservedObject var permissionsViewModel: PermissionsSettingsViewModel
    @ObservedObject var apiAndModelsViewModel: APIAndModelsViewModel
    @ObservedObject var selection: SettingsWindowSelection
    let toolboxDeps: ToolboxDeps
    let agentEnabled: () -> Bool
    let onAgentToggle: (Bool) -> Void
    // Other-tab deps. Capability seeds are live getters (not static Bools) so a
    // tab revisit re-reads the current value — see SettingsOtherView.onAppear.
    let otherVolumeDuckConfig: VolumeDuckConfig
    let otherMeetingsEnabled: () -> Bool
    let otherGoogleEnabled: () -> Bool
    let otherOnMeetingsToggle: (Bool) -> Void
    let otherOnGoogleToggle: (Bool) -> Void
    let privacyPreferences: PrivacyPreferences
    /// Applies the screenshot-protection toggle to the live island panel.
    let screenshotProtectionChanged: (Bool) -> Void
    /// What the Features screens read besides the view models; tests and
    /// previews replace it to show a Mac in another state.
    let featuresEnvironment: FeaturesEnvironment?
    /// Integrations' Coding tools; tests pass fixed answers.
    let codingTools: CodingToolsAccess?
    /// Owned here (not by `SettingsOtherView`) so the picker's options list
    /// survives tab switches — the detail pane recreates the tab views.
    @StateObject private var displayPickerViewModel = DisplayPickerViewModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedSidebarControl: String?
    @FocusState private var finding: Bool

    /// The `otherVolumeDuckConfig` parameter is optional so callers without a
    /// pre-built config can pass `nil` and let `SettingsOtherView` construct its
    /// own (that init is also `@MainActor`-gated and builds fine at call time).
    init(
        permissionsViewModel: PermissionsSettingsViewModel,
        apiAndModelsViewModel: APIAndModelsViewModel,
        selection: SettingsWindowSelection,
        toolboxDeps: ToolboxDeps = ToolboxDeps(),
        agentEnabled: @escaping () -> Bool = { false },
        onAgentToggle: @escaping (Bool) -> Void = { _ in },
        otherVolumeDuckConfig: VolumeDuckConfig? = nil,
        otherMeetingsEnabled: @escaping () -> Bool = { false },
        otherGoogleEnabled: @escaping () -> Bool = { false },
        otherOnMeetingsToggle: @escaping (Bool) -> Void = { _ in },
        otherOnGoogleToggle: @escaping (Bool) -> Void = { _ in },
        privacyPreferences: PrivacyPreferences? = nil,
        screenshotProtectionChanged: @escaping (Bool) -> Void = { _ in },
        featuresEnvironment: FeaturesEnvironment? = nil,
        codingTools: CodingToolsAccess? = nil
    ) {
        self.permissionsViewModel = permissionsViewModel
        self.apiAndModelsViewModel = apiAndModelsViewModel
        self.selection = selection
        self.toolboxDeps = toolboxDeps
        self.agentEnabled = agentEnabled
        self.onAgentToggle = onAgentToggle
        self.otherVolumeDuckConfig = otherVolumeDuckConfig ?? VolumeDuckConfig()
        self.otherMeetingsEnabled = otherMeetingsEnabled
        self.otherGoogleEnabled = otherGoogleEnabled
        self.otherOnMeetingsToggle = otherOnMeetingsToggle
        self.otherOnGoogleToggle = otherOnGoogleToggle
        self.privacyPreferences = privacyPreferences ?? .shared
        self.screenshotProtectionChanged = screenshotProtectionChanged
        self.featuresEnvironment = featuresEnvironment
        self.codingTools = codingTools
    }

    /// The live environment: this window's own switches and Drop mode.
    private var liveFeaturesEnvironment: FeaturesEnvironment {
        var environment = FeaturesEnvironment(
            dropMode: toolboxDeps.currentDropMode,
            // The island owns the mode switch; Settings asks it to flip.
            setDropMode: { [toolboxDeps] mode in
                if toolboxDeps.currentDropMode() != mode { _ = toolboxDeps.toggleDropMode() }
            },
            language: toolboxDeps.currentLanguage,
            setLanguage: toolboxDeps.setLanguage,
            targetLanguage: toolboxDeps.currentTargetLanguage,
            setTargetLanguage: toolboxDeps.setTargetLanguage,
            volumeDuck: otherVolumeDuckConfig,
            openHoverPanel: toolboxDeps.openHoverPanel,
            openTranslation: { [toolboxDeps] mode in toolboxDeps.translationController()?.show(mode) },
            agentOn: { AgentOtherSection.isOn(enabled: agentEnabled(),
                                              activeProvider: AgentProviderStore.shared.activeProvider) },
            meetingsOn: otherMeetingsEnabled,
            googleOn: otherGoogleEnabled,
            switchOn: { LayoutSwitchController.shared.isEnabled },
            setAgent: { [onAgentToggle] on in
                AgentOtherSection.turn(on, store: .shared, onAgentToggle: onAgentToggle)?.message
            },
            setMeetings: otherOnMeetingsToggle,
            setGoogle: otherOnGoogleToggle,
            setSwitch: { LayoutSwitchController.shared.setEnabled($0) },
            openScreenshot: toolboxDeps.openScreenshot
        )
        environment.capturePrivacy = privacyPreferences
        environment.applyCapturePrivacy = screenshotProtectionChanged
        environment.translationModels = { [toolboxDeps] in
            guard let owner = toolboxDeps.translationController() else { return nil }
            return TranslationSettingsModels(text: owner.text, subtitles: owner.subtitles)
        }
        return environment
    }

    var body: some View {
        SidekeyAuroraWindow(title: AppBuildIdentity.current.settingsTitle, followsSystemAppearance: true) {
            settingsShell
        }
        .frame(minWidth: 960, minHeight: 560)
    }

    #if DEBUG
    /// How many times the shell was evaluated; tests read it to prove Lil
    /// Bro's steps leave the rest of the window alone.
    nonisolated(unsafe) static var shellEvaluations = 0
    #endif

    private var settingsShell: some View {
        #if DEBUG
        Self.shellEvaluations += 1
        #endif
        return HStack(spacing: 0) {
            sidebar

            Rectangle()
                .fill(MacSettingsTheme.sep)
                .frame(width: 1)

            VStack(spacing: 0) {
                if let back = selection.backLink {
                    SettingsBackBar(title: back.title, action: { selection.goBack() })
                }
                detailPane
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSearchField(query: $selection.query, focused: $finding) {
                if let destination = SettingsPage.results(selection.query).first {
                    selection.visit(destination)
                    finding = false
                }
            }
            .padding(.top, 17)
            .padding(.horizontal, 12)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: SettingsSidebarStyle.rowSpacing) {
                    if selection.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ForEach(SettingsWindowTab.sidebarCases) { tab in
                            if tab == .apiAndModels { Divider().padding(.vertical, 9).padding(.horizontal, 9) }
                            sidebarTabButton(tab)
                        }
                    } else {
                        SettingsSearchResults(query: selection.query) { destination in
                            selection.visit(destination)
                            finding = false
                        }
                    }
                }
                .padding(.horizontal, SettingsSidebarStyle.horizontalPadding)
                .padding(.vertical, SettingsSidebarStyle.verticalPadding)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            // Pinned project footer and Quit row stay visible even when the settings
            // tab list grows beyond the available window height.
            Rectangle()
                .fill(MacSettingsTheme.sep)
                .frame(height: 1)
                .padding(.horizontal, SettingsSidebarStyle.horizontalPadding)

            VStack(alignment: .leading, spacing: 4) {
                SettingsProjectFooter(identity: .current, updateController: AppState.shared.updateController,
                                      whatsNew: .shared)
                quitRow
            }
                .padding(.horizontal, SettingsSidebarStyle.horizontalPadding)
                .padding(.vertical, 10)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: SettingsSidebarStyle.width, alignment: .topLeading)
        .background(MacSettingsTheme.bgSidebar)
    }

    @ViewBuilder
    private func sidebarTabButton(_ tab: SettingsWindowTab) -> some View {
        let isHighlighted: Bool = {
            if case .tab(let t) = selection.highlightedTarget, t.sidebarHome == tab { return true }
            return false
        }()
        let isSelected = selection.selectedTab.sidebarHome == tab
        let showSelection = isSelected && !isHighlighted

        Button {
            finding = false
            selection.select(tab)
        } label: {
            HStack(spacing: 0) {
                SettingsIconView(icon: tab.sidebarIcon, size: SettingsSidebarStyle.iconSize,
                                 fallback: tab.fallbackSystemImageName, renderingMode: .template)
                    .foregroundStyle(showSelection ? MacSettingsTheme.sidebarSelectionText : MacSettingsTheme.text2)
                    .padding(.trailing, SettingsSidebarStyle.iconSpacing)
                Text(tab.title)
                    .font(.system(size: SettingsSidebarStyle.labelFontSize, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(SettingsSidebarStyle.labelMinimumScaleFactor)
                    .layoutPriority(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(showSelection ? MacSettingsTheme.sidebarSelectionText : MacSettingsTheme.text)
            .padding(.horizontal, SettingsSidebarStyle.buttonHorizontalPadding)
            .frame(height: SettingsSidebarStyle.rowHeight)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHighlighted ? MacSettingsTheme.selection : Color.clear)
            )
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isHighlighted)
        }
        .buttonStyle(SettingsSidebarButtonStyle(isSelected: showSelection,
                                                focused: focusedSidebarControl == tab.id))
        .focused($focusedSidebarControl, equals: tab.id)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(tab.title)
    }

    private var quitRow: some View {
        let isHighlighted: Bool = {
            if case .quitRow = selection.highlightedTarget { return true }
            return false
        }()

        return Button {
            NSApp.terminate(nil)
        } label: {
            HStack(spacing: 0) {
                Text(AppBuildIdentity.current.quitActionTitle)
                    .font(.system(size: SettingsSidebarStyle.labelFontSize, weight: .medium))
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(MacSettingsTheme.red)
            .padding(.horizontal, SettingsSidebarStyle.buttonHorizontalPadding)
            .frame(height: SettingsSidebarStyle.rowHeight)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHighlighted ? Color.red.opacity(0.25) : Color.clear)
            )
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isHighlighted)
        }
        .buttonStyle(SettingsSidebarButtonStyle(focused: focusedSidebarControl == "quit"))
        .focused($focusedSidebarControl, equals: "quit")
        .accessibilityLabel(AppBuildIdentity.current.quitActionTitle)
    }

    @ViewBuilder
    private var detailPane: some View {
        switch selection.selectedTab {
        case .features, .agentMode, .notifications, .toolbox:
            SettingsFeaturesView(
                selection: selection,
                models: apiAndModelsViewModel,
                permissions: permissionsViewModel,
                environment: featuresEnvironment ?? liveFeaturesEnvironment
            )
        case .apiAndModels:
            APIAndModelsView(viewModel: apiAndModelsViewModel, focusedFeature: $selection.focusedFeature,
                             initialSection: selection.requestedAPISection ?? .models)
                .id(selection.modelRequest)
                .onAppear { selection.requestedAPISection = nil }
        case .hotkeys:
            HotkeysSettingsView(preferences: featuresEnvironment?.hotkeys, typing: featuresEnvironment?.layoutSwitch)
        case .permissions:
            SettingsPermissionsView(viewModel: permissionsViewModel)
        case .notes:
            HStack(spacing: 0) {
                if let notesController = selection.notesController {
                    MeetingsContentControllerView(controller: notesController)
                } else {
                    SettingsNotesUnavailableView()
                }
            }
        case .other:
            SettingsOtherView(
                displayPicker: displayPickerViewModel,
                privacyPreferences: privacyPreferences,
                hoverStore: featuresEnvironment?.hoverStore,
                openEdge: { selection.follow(.feature(.hover)) },
                screenshotProtectionChanged: screenshotProtectionChanged,
                open: { selection.follow(.tab($0)) }
            )
        case .integrations:
            SettingsIntegrationsView(selection: selection, environment: featuresEnvironment,
                                     codingTools: codingTools, backup: featuresEnvironment?.backup)
        case .backup:
            SettingsBackupView(model: featuresEnvironment?.backup ?? .shared,
                               openIntegrations: { selection.follow(.integration(.backup)) })
        }
    }
}

/// Sidebar rows retain full-area hover, press and keyboard-focus feedback.
struct SettingsSidebarButtonStyle: ButtonStyle {
    var isSelected = false
    var focused = false

    func makeBody(configuration: Configuration) -> some View {
        Content(configuration: configuration, isSelected: isSelected, focused: focused)
    }

    private struct Content: View {
        let configuration: ButtonStyleConfiguration
        let isSelected: Bool
        let focused: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .background {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSelected ? MacSettingsTheme.accent.opacity(configuration.isPressed ? 0.10 : 0.05)
                              : (configuration.isPressed ? MacSettingsTheme.selection : MacSettingsTheme.hover.opacity(0.85)))
                        .opacity(isEnabled && (hovered || configuration.isPressed) ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
                        .allowsHitTesting(false)
                }
                .background(isSelected ? MacSettingsTheme.sidebarSelection : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(MacSettingsTheme.accent, lineWidth: 2)
                        .opacity(isEnabled && focused ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { hovered = isEnabled && $0 }
                .onChange(of: isEnabled) { _, enabled in if !enabled { hovered = false } }
                .onDisappear { hovered = false }
        }
    }
}

@MainActor
private struct MeetingsContentControllerView: NSViewControllerRepresentable {
    let controller: MeetingsContentController

    func makeNSViewController(context _: Context) -> MeetingsContentController {
        controller
    }

    func updateNSViewController(
        _ nsViewController: MeetingsContentController,
        context _: Context
    ) {
        _ = nsViewController
    }
}

@MainActor
private struct SettingsNotesUnavailableView: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "note.text")
                .font(.system(size: 24, weight: .regular))
                .foregroundStyle(MacSettingsTheme.text2)
            Text("Notes are not available")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(MacSettingsTheme.text)
            Text("Meeting notes will appear here after the meetings store is ready.")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(MacSettingsTheme.text2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
final class SettingsWindowSelection: ObservableObject {
    @Published var selectedTab: SettingsWindowTab
    @Published var query = ""
    @Published var detail: SettingsPage?
    @Published var modelRequest = 0
    private var history: [SettingsPage] = []

    /// Switching groups keeps the original Back destination. A fresh sidebar
    /// selection or URL goes to the first available group.
    var integrationSection: IntegrationSection {
        get {
            if case .integration(let section) = detail, IntegrationSection.available.contains(section) {
                return section
            }
            return IntegrationSection.defaultSection
        }
        set { detail = .integration(newValue) }
    }

    var page: SettingsPage {
        if selectedTab == .integrations { return .integration(integrationSection) }
        if selectedTab != .features { return .tab(selectedTab) }
        return detail ?? shownFeature.map(SettingsPage.feature) ?? .tab(.features)
    }

    func visit(_ destination: SettingsPage) {
        switch destination {
        case .help: openURL(BuildConfig.helpCenterURL)
        case .tab(let tab): select(tab)
        case .models(let section):
            select(.apiAndModels)
            requestedAPISection = section
            modelRequest += 1
        case .feature(let feature): open(feature)
        case .integration(let section):
            select(.integrations)
            integrationSection = section
        default:
            select(.features)
            shownFeature = destination.feature
            detail = destination
        }
    }

    /// Only deliberate drill-downs push history. Explicit sidebar and URL
    /// navigation never inherits a different page's parent or search string.
    func follow(_ destination: SettingsPage) {
        // External Help leaves the current page, search and Back path untouched.
        if destination == .help { visit(destination); return }
        let from = page
        guard from != destination else { return }
        let path = history
        visit(destination)
        history = path + [from]
    }

    var parentTitle: String { history.last?.title ?? "Overview" }

    func returnToParent() {
        let target = history.popLast() ?? .tab(.features)
        let remaining = history
        visit(target)
        history = remaining
    }

    @Published var notesController: MeetingsContentController?
    @Published private var notesAtOverview = true
    /// The requested model row. Its screen clears the request after scrolling.
    @Published var focusedFeature: AIFeature?
    /// The tool to reveal in Hover when a link has no separate feature screen.
    @Published var focusedTool: HoverTool?
    /// The feature whose own screen Features shows; nil is the list.
    @Published var shownFeature: AppFeature?
    /// The part of Keys & models to open on next (API keys from a feature's
    /// screen); Keys & models takes it once and clears it.
    @Published var requestedAPISection: APIAndModelsSection?
    /// Non-nil for ~1s while a Toolbox navigate-tool click highlights a
    /// sidebar row or the Quit row. Cleared automatically by `setHighlight`.
    @Published private(set) var highlightedTarget: HoverNavigationTarget?
    var notesControllerProvider: (() -> MeetingsContentController?)?
    private var previousNonNotesTab: SettingsWindowTab
    private var highlightTask: Task<Void, Never>?

    private let openURL: (URL) -> Void

    init(selectedTab: SettingsWindowTab = .features,
         openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.openURL = openURL
        let resolvedTab = selectedTab.resolved
        let availableTab = resolvedTab.isAvailable ? resolvedTab : SettingsWindowTab.defaultAvailable
        self.selectedTab = availableTab
        if let feature = selectedTab.featureScreen { shownFeature = feature }
        previousNonNotesTab = availableTab == .notes ? SettingsWindowTab.defaultAvailable : availableTab
        $notesController
            .map { $0?.atOverviewPublisher ?? Just(true).eraseToAnyPublisher() }
            .switchToLatest()
            .assign(to: &$notesAtOverview)
    }

    func select(_ tab: SettingsWindowTab) {
        query = ""
        history.removeAll()
        detail = nil
        focusedFeature = nil
        requestedAPISection = nil
        let resolvedTab = tab.resolved
        let availableTab = resolvedTab.isAvailable ? resolvedTab : SettingsWindowTab.defaultAvailable
        if availableTab == .notes {
            // The Notes entry always lands on the meeting
            // list, even if the controller was left mid-editor.
            ensureNotesController()?.showListScreen()
        } else {
            previousNonNotesTab = availableTab
        }
        // The sidebar opens the list. A former tab opens its own feature.
        focusedTool = nil
        if availableTab == .features { shownFeature = tab.featureScreen }
        selectedTab = availableTab
    }

    /// Opens a feature from the Features list: its own screen when it has one,
    /// otherwise the place its settings are shown today.
    // WHY: .project-docs/decisions/2026-11-24-settings-around-features.md
    func open(_ feature: AppFeature) {
        switch FeatureCatalog.info(for: feature).place {
        case .screen:
            select(.features)
            shownFeature = feature
        case .tab(let tab):
            setHighlight(.tab(tab))
        case .tool(let tool):
            focus(tool)
        }
    }

    /// Where a tab outside the sidebar leads back to: the screen it was
    /// opened from (Meeting Notes for the notes) or General.
    // WHY: .project-docs/decisions/2026-11-24-settings-around-features.md
    var backLink: (title: String, tab: SettingsWindowTab, feature: AppFeature?)? {
        if selectedTab != .features, selectedTab != .notes, let from = history.last {
            return (from.title, .features, from.feature)
        }
        switch selectedTab {
        case .notes: return notesAtOverview ? ("Meeting Notes", .features, .meetings) : nil
        case .backup: return ("General", .other, nil)
        case .integrations: return nil
        case .features, .apiAndModels, .hotkeys, .permissions, .other, .agentMode, .notifications, .toolbox: return nil
        }
    }

    func goBack() {
        if !history.isEmpty { returnToParent(); return }
        guard let back = backLink else { return }
        if let feature = back.feature { open(feature) } else { select(back.tab) }
    }

    /// Agent owns its text model. The speech and shared text choices stay in Keys & models.
    func focus(_ feature: AIFeature) {
        select(feature == .agent ? .agentMode : .apiAndModels)
        focusedFeature = feature
    }

    /// Opens Keys & models on API keys, where a key is added or replaced:
    /// "Add a key" and "Fix the key" on a feature's screen.
    // WHY: .project-docs/decisions/2026-11-24-settings-around-features.md
    func showAPIKeys() {
        if selectedTab == .features && shownFeature != nil {
            follow(.models(.keys))
        } else {
            visit(.models(.keys))
        }
    }

    /// A link shows a tool's settings and never invokes its action.
    func focus(_ tool: HoverTool) {
        select(.features)
        if tool == .subtitles || tool == .outputLang || tool == .vocab || tool == .filler {
            if let destination = SettingsPage.destination(for: tool) { visit(destination) }
        } else if let feature = HoverFeatureView.feature(for: tool) {
            shownFeature = feature
        } else {
            shownFeature = .hover
            detail = .edgeShortcuts
            focusedTool = tool
        }
    }

    func leaveNotes() {
        selectedTab = previousNonNotesTab
    }

    @discardableResult
    func ensureNotesController() -> MeetingsContentController? {
        if notesController == nil {
            notesController = notesControllerProvider?()
        }
        return notesController
    }

    /// Highlight `target` for ~1 second, then clear. When `target` is
    /// `.tab(t)`, also selects that tab. When `.quitRow`, doesn't change
    /// the selected tab.
    func setHighlight(_ target: HoverNavigationTarget) {
        if case .tab(let tab) = target {
            select(tab)
        }
        highlightTask?.cancel()
        highlightedTarget = target
        highlightTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            highlightedTarget = nil
        }
    }
}

enum SettingsSidebarStyle {
    static let width: CGFloat = 220
    static let horizontalPadding: CGFloat = 10
    static let verticalPadding: CGFloat = 18
    static let buttonHorizontalPadding: CGFloat = 10
    static let rowHeight: CGFloat = 36
    static let rowSpacing: CGFloat = 3
    static let iconSize: CGFloat = 18
    static let iconSpacing: CGFloat = 9
    static let labelFontSize: CGFloat = 13
    static let labelMinimumScaleFactor: CGFloat = 0.88

    static var labelAvailableWidth: CGFloat {
        width
            - horizontalPadding * 2
            - buttonHorizontalPadding * 2
            - iconSize - iconSpacing
    }
}

/// A tab outside the sidebar has its own parent in Settings.
struct SettingsBackBar: View {
    let title: String
    let action: () -> Void

    var body: some View {
        SettingsBackButton(title: title, action: action)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, SettingsBackButton.leadingInset)
            .padding(.top, SettingsBackButton.topInset)
    }
}
