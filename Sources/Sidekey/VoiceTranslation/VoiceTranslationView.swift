import AppKit
import SwiftUI

/// The Voice translation window: target language, how loud the user's own
/// voice stays in the call, Start/Stop, and what was heard and said.
struct VoiceTranslationView: View {
    @ObservedObject var model: VoiceTranslationModel
    @ObservedObject var setup: VoiceMicrophoneSetup
    let openKeys: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Speak in another language").font(.headline)
                Spacer()
                statusBadge
            }
            HStack(spacing: 8) {
                Text("Translate to")
                Picker("", selection: $model.targetCode) {
                    ForEach(Self.languages, id: \.code) { language in
                        Text(language.displayName).tag(language.code)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
                .disabled(model.phase.isActive)
            }
            HStack(spacing: 8) {
                Text("Voice")
                Picker("", selection: $model.translatorVoice) {
                    ForEach(VoiceTranslatorVoice.allCases) { voice in
                        Text(voice.label).tag(voice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 240)
                .disabled(model.phase.isActive)
                .accessibilityLabel("Voice of the translation")
                .help("Male and Female start speaking a little sooner than a copy of your voice.")
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Your own voice in the call")
                    Spacer()
                    Text(levelLabel).monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: $model.originalLevel, in: VoiceTranslationModel.originalOff...0, step: 1)
                    .accessibilityLabel("Your own voice in the call")
                    .accessibilityValue(levelLabel)
            }
            microphoneRow
            playingRow
            transcript
            if let issue = model.issue {
                HStack(alignment: .top) {
                    Text(issue).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if model.issueNeedsKey {
                        Button("Keys & models", action: openKeys).controlSize(.small)
                    }
                }
            }
            HStack {
                Spacer()
                if model.phase.isActive {
                    Button(stopTitle, systemImage: "stop.fill") { model.stop() }
                        .disabled(model.phase == .finishing)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Test", systemImage: "headphones") { model.test() }
                        .disabled(setup.busy)
                        .help("Hear what the call would hear, in your own headphones. Nothing goes to the call.")
                    Button("Start", systemImage: "play.fill") { model.start() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(setup.busy)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 380, minHeight: 400)
        .onAppear { setup.appear() }
        .onDisappear { setup.disappear() }
    }

    private var microphoneRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(setup.developerOutput ?? setup.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if let title = setup.installTitle {
                    Button(title) { Task { await setup.install() } }
                        .controlSize(.small)
                        .disabled(setup.busy || model.phase.isActive)
                }
                if setup.status.installation != .notInstalled {
                    Menu {
                        Button("Remove Whytap Microphone…") { Task { await setup.uninstall() } }
                            .disabled(setup.busy || model.phase.isActive)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Whytap Microphone options")
                }
            }
            if let message = setup.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// While the call hears translated speech the user waits for it to end
    /// before going on; otherwise the other side gets both at once.
    @ViewBuilder
    private var playingRow: some View {
        if model.phase.speaksIntoCall {
            HStack(spacing: 6) {
                Image(systemName: model.translationPlaying ? "speaker.wave.2.fill" : "mic.fill")
                Text(playingText)
            }
            .font(.callout.weight(model.translationPlaying ? .semibold : .regular))
            .foregroundStyle(model.translationPlaying ? Color.accentColor : Color.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(model.translationPlaying ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08)))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
        }
    }

    private var playingText: String {
        switch (model.isTesting, model.translationPlaying) {
        case (true, true): return "Test: you hear what the call would hear."
        case (true, false): return "Test: speak, then pause. Use headphones, or the speakers feed the microphone."
        case (false, true): return "The call is hearing the translation. Wait for it to finish."
        case (false, false): return "Your turn: speak, then pause."
        }
    }

    private var stopTitle: String {
        if model.phase == .finishing { return "Finishing…" }
        return model.isTesting ? "Stop test" : "Stop"
    }

    private var levelLabel: String {
        guard let decibels = VoiceTranslationModel.decibels(model.originalLevel) else { return "Off" }
        return "\(Int(decibels)) dB"
    }

    private var statusBadge: some View {
        let (text, color): (String, Color) = switch model.phase {
        case .idle: ("Off", .secondary)
        case .connecting: ("Connecting…", .orange)
        case .live: (model.isTesting ? "Testing" : "Live", .green)
        case .reconnecting: ("Reconnecting…", .orange)
        case .finishing: ("Finishing…", .orange)
        case .failed: ("Stopped", .red)
        }
        return Text(text).font(.caption.weight(.semibold)).foregroundStyle(color)
            .accessibilityLabel("Status: \(text)")
    }

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if model.heard.isEmpty && model.translated.isEmpty {
                    Text(model.phase.isActive
                         ? (model.isTesting ? "Speak: the translation appears here and plays in your headphones."
                                            : "Speak: the translation appears here and is spoken into the call.")
                         : "Start, then speak. Calls hear you through Whytap Microphone. Test plays it to you instead.")
                        .foregroundStyle(.secondary)
                } else {
                    Text(model.heard).foregroundStyle(.secondary).textSelection(.enabled)
                    Text(model.translated).textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
        .frame(minHeight: 110)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
    }

    /// Target languages by English name, sorted once (the window and the pill).
    static let languages = AppLanguage.all.sorted { $0.englishName < $1.englishName }

    /// The developer override, when Whytap Microphone is absent and the
    /// override names a present device (for example BlackHole).
    static var developerOutput: String? {
        guard VoiceAudioDevices.deviceID(uid: WhytapMicrophoneIdentity.feedUID) == nil,
              let uid = UserDefaults.standard.string(forKey: VoiceAudioDevices.outputOverrideKey),
              VoiceAudioDevices.deviceID(uid: uid) != nil else { return nil }
        return "Developer output: \(uid). Choose its input as the microphone in the call."
    }
}

/// A small floating window for Voice. Closing it stops the session unless
/// a call reads Whytap Microphone: then the pill under the island is the
/// switch, and the window only holds the settings.
@MainActor
final class VoiceTranslationWindowController: NSObject, NSWindowDelegate {
    let model: VoiceTranslationModel
    let setup = VoiceMicrophoneSetup()
    private var panel: NSPanel?
    private let openKeys: () -> Void
    private let callIsOn: () -> Bool

    init(model: VoiceTranslationModel? = nil, openKeys: @escaping () -> Void,
         callIsOn: @escaping () -> Bool = { false }) {
        self.model = model ?? VoiceTranslationModel()
        self.openKeys = openKeys
        self.callIsOn = callIsOn
    }

    func show() {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 470),
                                styleMask: [.titled, .closable, .resizable, .utilityWindow],
                                backing: .buffered, defer: false)
            panel.title = "Voice translation"
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: VoiceTranslationView(model: model, setup: setup, openKeys: openKeys))
            panel.center()
            self.panel = panel
        }
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        // During a call the window is only settings; a Test belongs to it.
        if !callIsOn() || model.isTesting { model.stop() }
    }
}
