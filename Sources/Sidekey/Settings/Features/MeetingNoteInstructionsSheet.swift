import SwiftUI

@MainActor
struct MeetingNoteInstructionsSheet: View {
    private let instructions: MeetingNoteInstructions
    private let original: String
    @State private var draft: String
    @State private var hovered = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(instructions: MeetingNoteInstructions = .init()) {
        self.instructions = instructions
        original = instructions.text
        _draft = State(initialValue: original)
    }

    var body: some View {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let canSave = !value.isEmpty && value != original
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Note instructions")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(MacSettingsTheme.text)
                Text("Tell Whytap what to emphasize in future notes. The sections stay the same.")
                    .font(.system(size: 12))
                    .foregroundStyle(MacSettingsTheme.text2)
            }

            VStack(alignment: .leading, spacing: 9) {
                TextEditor(text: $draft)
                    .switchLayoutOnTyping()
                    .font(.system(size: 13.5))
                    .lineSpacing(3)
                    .foregroundStyle(MacSettingsTheme.text)
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .frame(height: 180)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 12)
                    .background(MacSettingsTheme.fieldBg, in: RoundedRectangle(cornerRadius: 9))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(focused ? MacSettingsTheme.accent :
                                          hovered ? MacSettingsTheme.text2 : MacSettingsTheme.switchBorder,
                                          lineWidth: 1)
                            .allowsHitTesting(false)
                        if focused {
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(MacSettingsTheme.accent.opacity(0.25), lineWidth: 3)
                                .padding(-1)
                                .allowsHitTesting(false)
                        }
                    }
                    .onHover { hovered = $0 }
                    .onTapGesture { focused = true }
                    .accessibilityLabel("Note instructions")

                Text(value.isEmpty
                     ? "Enter instructions or restore the default."
                     : "Saved on this Mac. Your notes provider receives this text when it writes a note.")
                    .font(.system(size: 12))
                    .foregroundStyle(value.isEmpty ? MacSettingsTheme.red : MacSettingsTheme.text2)
            }

            HStack(spacing: 10) {
                MacButton(title: "Restore default", style: .ghost, isEnabled: value != MeetingNoteInstructions.standard) {
                    draft = MeetingNoteInstructions.standard
                    focused = true
                }
                Spacer()
                MacButton(title: "Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                MacButton(title: "Save", style: canSave ? .primary : .default, isEnabled: canSave) {
                    instructions.save(value)
                    dismiss()
                }
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(22)
        .frame(width: 560)
        .background(MacSettingsTheme.bgContent)
        .onAppear { focused = true }
    }
}
