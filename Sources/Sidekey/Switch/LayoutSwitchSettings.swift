import SwiftUI

/// One worked example follows the user's actual correction choices. No typing
/// is injected into other applications and no test word is sent to a model.
@MainActor
struct TypeHelperCorrections: View {
    @ObservedObject var controller: LayoutSwitchController
    var enabled: Binding<Bool>?
    @FocusState private var focus: UInt8?

    static func example(_ options: TypeHelperOptions, mistyped: String?) -> String {
        let first = options.contains(.layout) ? "Thanks" : (mistyped ?? "Thanks")
        let article = options.contains(.typos) ? "the" : "teh"
        let end = options.contains(.punctuation) ? "!" : " !"
        return "\(first) for \(article) help\(end)"
    }

    var body: some View {
        let selected = controller.activeCorrections
        let mistyped = controller.counterpart(of: "Thanks")
        let language = controller.currentLanguage?.uppercased()
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                MacSwitch(isOn: enabled ?? Binding(get: { controller.isEnabled }, set: { controller.setEnabled($0) }),
                          size: .compact, label: "Automatic corrections")
                Text(controller.isEnabled ? "Corrections on" : "Corrections off")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                MacButton(title: "Turn on all", style: .tinted, isEnabled: selected != .all) {
                    controller.setCorrection(.all, enabled: true)
                }
            }
            .padding(.horizontal, 4)
            VStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text((selected.isEmpty ? "Example with all corrections · " : "Example · ") + Self.example([], mistyped: mistyped))
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.83))
                    Text(Self.example(selected.isEmpty ? .all : selected, mistyped: mistyped))
                        .font(.system(size: 21, weight: .medium, design: .rounded)).foregroundStyle(.white)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [Color(hexCSS: "#132644"), Color(hexCSS: "#284779")],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 10))
                HStack(spacing: 10) {
                    option(.layout, "Layout", symbol: language.map { "\($0) ↔ EN" } ?? "A ↔ А",
                           detail: "Switch keyboard layouts automatically")
                    option(.typos, "Typos", symbol: "Aa✓", detail: "Correct common spelling mistakes")
                    option(.punctuation, "Punctuation", symbol: "!?", detail: "Fix spacing and punctuation")
                }
            }
            .padding(10)
            .background(MacSettingsTheme.segBg, in: RoundedRectangle(cornerRadius: 15))
            if controller.singleLanguage != nil, selected.contains(.layout) {
                Text("Add a second layout in System Settings → Keyboard for automatic switching.")
                    .font(.system(size: 12)).foregroundStyle(MacSettingsTheme.orange)
            }
            Text("Press Backspace while the correction is visible to undo it.")
                .font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
                .padding(.horizontal, 4)
        }
    }

    private func option(_ option: TypeHelperOptions, _ title: String, symbol: String, detail: String) -> some View {
        let selected = controller.activeCorrections.contains(option)
        let tint = selected ? MacSettingsTheme.accent : MacSettingsTheme.text2
        return Button {
            controller.setCorrection(option, enabled: !selected)
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(symbol).font(.system(size: 14, weight: .semibold, design: .rounded))
                    Spacer(minLength: 2)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                }
                Text(title).font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(tint)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MacButtonInteractionStyle(
            background: selected ? MacSettingsTheme.accent.opacity(0.12) : MacSettingsTheme.fieldBg,
            outline: selected ? tint.opacity(0.68) : MacSettingsTheme.sepStrong,
            focused: focus == option.rawValue, cornerRadius: 9))
        .focused($focus, equals: option.rawValue)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "On" : "Off")
        .accessibilityHint(detail)
        .help(detail)
    }
}

/// Type Helper's settings below the demo: why it is not
/// working (if it is not), how to take a change back, and the words it leaves
/// as typed.
// WHY: .project-docs/decisions/2026-11-29-layout-switch.md
@MainActor
struct LayoutSwitchSettings: View {
    @ObservedObject var controller: LayoutSwitchController
    static func problem(_ state: LayoutSwitchController.State, writing: Bool = false) -> (title: String, detail: String)? {
        switch state {
        case .off, .working: return nil
        case .needsKeyboardControl:
            return ("Type Helper needs Keyboard control",
                    "Allow it above to start correcting text.")
        case .needsLayouts:
            if writing {
                return ("Add an English or Russian layout",
                        "Choose an input source in System Settings → Keyboard to correct typos and punctuation.")
            }
            return ("Add an English layout and a second one",
                    "System Settings → Keyboard → Input Sources. The second can be \(SwitchSystemLayouts.languageNames).")
        case .pausedBy(let other):
            return ("Paused while \(other) is running",
                    "Quit \(other) to use Type Helper and avoid correcting the same word twice.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if controller.isEnabled, controller.state != .needsKeyboardControl, let problem = Self.problem(controller.state, writing: controller.corrections.writing != nil) {
                MacCard {
                    MacRow(title: problem.title, subtitle: problem.detail) { EmptyView() }
                }
            }
            SettingsSection(title: "Languages & shortcuts") {
                MacCard {
                    if let single = controller.singleLanguage, controller.state != .needsLayouts {
                        MacRow(title: LayoutSwitchController.languageName(single),
                               subtitle: "Type Helper can correct typos and punctuation with this keyboard alone.") {
                            EmptyView()
                        } trailing: { EmptyView() }
                        MacRowSeparator()
                    } else if controller.availableLanguages.count > 1, let current = controller.currentLanguage {
                        MacRow(title: "Second language",
                               subtitle: "Type Helper works with English and one other language at a time.") {
                            EmptyView()
                        } trailing: {
                            Picker("Second language", selection: Binding(get: { current }, set: controller.setLanguage)) {
                                ForEach(controller.availableLanguages, id: \.self) { code in
                                    Text(LayoutSwitchController.languageName(code)).tag(code)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                        MacRowSeparator()
                    } else if let current = controller.currentLanguage {
                        MacRow(title: "English and \(LayoutSwitchController.languageName(current))",
                               subtitle: "Add another layout in System Settings to choose between them: \(SwitchSystemLayouts.languageNames).") {
                            EmptyView()
                        } trailing: { EmptyView() }
                        MacRowSeparator()
                    }
                    if controller.singleLanguage == nil {
                        ManualLayoutShortcut(controller: controller)
                    } else {
                        MacRow(title: "Undo the last correction") { LayoutSwitchKeys(keys: ["⌫"]) }
                    }
                }
            }
            wordLists
            SettingsSection(title: "What is checked?") {
                MacCard {
                    MacRow(title: "English and Russian spelling and punctuation",
                           subtitle: "Whytap checks words on this Mac. It skips terminals, code editors, password managers and password fields.") {
                        EmptyView()
                    }
                }
            }

            // Behind a debug switch: counts of key presses by step, no keys and no text.
            if controller.diagnosticsOn {
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    Text(controller.diagnostics())
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MacSettingsTheme.text2)
                        .textSelection(.enabled)
                        .padding(.top, 8)
                }
            }

        }
        .onAppear { controller.retryIfNeeded() }
    }

    private var wordLists: some View {
        VStack(alignment: .leading, spacing: 0) {
            let showsAlways = controller.singleLanguage == nil || !controller.always.isEmpty
            if showsAlways {
                MacGroupTitle(title: "Always replace")
                    .accessibilityAddTraits(.isHeader)
                SwitchWordList(words: controller.always, placeholder: "ддь", example: "ддь → llm",
                               hint: "With automatic layout switching on, always retype this word in the other layout.",
                               counterpart: controller.counterpart(of:),
                               add: { controller.addAlways($0) }, remove: controller.removeAlways)
            }

            MacGroupTitle(title: "Never replace")
                .accessibilityAddTraits(.isHeader)
                .padding(.top, showsAlways ? 18 : 0)
            if let suggestion = controller.suggestion {
                MacCard {
                    MacRow(title: "You took “\(suggestion.typed)” → “\(suggestion.converted)” back twice",
                           subtitle: "Stop replacing it?") { EmptyView() } trailing: {
                        HStack(spacing: 8) {
                            ConfirmationActionButton(title: "Keep replacing") { controller.answerSuggestion(false) }
                            ConfirmationActionButton(title: "Stop replacing") { controller.answerSuggestion(true) }
                        }
                        .fixedSize()
                    }
                }
                .padding(.bottom, 8)
            }
            SwitchWordList(words: controller.exceptions, placeholder: ":D",
                           example: controller.singleLanguage == nil ? ":D → ЖВ" : ":D",
                           hint: "Type the word exactly as you want it to stay.",
                           counterpart: controller.counterpart(of:),
                           add: { controller.addException($0); return true }, remove: controller.removeException)
        }
    }

}

/// Type Helper owns this binding. Its key tap and the two Settings pages
/// share the same controller and the same conflict checks.
@MainActor
struct ManualLayoutShortcut: View {
    @ObservedObject var controller: LayoutSwitchController
    var inShortcuts = false
    @StateObject private var recorder = HotkeyRecordingSession<Bool>()
    @State private var refused = false
    private var recording: Bool { recorder.target != nil }

    var body: some View {
        MacRow(title: "Switch the last word’s layout",
               subtitle: recording
                   ? "Press a key with Option, Control or Command. Esc cancels."
                   : (refused || controller.flipConflict
                      ? "Choose an unused key with Option, Control or Command. Check Confirmations in Shortcuts."
                      : inShortcuts ? "Type Helper saves this shortcut immediately."
                      : "Change the last word’s layout even when automatic switching is off.")) {
            if inShortcuts {
                FeatureIcon(feature: .layoutSwitch, size: .row).frame(width: 24)
            }
        } trailing: {
            HStack(spacing: 8) {
                if !recording { LayoutSwitchKeys(keys: controller.flipKeycaps) }
                MacButton(title: recording ? "Cancel" : "Change", style: .ghost) {
                    recording ? stopRecording() : startRecording()
                }
            }
            .fixedSize()
        }
        .onDisappear { if recording { stopRecording() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if recording { stopRecording() }
        }
    }

    private func startRecording() {
        refused = false
        controller.recordingFlipShortcut = true
        recorder.start(true, current: nil, onStop: { controller.recordingFlipShortcut = false }) { shortcut, _ in
            refused = !(SwitchShortcut(shortcut: shortcut).map(controller.setFlipShortcut) ?? false)
            stopRecording()
        }
    }

    private func stopRecording() {
        recorder.stop()
    }
}

/// Fixed keys shown as caps.
private struct LayoutSwitchKeys: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { key in
                Text(key)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(MacSettingsTheme.fieldBg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
        .fixedSize()
    }
}

/// One of Switch's two word lists: each word as typed with what it becomes in
/// the other layout, and a field that shows the same pair while you type.
@MainActor
private struct SwitchWordList: View {
    let words: [String]
    let placeholder: String
    let example: String
    let hint: String
    let counterpart: (String) -> String?
    let add: (String) -> Bool
    let remove: (String) -> Void
    @State private var draft = ""
    @State private var refused = false

    private var typed: String { draft.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        MacCard {
            ForEach(words, id: \.self) { word in
                MacRow(title: Self.pair(word, counterpart(word))) { EmptyView() } trailing: {
                    MacButton(title: "Remove", style: .ghost) { remove(word) }.fixedSize()
                }
                MacRowSeparator()
            }
            MacRow(title: typed.isEmpty ? "Add a word" : Self.pair(typed, counterpart(typed)),
                   subtitle: refused ? "That word reads the same in both layouts." : "\(hint) For example \(example)") {
                EmptyView()
            } trailing: {
                HStack(spacing: 8) {
                    MacField(placeholder: placeholder, text: $draft)
                        .frame(width: 150)
                        .onSubmit(submit)
                    MacButton(title: "Add", isEnabled: !typed.isEmpty, action: submit)
                }
                .fixedSize()
            }
        }
    }

    static func pair(_ typed: String, _ other: String?) -> String {
        other.map { "\(typed) → \($0)" } ?? typed
    }

    private func submit() {
        guard !typed.isEmpty else { return }
        refused = !add(typed)
        if !refused { draft = "" }
    }
}
