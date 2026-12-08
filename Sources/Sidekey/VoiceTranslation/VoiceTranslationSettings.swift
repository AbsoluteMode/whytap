import AppKit
import SwiftUI

/// What Voice needs before it can translate a call.
enum VoiceMissing: Equatable {
    case key
    case microphone

    var message: String {
        switch self {
        case .key: return "Voice needs a Google API key. Add it in Keys & models."
        case .microphone: return "Install Whytap Microphone first: calls hear your translation through it."
        }
    }
}

/// The one Voice session and its call state, shared by the island's
/// indicator, its hover tile and Settings.
// WHY: .project-docs/decisions/2026-12-07-voice-in-settings-and-island.md
@MainActor
final class VoiceTranslationHub: ObservableObject {
    static let shared = VoiceTranslationHub()

    let model: VoiceTranslationModel
    let callState: VoiceCallState
    private(set) lazy var setup = VoiceMicrophoneSetup()
    private(set) var coordinator: VoiceCallCoordinator?
    /// Why the last turn-on did not happen; Voice's screen shows it, also
    /// when the island's tool was clicked.
    @Published private(set) var missing: VoiceMissing?
    /// What is missing, checked off the main thread (Keychain and the HAL).
    private let check: @Sendable () async -> VoiceMissing?

    init(model: VoiceTranslationModel? = nil, callState: VoiceCallState? = nil,
         missing: (@Sendable () async -> VoiceMissing?)? = nil) {
        self.model = model ?? VoiceTranslationModel()
        self.callState = callState ?? VoiceCallState()
        self.check = missing ?? {
            await Task.detached { VoiceTranslationHub.whatIsMissing(keys: ProviderKeyStore()) }.value
        }
    }

    /// Starts watching Whytap Microphone: the relay, the call's session and
    /// the island's indicator.
    func startCalls(_ coordinator: VoiceCallCoordinator) {
        guard self.coordinator == nil else { return }
        self.coordinator = coordinator
        coordinator.start()
    }

    func stopCalls() {
        coordinator?.stop()
    }

    var translating: Bool { callState.armed }

    /// "Translate my voice". Turning it on needs a Google key and Whytap
    /// Microphone; without them it stays off and says what is missing.
    @discardableResult
    func setTranslating(_ on: Bool) async -> VoiceMissing? {
        missing = on ? await check() : nil
        if missing != nil { return missing }
        coordinator?.setTranslating(on)
        return nil
    }

    /// A call needs the driver itself: only Whytap Microphone tells Whytap
    /// that a call is listening (a developer override serves Test alone).
    nonisolated static func whatIsMissing(keys: ProviderKeyStore) -> VoiceMissing? {
        guard keys.hasKey(account: ProviderAccount.googleKeychainAccount) else { return .key }
        guard VoiceAudioDevices.deviceID(uid: WhytapMicrophoneIdentity.feedUID) != nil else { return .microphone }
        return nil
    }
}

/// Voice translation's screen in Settings: turning it on for the call, the
/// language and voice, Whytap Microphone, and Test.
// WHY: .project-docs/decisions/2026-12-07-voice-in-settings-and-island.md
@MainActor
struct VoiceFeatureSettings: View {
    @ObservedObject private var hub: VoiceTranslationHub
    @ObservedObject private var model: VoiceTranslationModel
    @ObservedObject private var callState: VoiceCallState
    @ObservedObject private var setup: VoiceMicrophoneSetup
    let openKeys: () -> Void
    /// The text belongs to Test: a call's own text is never shown.
    @State private var showsTestText = false

    init(hub: VoiceTranslationHub, openKeys: @escaping () -> Void) {
        _hub = ObservedObject(wrappedValue: hub)
        _model = ObservedObject(wrappedValue: hub.model)
        _callState = ObservedObject(wrappedValue: hub.callState)
        _setup = ObservedObject(wrappedValue: hub.setup)
        self.openKeys = openKeys
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                MacGroupTitle(title: "Settings")
                MacCard {
                    MacRow(title: "Translate my voice", subtitle: translateSubtitle) {
                        MacSwitch(isOn: Binding(get: { callState.armed }, set: { turn($0) }),
                                  label: "Translate my voice")
                    }
                    if let missing = hub.missing {
                        problemRow(missing.message, button: missing == .key ? ("Keys & models", openKeys) : nil)
                    }
                    if callState.microphoneBlocked {
                        problemRow("A call is using Whytap Microphone, but Whytap may not use your microphone, "
                                   + "so the call hears silence.",
                                   button: ("Allow the microphone", { PermissionsHelper.openMicrophoneSettings() }))
                    }
                    MacRowSeparator()
                    MacRow(title: "The call hears", subtitle: "The language your words are translated into.") {
                        MacPopup(items: Self.languages.map { .init(value: $0.code, label: $0.displayName) },
                                 selection: $model.targetCode, maxWidth: 220)
                            .disabled(model.phase.isActive)
                            .accessibilityLabel("The call hears")
                    }
                    MacRowSeparator()
                    MacRow(title: "Translator voice",
                           subtitle: "Male and Female start speaking a little sooner than a copy of your voice.") {
                        MacSegmented(items: VoiceTranslatorVoice.allCases.map { .init(value: $0, label: $0.label) },
                                     selection: $model.translatorVoice)
                            .frame(width: 280)
                            .disabled(model.phase.isActive)
                            .accessibilityLabel("Translator voice")
                    }
                    MacRowSeparator()
                    levelRow
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                MacGroupTitle(title: "Whytap Microphone")
                MacCard(needsSetup: setup.installTitle != nil) {
                    microphoneRow
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                MacGroupTitle(title: "Test")
                MacCard {
                    MacRow(title: "Hear what the call would hear",
                           subtitle: "A real session, played in your headphones; nothing goes to a call. "
                               + "Use headphones: from speakers the translation reaches the microphone again.") {
                        MacButton(title: testTitle, style: model.isTesting ? .default : .tinted,
                                  isEnabled: canTest) {
                            if model.isTesting {
                                model.stop()
                            } else {
                                showsTestText = true
                                model.test()
                            }
                        }
                        .fixedSize()
                    }
                    if showsTestText && !sessionForCall {
                        MacRowSeparator()
                        testText
                    }
                }
            }
            if let issue = model.issue, !sessionForCall {
                MacCard { problemRow(issue, button: model.issueNeedsKey ? ("Keys & models", openKeys) : nil) }
            }
        }
        // A call's session reuses the text fields: its text is never shown here.
        .onChange(of: sessionForCall) { _, now in if now { showsTestText = false } }
        .onAppear { setup.appear() }
        .onDisappear {
            setup.disappear()
            // A Test belongs to this screen.
            if model.isTesting { model.stop() }
        }
    }

    // MARK: Rows

    private var levelRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Your own voice in the call")
                    .font(.system(size: 13))
                    .foregroundStyle(MacSettingsTheme.text)
                Spacer()
                Text(levelLabel)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(MacSettingsTheme.text2)
            }
            Slider(value: $model.originalLevel, in: VoiceTranslationModel.originalOff...0, step: 1)
                .accessibilityLabel("Your own voice in the call")
                .accessibilityValue(levelLabel)
            Text("Quiet under the translation, so the other side hears that you speak.")
                .font(.system(size: 11.5))
                .foregroundStyle(MacSettingsTheme.text2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var microphoneRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacRow(title: setup.statusTitle, subtitle: setup.developerOutput ?? setup.summary) {
                HStack(spacing: 8) {
                    if let title = setup.installTitle {
                        MacButton(title: title, style: .primary, isEnabled: !setup.busy && !model.phase.isActive) {
                            Task { await setup.install() }
                        }
                        .fixedSize()
                    } else if setup.status.installation != .notInstalled {
                        MacButton(title: "Remove…", style: .ghost, isEnabled: !setup.busy && !model.phase.isActive) {
                            Task { await setup.uninstall() }
                        }
                        .fixedSize()
                    }
                }
            }
            if let message = setup.message {
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
        }
    }

    private var testText: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.heard.isEmpty && model.translated.isEmpty {
                Text(model.isTesting ? "Speak, then pause: the translation plays in your headphones and shows here."
                                     : "The test's text shows here.")
                    .foregroundStyle(MacSettingsTheme.text2)
            } else {
                Text(model.heard).foregroundStyle(MacSettingsTheme.text2).textSelection(.enabled)
                Text(model.translated).foregroundStyle(MacSettingsTheme.text).textSelection(.enabled)
            }
        }
        .font(.system(size: 13))
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func problemRow(_ text: String, button: (title: String, action: () -> Void)?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let button {
                MacButton(title: button.title, action: button.action).fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: State

    private func turn(_ on: Bool) {
        Task { await hub.setTranslating(on) }
    }

    /// A session is translating for a call (not a Test).
    private var sessionForCall: Bool { model.phase.isActive && !model.isTesting }

    private var canTest: Bool {
        if model.isTesting { return model.phase != .finishing }
        return !model.phase.isActive && !setup.busy
    }

    private var testTitle: String {
        if model.isTesting { return model.phase == .finishing ? "Finishing…" : "Stop test" }
        return "Test"
    }

    private var translateSubtitle: String {
        switch (callState.armed, callState.callIsOn) {
        case (true, true): return "The call hears your words in its language. Turns off when the call ends."
        case (true, false): return "On for the next call that uses Whytap Microphone. Turns off when it ends."
        case (false, _): return "Also in the island: add the Voice tool to Hover. Turns off when the call ends."
        }
    }

    private var levelLabel: String {
        guard let decibels = VoiceTranslationModel.decibels(model.originalLevel) else { return "Off" }
        return "\(Int(decibels)) dB"
    }

    /// Target languages by English name, sorted once.
    static let languages = AppLanguage.all.sorted { $0.englishName < $1.englishName }

    /// The developer override, when Whytap Microphone is absent and the
    /// override names a present device (for example BlackHole).
    nonisolated static var developerOutput: String? {
        guard VoiceAudioDevices.deviceID(uid: WhytapMicrophoneIdentity.feedUID) == nil,
              let uid = UserDefaults.standard.string(forKey: VoiceAudioDevices.outputOverrideKey),
              VoiceAudioDevices.deviceID(uid: uid) != nil else { return nil }
        return "Developer output: \(uid). Choose its input as the microphone in the call."
    }
}
