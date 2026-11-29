import SwiftUI

/// Switch's own part of its screen in Settings -> Features: why it is not
/// working (if it is not), how to take a change back, and the words it leaves
/// as typed.
// WHY: .project-docs/decisions/2026-11-29-layout-switch.md
@MainActor
struct LayoutSwitchSettings: View {
    @ObservedObject var controller: LayoutSwitchController
    @State private var draft = ""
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
            return ("Add an English and a Russian layout",
                    "System Settings → Keyboard → Input Sources. Switch works between these two.")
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
                MacRow(title: "Take a change back",
                       subtitle: "Press Backspace right after a word is retyped, while the island shows the layout. "
                           + "The word and the layout return as they were.") { EmptyView() } trailing: {
                    LayoutSwitchKeys(keys: ["⌫"])
                }
                MacRowSeparator()
                MacRow(title: "Turn the last word by hand",
                       subtitle: recording
                           ? "Press the new shortcut: a key with Option, Control or Command. Esc cancels."
                           : (refused ? "That one can't be used: it needs Option, Control or Command, and Option-Y and Option-N answer Switch's question."
                              : "For a word Switch left alone. The same keys take a change back at any time.")) {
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

            // Trial build: counts of key presses by step, no keys and no text.
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                Text(controller.diagnostics())
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .textSelection(.enabled)
                    .padding(.top, 8)
            }

            MacGroupTitle(title: "Left as typed")
                .padding(.top, 18)
            MacCard {
                if let suggestion = controller.suggestion?.typed {
                    MacRow(title: "You took “\(suggestion)” back twice",
                           subtitle: "Leave it as typed from now on?") { EmptyView() } trailing: {
                        HStack(spacing: 8) {
                            MacButton(title: "Not now", style: .ghost) { controller.answerSuggestion(false) }
                            MacButton(title: "Always leave", style: .primary) { controller.answerSuggestion(true) }
                        }
                        .fixedSize()
                    }
                    MacRowSeparator()
                }
                ForEach(controller.exceptions, id: \.self) { word in
                    MacRow(title: word) { EmptyView() } trailing: {
                        MacButton(title: "Remove", style: .ghost) { controller.removeException(word) }.fixedSize()
                    }
                    MacRowSeparator()
                }
                MacRow(title: "Add a word", subtitle: "Exactly as you type it. Switch never retypes it.") {
                    EmptyView()
                } trailing: {
                    HStack(spacing: 8) {
                        MacField(placeholder: "Word", text: $draft)
                            .frame(width: 150)
                            .onSubmit(add)
                        MacButton(title: "Add", isEnabled: !draft.trimmingCharacters(in: .whitespaces).isEmpty,
                                  action: add)
                    }
                    .fixedSize()
                }
            }
        }
        .onAppear { controller.retryIfNeeded() }
        .onDisappear { stopRecording() }
    }

    /// The next key press in the Settings window becomes the shortcut.
    private func startRecording() {
        refused = false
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
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func add() {
        controller.addException(draft)
        draft = ""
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
