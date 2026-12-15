import SwiftUI

/// Storage only. Selection belongs to the existing model menus.
@MainActor
struct LocalTextDownloadRow: View {
    @ObservedObject var viewModel: APIAndModelsViewModel
    @ObservedObject var download: LocalTextDownload
    @ObservedObject private var agent = AgentProviderStore.shared
    @State private var confirmRemoval = false

    private var inUse: Bool {
        agent.activeProvider == .native || viewModel.featuresUsing(.thisMac).contains { $0.mode == .llm }
    }

    private var detail: String {
        if let message = download.message { return message }
        let size = ByteCountFormatter.string(fromByteCount: LocalTextModel.current.size, countStyle: .file)
        if let progress = download.progress {
            return progress >= 1 ? "Checking download…" : "\(Int(progress * 100))% of \(size)"
        }
        if download.installed {
            return inUse ? "\(size) · In use" : "\(size) · Available in the LLM menu"
        }
        return "\(size) · Download to add it to the LLM menu"
    }

    var body: some View {
        VStack(spacing: 0) {
            MacRowSeparator()
            HStack(spacing: 12) {
                Label("On this Mac", systemImage: "laptopcomputer")
                    .font(.system(size: 12))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .frame(width: 116, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(LocalTextModel.current.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(MacSettingsTheme.text)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(MacSettingsTheme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let progress = download.progress {
                        ProgressView(value: progress).accessibilityLabel("Text model download")
                    }
                }
                Spacer(minLength: 0)
                if download.progress != nil {
                    MacButton(title: "Cancel") { download.cancel() }
                } else if download.installed {
                    MacButton(title: "Remove", style: .danger, isEnabled: !inUse) { confirmRemoval = true }
                        .help(inUse ? "Choose another model for the features using it before removing." : "Remove the downloaded text model.")
                        .confirmationDialog("Remove \(LocalTextModel.current.name) from this Mac?", isPresented: $confirmRemoval) {
                            Button("Remove", role: .destructive) {
                                if !inUse { download.remove() }
                            }
                        }
                } else {
                    MacButton(title: "Download", style: .primary) { download.download() }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }
}
