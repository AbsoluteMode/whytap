import SwiftUI

/// Switch's own part of its screen in Settings -> Features: why it is not
/// working (if it is not), how to take a change back, and the words it leaves
/// as typed.
// WHY: .project-docs/decisions/2026-11-29-layout-switch.md
@MainActor
struct LayoutSwitchSettings: View {
    @ObservedObject var controller: LayoutSwitchController
    @State private var recording = false
    @State private var refused = false
    @State private var monitor: Any?

    /// What stops Switch while its switch is on, in words for the person.
    static func problem(_ state: LayoutSwitchController.State) -> (title: String, detail: String)? {
        switch state {
        case .off, .working: return nil
        case .needsKeyboardControl:
            return ("Switch is waiting for Keyboard control",
                    "Allow it above; Switch starts on its own.")
        case .needsLayouts:
            return ("Add an English layout and a second one",
                    "System Settings → Keyboard → Input Sources. The second can be \(SwitchSystemLayouts.languageNames).")
        case .pausedBy(let other):
            return ("Paused while \(other) is running",
                    "Two switchers would retype the same word twice. Quit \(other) to use Switch.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Settings")
            MacCard {
                if controller.isEnabled, let problem = Self.problem(controller.state) {
                    MacRow(title: problem.title, subtitle: problem.detail) { EmptyView() } trailing: { EmptyView() }
                    MacRowSeparator()
                }
                if controller.availableLanguages.count > 1, let current = controller.currentLanguage {
                    MacRow(title: "Second language",
                           subtitle: "Switch works between English and one more language at a time.") {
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
                MacRow(title: "Fix typos", subtitle: "Correct common mistakes like “teh” → “the” and “првиет” → “привет”.") {
                    MacSwitch(isOn: Binding(get: { controller.fixesTypos }, set: controller.setFixesTypos),
                              isEnabled: controller.isEnabled, label: "Fix typos")
                }
                MacRowSeparator()
                MacRow(title: "Fix punctuation", subtitle: "Fix spacing and add commas in phrases like “Привет, как дела?”") {
                    MacSwitch(isOn: Binding(get: { controller.fixesPunctuation }, set: controller.setFixesPunctuation),
                              isEnabled: controller.isEnabled, label: "Fix punctuation")
                }
                MacRowSeparator()
                MacRow(title: "Take a change back",
                       subtitle: "Press Backspace while the island shows the layout to restore the original text and layout.") { EmptyView() } trailing: {
                    LayoutSwitchKeys(keys: ["⌫"])
                }
                MacRowSeparator()
                MacRow(title: "Turn the last word by hand",
                       subtitle: recording
                           ? "Press the new shortcut: a key with Option, Control or Command. Esc cancels."
                           : (refused ? "That one can't be used: it needs Option, Control or Command, and Option-Y and Option-N answer Switch's question."
                              : "For a word Switch left alone.")) {
                    EmptyView()
                } trailing: {
                    HStack(spacing: 8) {
                        if !recording { LayoutSwitchKeys(keys: controller.flipKeycaps) }
                        MacButton(title: recording ? "Cancel" : "Change", style: .ghost) {
                            recording ? stopRecording() : startRecording()
                        }
                    }
                    .fixedSize()
                }
                MacRowSeparator()
                MacRow(title: "Stays out of terminals, code editors and password managers",
                       subtitle: "And of password fields everywhere: there a word is a command or a secret.") {
                    EmptyView()
                } trailing: { EmptyView() }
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

            MacGroupTitle(title: "Always replace")
                .padding(.top, 18)
            SwitchWordList(words: controller.always, placeholder: "ддь", example: "ддь → llm",
                           hint: "Type the word the way it comes out wrong, or the word you want. Switch always turns it.",
                           counterpart: controller.counterpart(of:),
                           add: { controller.addAlways($0) }, remove: controller.removeAlways)

            MacGroupTitle(title: "Never replace")
                .padding(.top, 18)
            if let suggestion = controller.suggestion {
                MacCard {
                    MacRow(title: "You took “\(suggestion.typed)” → “\(suggestion.converted)” back twice",
                           subtitle: "Stop replacing it?") { EmptyView() } trailing: {
                        HStack(spacing: 8) {
                            MacButton(title: "Keep replacing", style: .ghost) { controller.answerSuggestion(false) }
                            MacButton(title: "Stop replacing", style: .primary) { controller.answerSuggestion(true) }
                        }
                        .fixedSize()
                    }
                }
                .padding(.bottom, 8)
            }
            SwitchWordList(words: controller.exceptions, placeholder: ":D", example: ":D → ЖВ",
                           hint: "Type the word the way you want it to stay. Switch leaves it alone.",
                           counterpart: controller.counterpart(of:),
                           add: { controller.addException($0); return true }, remove: controller.removeException)
        }
        .onAppear { controller.retryIfNeeded() }
        .onDisappear { stopRecording() }
    }

    /// The next key press in the Settings window becomes the shortcut.
    private func startRecording() {
        refused = false
        controller.recordingFlipShortcut = true
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stopRecording(); return nil }
            let flags = event.modifierFlags
            let shortcut = SwitchShortcut(keyCode: event.keyCode, shift: flags.contains(.shift),
                                          command: flags.contains(.command), control: flags.contains(.control),
                                          option: flags.contains(.option))
            refused = !controller.setFlipShortcut(shortcut)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        controller.recordingFlipShortcut = false
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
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
