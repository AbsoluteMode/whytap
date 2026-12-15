import SwiftUI

@MainActor
struct LocalModeCard: View {
    @ObservedObject var speech: OnDeviceSpeechModelController
    @ObservedObject private var setup = LocalModeController.shared
    @ObservedObject private var routing = AIRoutingStore.shared
    @ObservedObject private var app = AppState.shared
    @State private var confirmRemoval = false

    private var size: String {
        ByteCountFormatter.string(fromByteCount: LocalTextModel.current.size, countStyle: .file)
    }

    private var detail: String {
        if let message = setup.message { return message }
        if setup.preparingSpeech { return "Preparing speech on this Mac…" }
        if let progress = setup.progress {
            if progress == 1 { return "Checking the text model…" }
            return "Downloading the text model · \(Int(progress * 100))% of \(size)"
        }
        if !LocalModeController.canSwitch(app) { return "Finish the current request or dismiss Retry to switch modes." }
        if routing.localMode { return "Turn off to resume your saved providers." }
        if setup.installed {
            return OnDeviceSpeechModelController.filesInPlace(speech.status)
                ? "Text model ready · \(size)"
                : "Text model ready. Turning on downloads \(OnDeviceSpeechModel.parakeetTdtV3.approximateSize) for speech."
        }
        return "Whytap chooses the model for this Mac. Download \(size) for text"
            + (OnDeviceSpeechModelController.filesInPlace(speech.status) ? "." : " plus \(OnDeviceSpeechModel.parakeetTdtV3.approximateSize) for speech.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 21))
                    .foregroundStyle(routing.localMode ? MacSettingsTheme.green : MacSettingsTheme.accent)
                    .frame(width: 44, height: 44)
                    .background(MacSettingsTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(routing.localMode ? "Local mode is on" : "Local mode")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MacSettingsTheme.text)
                    Text("Drop, text translation and Agent run on this Mac. Agent answers one request at a time and can edit selected text. No tools or screen access. Other features keep their providers.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if setup.progress != nil {
                    MacButton(title: "Cancel", isEnabled: !setup.preparingSpeech) { setup.cancel() }
                } else if routing.localMode {
                    MacButton(title: "Turn Off", isEnabled: LocalModeController.canSwitch(app)) { setup.disable() }
                } else {
                    MacButton(title: setup.installed ? "Turn On" : "Download & Enable", style: .primary,
                              isEnabled: LocalModeController.canSwitch(app)) { setup.enable(speech: speech) }
                }
            }
            if let progress = setup.progress, progress < 1 {
                ProgressView(value: progress).accessibilityLabel("Text model download")
            }
            HStack {
                Text(detail).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if !routing.localMode && setup.installed && setup.progress == nil {
                    MacButton(title: "Remove Text Model", style: .danger) { confirmRemoval = true }
                        .confirmationDialog("Remove the local text model?", isPresented: $confirmRemoval) {
                            Button("Remove", role: .destructive) { setup.remove() }
                        }
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(MacSettingsTheme.text2)
        .padding(16)
        .background(MacSettingsTheme.fieldBg, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(routing.localMode ? MacSettingsTheme.green.opacity(0.45) : MacSettingsTheme.sep)
        }
    }
}
