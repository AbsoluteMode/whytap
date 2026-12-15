import SwiftUI

extension OnDeviceCardPresentation {
    static func textModel(_ model: LocalTextModel, installed: Bool, progress: Double? = nil,
                          timeLeft: OnDeviceSpeechTimeLeft = .estimating, message: String? = nil,
                          inUse: Bool = false) -> Self {
        if let message {
            return Self(stage: .failed, title: installed ? "Couldn't remove \(model.name)" : "The download didn't finish",
                        detail: message, action: installed ? "Remove" : "Download")
        }
        let size = ByteCountFormatter.string(fromByteCount: model.size, countStyle: .file)
        if let progress {
            if progress >= 1 {
                return Self(stage: .preparing, title: "Preparing \(model.name)",
                            detail: "Checking the download. You can leave this tab.",
                            action: "Cancel", fraction: 0, accessibilityValue: "Checking the download")
            }
            return .downloading(progress, name: model.name, size: size, timeLeft: timeLeft)
        }
        if installed {
            return Self(stage: .ready, title: "\(model.name) is on this Mac",
                        detail: inUse ? "Works offline. Choose another model before removing it."
                            : "Works offline. Choose \(model.name) in Models → LLM.",
                        action: "Remove")
        }
        return Self(stage: .notDownloaded, title: "Process text without a key",
                    detail: "Edit text, translate and write meeting notes on this Mac. \(model.name), \(size).",
                    action: "Download")
    }
}

/// Storage only. Selection belongs to the existing model menus.
// WHY: .project-docs/decisions/2026-12-15-local-text.md
@MainActor
struct LocalTextModelCard: View {
    @ObservedObject var viewModel: APIAndModelsViewModel
    @ObservedObject var download: LocalTextDownload
    @ObservedObject private var agent = AgentProviderStore.shared
    @State private var confirmRemoval = false

    private var inUse: Bool {
        agent.activeProvider == .native || viewModel.featuresUsing(.thisMac).contains { $0.mode == .llm }
    }

    var body: some View {
        let presentation = OnDeviceCardPresentation.textModel(
            .current, installed: download.installed, progress: download.progress,
            timeLeft: download.timeLeft, message: download.message, inUse: inUse
        )
        OnDeviceModelCard(presentation: presentation) {
            if download.progress != nil {
                MacButton(title: presentation.action) { download.cancel() }
            } else if download.installed {
                MacButton(title: presentation.action, style: .danger, isEnabled: !inUse) { confirmRemoval = true }
                    .help(inUse ? "Choose another model for the features using it before removing." : "Remove the downloaded text model.")
                    .confirmationDialog("Remove \(LocalTextModel.current.name) from this Mac?", isPresented: $confirmRemoval) {
                        Button("Remove", role: .destructive) {
                            if !inUse { download.remove() }
                        }
                    }
            } else {
                MacButton(title: presentation.action, style: .primary) { download.download() }
            }
        }
    }
}
