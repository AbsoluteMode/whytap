import SwiftUI

/// Settings -> Features -> Drop: what dictation does, its shortcut and Hold
/// or Toggle, a field to try it, what it needs with the action in place, and
/// its options. Everything Drop-related that was spread over Keys & models,
/// Hotkeys, Permissions, Other and the island is reachable from this screen.
// WHY: .project-docs/decisions/2026-11-24-settings-around-features.md
@MainActor
struct DropFeatureView: View {
    let snapshot: FeatureSetupSnapshot
    @ObservedObject var selection: SettingsWindowSelection
    @ObservedObject var models: APIAndModelsViewModel
    @ObservedObject var permissions: PermissionsSettingsViewModel
    /// Observed so the download's progress redraws the screen.
    @ObservedObject private var onDevice: OnDeviceSpeechModelController
    @ObservedObject private var hotkeys: HotkeyPreferences
    @StateObject private var shortcut: FeatureShortcutEditor
    private let environment: FeaturesEnvironment

    @State private var language: AppLanguage?
    @State private var targetLanguage: AppLanguage?
    @State private var volumeDuck = false
    @State private var autoStop = false
    @State private var edit = false

    init(snapshot: FeatureSetupSnapshot, selection: SettingsWindowSelection, models: APIAndModelsViewModel,
         permissions: PermissionsSettingsViewModel, environment: FeaturesEnvironment,
         shortcutEditor: FeatureShortcutEditor? = nil) {
        self.snapshot = snapshot
        self.selection = selection
        self.models = models
        self.permissions = permissions
        self.environment = environment
        self.onDevice = environment.onDevice
        self.hotkeys = environment.hotkeys
        _shortcut = StateObject(wrappedValue: shortcutEditor
            ?? FeatureShortcutEditor(hotkey: .dropVoice, preferences: environment.hotkeys))
        _language = State(initialValue: environment.language())
        _targetLanguage = State(initialValue: environment.targetLanguage())
        _volumeDuck = State(initialValue: environment.volumeDuck.isEnabled)
        _autoStop = State(initialValue: environment.autoStop.isEnabled)
        _edit = State(initialValue: environment.dropEdit.isEnabled)
    }

    private var info: FeatureInfo { FeatureCatalog.info(for: .drop) }
    private var status: FeatureStatus { FeatureCatalog.status(for: .drop, snapshot: snapshot) }
    private var gesture: HotkeyGesture { FeatureHotkey.dropVoice.gesture(in: hotkeys.configuration) }
    private var context: FeatureScreenContext {
        FeatureScreenContext(snapshot: snapshot, selection: selection, models: models,
                             permissions: permissions, environment: environment)
    }

    var body: some View {
        let issues = FeatureNeedsGroup(page: .feature(.drop), context: context)
        FeatureScreenScaffold {
            if selection.detail == .words {
                FeatureScreenHeader(page: .words, selection: selection)
                FeatureEdgeAccess(.words, context: context)
                DictationWordsSettings(environment: environment)
            } else {
                FeatureScreenHeader(page: .feature(.drop), selection: selection,
                                    shortcuts: SettingsOtherView.dropVideoShortcuts(hotkeys.configuration))
                issues
                shortcutGroup
                if status.isReady { tryGroup }
                settingsGroup
                FeatureEdgeAccess(.feature(.drop), context: context)
                MacCard {
                    SettingsLink(title: SettingsPage.words.title, symbol: SettingsPage.words.symbol,
                                 detail: "Adaptive Dictation and saved replacements") {
                        selection.follow(.words)
                    }
                }
                SettingsDisclosure(title: "Edit a dictation", detail: edit ? "On" : nil) { editRow }
                SettingsDisclosure(title: "Recording options") { audioSettings }
                issues.configuredModels
            }
        }
        .onAppear(perform: reload)
        // Output Lang and Input Lang in the island write the same preferences:
        // the open screen shows the value Drop uses now.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            reloadLanguages()
            reloadEdit()
        }
        .onDisappear { shortcut.cancel() }
    }

    private func reload() {
        reloadLanguages()
        volumeDuck = environment.volumeDuck.isEnabled
        autoStop = environment.autoStop.isEnabled
        reloadEdit()
    }

    private func reloadEdit() {
        let enabled = environment.dropEdit.isEnabled
        if enabled != edit { edit = enabled }
    }

    private func reloadLanguages() {
        let spoken = environment.language()
        if spoken != language { language = spoken }
        let written = environment.targetLanguage()
        if written != targetLanguage { targetLanguage = written }
    }

    // MARK: - Shortcut

    private var shortcutGroup: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacCard {
                FeatureShortcutRow(
                    editor: shortcut,
                    detail: FeatureShortcutsGroup.detail(for: .dropVoice, in: hotkeys.configuration))
            }
        }
    }

    // MARK: - Try it

    private var tryGroup: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Try it here")
            MacCard {
                VStack(alignment: .leading, spacing: 8) {
                    OnboardingTryField(placeholder: "Click here, then use the shortcut and say a sentence.",
                                       onDictated: {})
                        .frame(height: 46)
                    HStack(spacing: 6) {
                        Text(gesture == .hold ? "Hold" : "Press")
                        FeatureShortcutKeys(contents: shortcut.contents)
                        Text(gesture == .hold ? "and release to insert text." : "again to finish.")
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(MacSettingsTheme.text2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }

    // MARK: - Settings

    private var settingsGroup: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacCard {
                MacRow(title: "Mode",
                       subtitle: "Fast keeps your words. Smart also fixes slips and punctuation.") {
                    MacSegmented(
                        items: [.init(value: TranscriptionMode.fast, label: "Fast"),
                                .init(value: TranscriptionMode.smart, label: "Smart")],
                        selection: Binding(get: { snapshot.dropMode }, set: { environment.setDropMode($0) })
                    )
                    .frame(width: 132)
                    .accessibilityLabel("Drop mode")
                }
                MacRowSeparator()
                MacRow(title: "Spoken language") {
                    MacPopup(
                        items: [.init(value: "", label: "Detect automatically")]
                            + AppLanguage.all.map { .init(value: $0.code, label: $0.displayName) },
                        selection: Binding(
                            get: { language?.code ?? "" },
                            set: { code in
                                let chosen = AppLanguage.all.first { $0.code == code }
                                language = chosen
                                environment.setLanguage(chosen)
                            })
                    )
                    .accessibilityLabel("Language you speak")
                }
                MacRowSeparator()
                SettingsLink(title: SettingsPage.outputLanguage.title, symbol: SettingsPage.outputLanguage.symbol,
                             detail: snapshot.dropMode == .smart ? (targetLanguage?.displayName ?? Self.writesInOff)
                                : "Switch to Smart to translate dictation.") {
                    selection.follow(.outputLanguage)
                }
            }
        }
    }

    private var audioSettings: some View {
        MacCard {
                MacRow(title: "Lower other audio while speaking",
                       subtitle: "Applies to built-in speakers only. Restores volume when you finish.") {
                    MacSwitch(isOn: Binding(get: { volumeDuck }, set: {
                        volumeDuck = $0
                        environment.volumeDuck.isEnabled = $0
                    }), size: .compact, label: "Lower other audio while speaking")
                }
                MacRowSeparator()
                // Auto-stop acts only on a Toggle shortcut; with Hold the
                // release already ends the take, so the switch is not offered.
                MacRow(title: "Stop Drop automatically",
                       subtitle: gesture == .tap
                           ? "Press once, speak, and dictation ends when you stop. Press again to stop sooner."
                           : "Works when the shortcut above is set to Toggle. With Hold, letting go already stops it.") {
                    FeatureVideoButton(video: .dropAutoStop, shortcuts: {
                        SettingsOtherView.dropVideoShortcuts(hotkeys.configuration)
                    })
                } trailing: {
                    MacSwitch(isOn: Binding(get: { gesture == .tap && autoStop }, set: {
                        autoStop = $0
                        environment.autoStop.isEnabled = $0
                    }), isEnabled: gesture == .tap, size: .compact, label: "Stop Drop automatically")
                }
        }
    }

    private var editRow: some View {
        let ready = FeatureCatalog.modelState(.dropEdit, snapshot: snapshot).isMet
        return MacCard {
            MacRow(title: "Revise with your voice",
                   subtitle: "Dictate again within 10 seconds. Both takes go to the edit model, even in Fast.") {
                FeatureVideoButton(video: .edit, shortcuts: {
                    SettingsOtherView.dropVideoShortcuts(hotkeys.configuration)
                })
            } trailing: {
                MacSwitch(isOn: Binding(get: { edit }, set: {
                    edit = $0
                    environment.dropEdit.isEnabled = $0
                }), isEnabled: ready || edit, size: .compact, label: "Edit a dictation")
            }
            MacRowSeparator()
            MacRow(title: "Edit model", subtitle: ready ? nil : "Choose a text model to use voice edits.") {
                if snapshot.selectableModels.contains(.dropEdit) {
                    ModelMenu(viewModel: models, feature: .dropEdit,
                              label: models.rows.first { $0.feature == .dropEdit }?.selectionLabel ?? "Choose a model",
                              onAddKey: selection.showAPIKeys, width: 230)
                } else {
                    MacButton(title: "Add a key", action: selection.showAPIKeys)
                }
            }
        }
    }

    static let writesInTitle = "Language Drop writes in"
    static let writesInOff = "As spoken"

    /// The output language is Smart's: Fast types what was said.
    static func writesInSubtitle(mode: TranscriptionMode) -> String {
        switch mode {
        case .smart: return "Smart writes what you said in this language. As spoken keeps your own."
        case .fast: return "Used in Smart mode. Fast types the language you spoke."
        }
    }
}

/// A repair action appears only for a failed check.
struct FeatureRequirementRow<Menu: View>: View {
    let check: FeatureCheck
    var note: String?
    var download: Double?
    var hasChoices = false
    let perform: (FeatureSetupAction) -> Void
    @ViewBuilder var menu: Menu

    static func downloadText(_ fraction: Double) -> String {
        OnDeviceSpeechCard.Presentation.isStarting(fraction)
            ? "Starting the download…"
            : "Downloading… \(OnDeviceSpeechCard.Presentation.percent(fraction))%"
    }

    /// The row carries a model list: a feature's model, or the Subtitles engine.
    private var isModel: Bool { Self.hasModelMenu(check.requirement.kind) }

    static func hasModelMenu(_ kind: FeatureRequirement.Kind) -> Bool {
        switch kind {
        case .model, .subtitlesKey: return true
        case .permission, .dropShortcut, .agentModel: return false
        }
    }

    /// No keyed provider can serve it: there is no list to choose from yet.
    private var needsKey: Bool {
        switch check.action {
        case .addKey, .fixKey, .addOpenAIKey: return true
        default: return false
        }
    }

    private var isOnDeviceAction: Bool {
        switch check.action {
        case .downloadOnDeviceModel, .useOnDeviceModel: return true
        default: return false
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 11) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(check.requirement.kind == .dropShortcut ? "Dictation shortcut" : check.requirement.title)
                        .font(.system(size: 13))
                        .foregroundStyle(MacSettingsTheme.text)
                    if check.requirement.optional {
                        Text("· optional")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacSettingsTheme.text3)
                    }
                }
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 44)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var trailing: some View {
        if case .unmet(_, let action) = check.state {
            HStack(spacing: 8) {
                if isModel, download != nil, check.action == nil {
                    stateWord(Self.downloadText(download ?? 0))
                }
                if isModel { menu }
                if isOnDeviceAction, !hasChoices, case .model(let model) = check.requirement.kind {
                    MacButton(title: "Add a key") { perform(.addKey(model)) }.fixedSize()
                }
                if let action, !isModel || isOnDeviceAction || needsKey {
                    MacButton(title: Self.rowTitle(action)) { perform(action) }
                        .fixedSize()
                        .accessibilityLabel("\(action.title) for \(check.requirement.title)")
                }
            }
        }
    }

    /// Row buttons are short: the row's own title names what is allowed.
    static func rowTitle(_ action: FeatureSetupAction) -> String {
        switch action {
        case .allow: return "Allow"
        case .openInputMonitoring: return "Open Settings"
        case .retryShortcut: return "Retry"
        default: return action.title
        }
    }

    private var subtitle: String {
        if let note, !note.isEmpty { return note }
        if case .permission = check.requirement.kind { return check.requirement.detail }
        return check.reason ?? check.requirement.detail
    }

    private func stateWord(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(MacSettingsTheme.text2)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 220, alignment: .trailing)
    }
}
