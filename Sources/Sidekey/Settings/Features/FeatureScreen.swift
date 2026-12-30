import SwiftUI

/// What every feature screen reads and does: the Mac's state as a snapshot,
/// the two Settings view models, the host's environment and navigation.
/// One value, so a new screen is its settings and nothing else.
// WHY: .project-docs/decisions/2026-11-24-settings-around-features.md
@MainActor
struct FeatureScreenContext {
    let snapshot: FeatureSetupSnapshot
    let selection: SettingsWindowSelection
    let models: APIAndModelsViewModel
    let permissions: PermissionsSettingsViewModel
    let environment: FeaturesEnvironment

    var downloadFraction: Double? {
        if case .downloading(let fraction) = environment.onDevice.status { return fraction }
        return nil
    }

    /// Retry the affected accounts even when the last result is still
    /// cached. This path never submits sample text or a paid model probe.
    func recheck(_ failures: [FeatureCheck]) async {
        permissions.refresh(restartRecoveryPolling: false)
        var accounts: Set<ProviderAccount> = []
        for failure in failures {
            switch failure.requirement.kind {
            case .model(let feature):
                if let route = models.currentRoute(for: feature) { accounts.insert(route.account) }
            case .subtitlesKey:
                if let account = models.audioTranslate.intended?.account { accounts.insert(account) }
            case .agentModel:
                await models.agentModel.refresh()
            case .permission, .dropShortcut: break
            }
        }
        for account in accounts {
            guard !Task.isCancelled else { return }
            _ = await models.checkSavedKey(account)
        }
        if environment.supportsOnDevice { await environment.onDevice.refresh() }
    }

    /// The one step that satisfies a requirement, done from the screen.
    func perform(_ action: FeatureSetupAction) {
        switch action {
        case .downloadOnDeviceModel(let feature):
            // The download takes minutes; a model picked meanwhile (here or
            // in Keys & models) is the newer choice and stays.
            let startedFrom = models.currentRoute(for: feature)
            let models = models
            let onDevice = environment.onDevice
            Task {
                if await onDevice.download() { models.useOnDeviceModel(for: feature, ifRouteIs: startedFrom) }
            }
        case .useOnDeviceModel(let feature):
            models.useOnDeviceModel(for: feature)
        case .chooseModel(let feature):
            selection.focus(feature)
        case .addKey, .fixKey, .addOpenAIKey:
            selection.showAPIKeys()
        case .allow(.keyboard):
            permissions.requestAccessibility()
        case .allow(.microphone):
            permissions.requestMicrophone()
        case .allow(.screenRecording):
            let permissions = permissions
            Task { await permissions.requestScreenRecording() }
        case .allow(.systemAudio):
            break
        case .openInputMonitoring:
            permissions.requestInputMonitoring()
        case .restartWhytap:
            permissions.restartWhytap()
        case .retryShortcut:
            permissions.retryDropShortcut()
        }
    }

    /// What the catalog's one sentence cannot know: this Mac's own limits and
    /// the steps macOS 27.3 wants.
    func note(for check: FeatureCheck, of feature: AppFeature) -> String? {
        switch check.requirement.kind {
        case .model(let aiFeature):
            let speech = aiFeature.modelUse(on: .onDevice) != nil
            if speech, !check.state.isMet, snapshot.onDevice == .unsupported {
                return "The free model that runs on a Mac needs Apple Silicon. Add a key from Soniox, Deepgram, ElevenLabs or OpenAI."
            }
            return models.rows.first { $0.feature == aiFeature }?.message
        case .permission(.keyboard):
            if permissions.keyboardNeedsRestart { return permissions.restartBlocked }
            // Override is on: only the last step is left to say.
            if snapshot.keyboardSetup == .inputMonitoring {
                return "Override is on. Add Whytap under Input Monitoring, then restart Whytap."
            }
            return permissions.settingsOnly && !permissions.keyboardReady
                ? PermissionsSettingsViewModel.keyboardSettingsGuide : nil
        case .dropShortcut:
            guard case .unmet = check.state else { return nil }
            return FeatureCatalog.consequence(of: check, for: feature, snapshot: snapshot)
        case .subtitlesKey:
            // Which key the chosen engine misses, as Keys & models says it.
            return models.audioTranslate.issue
        case .permission, .agentModel:
            return nil
        }
    }
}

/// The scroll view and column every feature screen sits in.
struct FeatureScreenScaffold<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                content
            }
            .frame(maxWidth: SettingsFeaturesView.contentWidth, alignment: .topLeading)
            .padding(.horizontal, SettingsBackButton.leadingInset)
            .padding(.top, SettingsBackButton.topInset)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }
}

struct FeatureScreenHeader: View {
    let page: SettingsPage
    @ObservedObject var selection: SettingsWindowSelection
    var shortcuts: [FeatureVideoShortcut] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsBackButton(title: selection.parentTitle, action: selection.returnToParent)
                .padding(.leading, -9)
            FeatureVideoStrip(clip: page.clip, title: page == .outputLanguage ? "Translate" : page.title,
                              shortcuts: shortcuts, page: page)
                .id(page)
        }
    }
}

extension SettingsPage {
    var clip: FeatureClip {
        switch self {
        case .feature(let item): return FeatureCatalog.info(for: item).clips[0]
        case .subtitles: return FeatureCatalog.info(for: .translateSubtitles).moreClips[0]
        default: return FeatureClip(name: title, video: nil, caption: "")
        }
    }
}

/// The small play affordance shares a line with the title. No media is
/// decoded before a click. A retired or absent clip leaves no empty row.
struct FeatureVideoStrip: View {
    let clip: FeatureClip
    let title: String
    let page: SettingsPage?
    let shortcuts: [FeatureVideoShortcut]
    let bundle: Bundle
    @Environment(\.isEnabled) private var isEnabled
    @State private var playing = false
    @FocusState private var focused: Bool

    init(info: FeatureInfo, shortcuts: [FeatureVideoShortcut] = [], bundle: Bundle = FeatureVideo.resourceBundle) {
        self.init(clip: info.clips[0], shortcuts: shortcuts, page: .feature(info.feature), bundle: bundle)
    }

    init(clip: FeatureClip, title: String? = nil, shortcuts: [FeatureVideoShortcut] = [],
         page: SettingsPage? = nil, bundle: Bundle = FeatureVideo.resourceBundle) {
        self.clip = clip
        self.title = title ?? clip.name
        self.page = page
        self.shortcuts = shortcuts
        self.bundle = bundle
    }

    static func url(for info: FeatureInfo, in bundle: Bundle = FeatureVideo.resourceBundle) -> URL? {
        info.video?.showsRetiredControls == true ? nil : info.video?.url(in: bundle)
    }

    var body: some View {
        let url = clip.video?.showsRetiredControls == true ? nil : clip.video?.url(in: bundle)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let page, let icon = page.settingsIcon {
                    SettingsIconView(icon: icon, size: 26, fallback: page.symbol)
                        .foregroundStyle(MacSettingsTheme.text2)
                }
                Text(title)
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .foregroundStyle(MacSettingsTheme.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if url != nil {
                    Button { playing.toggle() } label: {
                        Label(playing ? "Hide demo" : "Watch demo", systemImage: playing ? "xmark.circle" : "play.circle")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MacSettingsTheme.accent)
                            .padding(.horizontal, 8).frame(height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(MacButtonInteractionStyle(focused: focused))
                    .focused($focused).opacity(isEnabled ? 1 : 0.42)
                    .accessibilityLabel(playing ? "Hide demo" : "Watch how \(clip.name) works")
                }
            }
            if playing, let url {
                MacCard {
                    FeatureVideoPopover(url: url, shortcuts: shortcuts)
                        .frame(maxWidth: .infinity)
                    if !clip.caption.isEmpty {
                        Text(clip.caption).font(.system(size: 13))
                            .foregroundStyle(MacSettingsTheme.text2)
                            .padding(.horizontal, 14).padding(.bottom, 12)
                    }
                }
            }
        }
    }
}

/// The feature's own shortcuts, changed in place. Rows share one recording
/// session so a second recording ends the first.
@MainActor
struct FeatureShortcutsGroup: View {
    let hotkeys: [FeatureHotkey]
    let preferences: HotkeyPreferences
    /// A line beside the title, e.g. where the rest of the feature's keys are.
    var trailing: String?
    @StateObject private var recording = HotkeyRecordingSession<FeatureHotkey>()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let trailing { MacGroupTitle(title: "Shortcuts", trailing: trailing) }
            MacCard {
                ForEach(Array(hotkeys.enumerated()), id: \.element) { index, hotkey in
                    if index > 0 { MacRowSeparator() }
                    OwnedFeatureShortcutRow(hotkey: hotkey, preferences: preferences, recording: recording)
                }
            }
        }
    }

    /// What a shortcut row says under its name.
    static func detail(for hotkey: FeatureHotkey, in configuration: HotkeyConfiguration) -> String {
        switch hotkey {
        case .dropVoice:
            return HotkeysSettingsView.dropDetail(for: hotkey.gesture(in: configuration),
                                                  shortcut: configuration.dropVoiceShortcut)
        case .agentVoice where hotkey.gesture(in: configuration) == .hold:
            return "Hold to speak. Whytap Agent acts on pauses."
        case .agentVoice:
            return "Press to speak. Whytap Agent acts on pauses. Press again to stop listening."
        case .googleVoice:
            return hotkey.gesture(in: configuration) == .hold
                ? "Hold to speak; let go to send." : "Press to start speaking, press again to send."
        case .agentText: return "Tap to type."
        case .agentClose: return "Hides the Agent’s answer."
        case .googleText: return "Tap to type."
        case .meetingRecord: return "Works any time, also when no call was detected."
        case .openEdge: return "Focuses tool search. Press again to close Edge."
        case .agentLinkInsert: return "While an answer shows links: pastes the chosen one where you were typing."
        case .agentLinkOpen: return "While an answer shows links: opens the chosen one."
        case .agentLinkNext: return "While an answer shows links: chooses the next one."
        case .agentLinkPrevious: return "While an answer shows links: chooses the previous one."
        case .tool(let tool):
            return hotkey.shortcut(in: configuration) == nil
                ? "No shortcut yet. Record one, or open \(HoverToolRegistry.info(for: tool).title) from the island."
                : "Opens it from anywhere."
        }
    }
}

/// A shortcut row that owns its editor for as long as it is shown.
@MainActor
private struct OwnedFeatureShortcutRow: View {
    @StateObject private var editor: FeatureShortcutEditor
    @ObservedObject private var preferences: HotkeyPreferences

    init(hotkey: FeatureHotkey, preferences: HotkeyPreferences, recording: HotkeyRecordingSession<FeatureHotkey>) {
        _editor = StateObject(wrappedValue: FeatureShortcutEditor(hotkey: hotkey, preferences: preferences, recording: recording))
        self.preferences = preferences
    }

    var body: some View {
        FeatureShortcutRow(editor: editor,
                           detail: editor.hotkey == .openEdge ? "" :
                               FeatureShortcutsGroup.detail(for: editor.hotkey, in: preferences.configuration))
            .onDisappear { editor.cancel() }
    }
}

/// "What it needs": every requirement with its state or its action, and the
/// model dropdown of Keys & models in place.
@MainActor
struct FeatureNeedsGroup: View {
    let page: SettingsPage
    let context: FeatureScreenContext
    @State private var checking = false

    static func offersOnDevice(_ check: FeatureCheck) -> Bool {
        switch check.action {
        case .downloadOnDeviceModel, .useOnDeviceModel: return true
        default: return false
        }
    }

    var body: some View {
        let failures = page.problems(in: context.snapshot)
        if let feature = page.feature, !failures.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Needs attention", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MacSettingsTheme.orange)
                    Spacer()
                    MacButton(title: checking ? "Checking…" : "Check again", style: .ghost, isEnabled: !checking) {
                        checking = true
                    }
                }
                .task(id: checking) {
                    guard checking else { return }
                    await context.recheck(failures)
                    checking = false
                }
                MacCard {
                    ForEach(Array(failures.enumerated()), id: \.element.id) { index, check in
                        if index > 0 { MacRowSeparator() }
                        if check.requirement.kind == .agentModel {
                            AgentModelControls(model: context.models.agentModel, models: context.models,
                                               onAddKey: context.selection.showAPIKeys)
                                .id(AIFeature.agent)
                                .task { await context.models.agentModel.refresh() }
                        } else {
                            FeatureRequirementRow(check: check,
                                                  note: context.note(for: check, of: feature),
                                                  download: context.downloadFraction,
                                                  hasChoices: hasChoices(for: check),
                                                  perform: context.perform) {
                                modelMenu(for: check)
                            }
                        }
                    }
                }
            }
        }
    }

    /// A configured choice remains editable without rendering successful checks.
    @ViewBuilder var configuredModels: some View {
        let choices = page.checks(in: context.snapshot).filter {
            $0.state.isMet && FeatureRequirementRow<EmptyView>.hasModelMenu($0.requirement.kind)
        }
        if !choices.isEmpty {
            MacCard {
                ForEach(Array(choices.enumerated()), id: \.element.id) { index, check in
                    if index > 0 { MacRowSeparator() }
                    MacRow(title: check.requirement.title) {
                        modelMenu(for: check)
                    }
                }
            }
        }
    }

    private func hasChoices(for check: FeatureCheck) -> Bool {
        if case .model(let model) = check.requirement.kind { return context.snapshot.selectableModels.contains(model) }
        return check.requirement.kind == .subtitlesKey && !context.models.audioTranslate.sections.isEmpty
    }

    /// Picking a model here is the same choice as picking it in Keys & models.
    @ViewBuilder
    private func modelMenu(for check: FeatureCheck) -> some View {
        if case .model(let aiFeature) = check.requirement.kind,
           hasChoices(for: check) {
            ModelMenu(viewModel: context.models, feature: aiFeature,
                      label: context.models.rows.first { $0.feature == aiFeature }?.selectionLabel ?? "Choose a model",
                      onAddKey: { context.selection.showAPIKeys() },
                      // Beside the free model's button the list is the other way.
                      width: Self.offersOnDevice(check) ? 150 : 230)
        } else if check.requirement.kind == .subtitlesKey, hasChoices(for: check) {
            // With neither key there is nothing to list: the row shows Add a key only.
            // The same engine choice as Keys & models -> Models -> Subtitles:
            // one saved value, and an engine without a key cannot be picked.
            // WHY: .project-docs/decisions/2026-11-28-subtitle-engine-choice.md
            SubtitlesModelMenu(viewModel: context.models, onAddKey: { context.selection.showAPIKeys() }, width: 230)
        }
    }
}

/// The control itself communicates the stored value. Feature-wide switches
/// are independent from Edge membership.
struct FeatureSwitchCard: View {
    let page: SettingsPage
    @Binding var isOn: Bool
    let busy: Bool
    let problem: String?

    var body: some View {
        MacCard {
            MacRow(title: page.title, subtitle: problem) {
                if busy { ProgressView().controlSize(.small) }
                MacSwitch(isOn: $isOn, isEnabled: !busy, size: .compact, label: page.title)
            }
        }
    }
}

/// Things to ask or do, as plain examples the person can copy.
struct FeatureExamplesGroup: View {
    let title: String
    let examples: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                      alignment: .leading, spacing: 8) {
                ForEach(examples, id: \.self) { example in
                    Text(example)
                        .font(.system(size: 12))
                        .foregroundStyle(MacSettingsTheme.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(MacSettingsTheme.bgCard,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(MacSettingsTheme.sep, lineWidth: 1)
                        }
                }
            }
        }
    }
}

/// A feature's screen from the template: what it does, how it is turned on,
/// its clip, its shortcuts, what it needs, its own settings and examples.
/// Drop has its own order (the field to try it) and its own view.
@MainActor
struct FeatureScreenView<Settings: View>: View {
    let feature: AppFeature
    let context: FeatureScreenContext
    var isOn: Binding<Bool>?
    var busy = false
    var problem: String?
    var videoShortcuts: [FeatureVideoShortcut] = []
    @ViewBuilder var settings: Settings

    var body: some View {
        let info = FeatureCatalog.info(for: feature)
        let page = SettingsPage.feature(feature)
        let checks = FeatureNeedsGroup(page: page, context: context)
        let keys = info.hotkeys.filter { if case .tool = $0 { return false }; return true }
        FeatureScreenScaffold {
            FeatureScreenHeader(page: page, selection: context.selection, shortcuts: videoShortcuts)
            FeatureEdgeAccess(page, context: context)
            if feature == .layoutSwitch {
                TypeHelperCorrections(controller: context.environment.layoutSwitch, enabled: isOn)
            }
            checks
            if feature == .meetings {
                MeetingPractice()
                SettingsDisclosure(title: "Recording shortcut") {
                    FeatureShortcutsGroup(hotkeys: keys, preferences: context.environment.hotkeys)
                }
            } else if !keys.isEmpty {
                let main = feature == .agent ? Array(keys.prefix(2)) : keys
                FeatureShortcutsGroup(hotkeys: main, preferences: context.environment.hotkeys)
            }
            if feature == .agent { AgentPractice() }
            if feature == .googleSearch { GooglePractice() }
            if feature != .layoutSwitch, let isOn {
                FeatureSwitchCard(page: page, isOn: isOn, busy: busy, problem: problem)
            }
            settings
            checks.configuredModels
            if feature == .agent {
                SettingsDisclosure(title: "Answer shortcuts") {
                    FeatureShortcutsGroup(hotkeys: Array(keys.dropFirst(2)), preferences: context.environment.hotkeys)
                }
            }
            if !info.examples.isEmpty, feature != .layoutSwitch {
                SettingsDisclosure(title: info.examplesTitle) {
                    FeatureExamplesGroup(title: info.examplesTitle, examples: info.examples)
                }
            }
        }
    }
}
