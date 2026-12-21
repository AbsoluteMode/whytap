import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Generate the files once, from the note being read. Neither the separate
/// transcript nor the user's writing instructions enter the export pipeline.
struct MeetingDownload: Equatable, Sendable {
    enum Format: String, CaseIterable {
        case html = "HTML"
        case markdown = "Markdown"

        var type: UTType {
            switch self {
            case .html: return .html
            case .markdown: return UTType(filenameExtension: "md") ?? .plainText
            }
        }
    }

    private let payload: MeetingSharePayload
    let html: String
    var markdown: String { payload.markdown }

    init?(_ source: String) {
        let note = MeetingExportSource(source)
        let markdown = MeetingShareMarkdownFormatter.format(note, layout: .download)
        guard let payload = MeetingSharePayload(markdown: markdown) else { return nil }
        self.payload = payload
        html = MeetingHTML.render(note)
    }

    func fileName(_ format: Format) -> String {
        switch format {
        case .html: return (payload.attachmentFileName as NSString).deletingPathExtension + ".html"
        case .markdown: return payload.attachmentFileName
        }
    }

    func contents(_ format: Format) -> String { format == .html ? html : markdown }
}

/// The same bytes back the preview and macOS's Save sheet.
struct MeetingDownloadFile: FileDocument {
    static var readableContentTypes: [UTType] { MeetingDownload.Format.allCases.map(\.type) }
    let bytes: Data

    init(_ download: MeetingDownload, format: MeetingDownload.Format) {
        bytes = Data(download.contents(format).utf8)
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        bytes = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

/// A peek never takes keyboard focus. A click keeps the preview open for
/// keyboard navigation or scrolling. Leaving the button for the sheet is safe.
@MainActor
final class MeetingDownloadMenu: ObservableObject {
    enum Presentation { case closed, hovering, pinned }
    @Published private(set) var presentation = Presentation.closed
    @Published private(set) var download: MeetingDownload?
    @Published var format = MeetingDownload.Format.html
    private var overButton = false
    private var overPanel = false
    private var pending: Task<Void, Never>?

    func hover(button: Bool, inside: Bool, source: String) {
        if button { overButton = inside } else { overPanel = inside }
        pending?.cancel()
        guard presentation != .pinned else { return }
        let open = overButton || overPanel
        if open && presentation != .closed { return }
        if !open && presentation == .closed { return }
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(open ? 180 : 240)) } catch { return }
            if open { self?.show(source, pinned: false) } else { self?.dismiss() }
        }
    }

    func toggle(_ source: String) {
        if presentation == .pinned { dismiss() } else { show(source, pinned: true) }
    }

    func pin() {
        pending?.cancel()
        if download != nil { presentation = .pinned }
    }

    func dismiss() {
        pending?.cancel()
        overButton = false
        overPanel = false
        presentation = .closed
        download = nil
        format = .html
    }

    private func show(_ source: String, pinned: Bool) {
        pending?.cancel()
        if download == nil { download = MeetingDownload(source) }
        guard download != nil else { return }
        presentation = pinned ? .pinned : .hovering
    }
}

struct MeetingDownloadPreview: View {
    @ObservedObject var menu: MeetingDownloadMenu
    let download: MeetingDownload
    @FocusState private var activeFormat: MeetingDownload.Format?
    @FocusState private var closeFocused: Bool
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(MeetingDownload.Format.allCases, id: \.self) { format in
                    let selected = format == menu.format
                    Button {
                        menu.pin()
                        menu.format = format
                        failed = false
                    } label: {
                        Text(format.rawValue)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(selected ? MacSettingsTheme.text : MacSettingsTheme.text2)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                    }
                    .buttonStyle(MacButtonInteractionStyle(background: selected ? MacSettingsTheme.controlBg : .clear,
                                                           focused: activeFormat == format))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .focused($activeFormat, equals: format)
                }
                Spacer(minLength: 0)
                Button { menu.dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 26, height: 26)
                        .foregroundStyle(MacSettingsTheme.text2)
                }
                .buttonStyle(MacButtonInteractionStyle(focused: closeFocused))
                .focused($closeFocused)
                .help("Close preview (Esc)")
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close preview")
            }
            .padding(10)
            Divider()
            Group {
                if menu.format == .html {
                    MeetingHTMLPreview(html: download.html)
                        .accessibilityLabel("HTML preview")
                } else {
                    ScrollView {
                        Text(verbatim: download.markdown)
                            .font(.system(size: 12, design: .monospaced))
                            .lineSpacing(3)
                            .foregroundStyle(MacSettingsTheme.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                let paper = menu.format == .html ? Color(nsColor: .textBackgroundColor) : MacSettingsTheme.bgCard
                LinearGradient(colors: [paper.opacity(0), paper], startPoint: .top, endPoint: .bottom)
                    .frame(height: 15)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            Divider()
            HStack(spacing: 12) {
                Text(failed ? "Couldn’t save. Try again." : download.fileName(menu.format))
                    .font(.system(size: 12))
                    .foregroundStyle(failed ? MacSettingsTheme.red : MacSettingsTheme.text2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                MacButton(title: "Save…", style: .primary) {
                    menu.pin()
                    failed = false
                    saving = true
                }
                .fixedSize()
            }
            .padding(12)
        }
        .background(MacSettingsTheme.bgCard)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(MacSettingsTheme.sep, lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.16), radius: 16, y: 6)
        .fileExporter(isPresented: $saving, document: MeetingDownloadFile(download, format: menu.format),
                      contentType: menu.format.type, defaultFilename: download.fileName(menu.format)) { result in
            switch result {
            case .success: menu.dismiss()
            case .failure(let error):
                failed = (error as? CocoaError)?.code != .userCancelled
            }
        }
        .onChange(of: menu.presentation, initial: true) {
            if menu.presentation == .pinned { activeFormat = menu.format }
        }
    }
}

/// Read only. No script, persistence, browsing or remote content. The static
/// file also carries its own content policy for opening outside Whytap.
private struct MeetingHTMLPreview: View {
    enum Phase { case loading, ready, failed }
    let html: String
    @State private var phase = Phase.loading

    var body: some View {
        HTMLPage(html: html, phase: $phase)
            .overlay {
                if phase != .ready {
                    MacSettingsTheme.bgCard
                    if phase == .loading {
                        ProgressView().controlSize(.small).accessibilityLabel("Loading preview")
                    } else {
                        Text("Preview unavailable. You can still save the file.")
                            .font(.system(size: 13))
                            .foregroundStyle(MacSettingsTheme.text2)
                            .multilineTextAlignment(.center)
                            .padding(24)
                    }
                }
            }
    }
}

private struct HTMLPage: NSViewRepresentable {
    let html: String
    @Binding var phase: MeetingHTMLPreview.Phase

    func makeCoordinator() -> Coordinator { Coordinator(phase: $phase) }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let phase: Binding<MeetingHTMLPreview.Phase>
        init(phase: Binding<MeetingHTMLPreview.Phase>) { self.phase = phase }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // Navigation can finish before WebKit draws its first frame. Wait for
            // a screen update using a single pixel of the blank page margin.
            let config = WKSnapshotConfiguration()
            config.afterScreenUpdates = true
            config.rect = CGRect(x: 0, y: 0, width: 1, height: 1)
            webView.takeSnapshot(with: config) { [weak self] _, _ in
                guard let self, phase.wrappedValue == .loading else { return }
                phase.wrappedValue = .ready
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            phase.wrappedValue = .failed
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            phase.wrappedValue = .failed
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            phase.wrappedValue = .failed
        }
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.underPageBackgroundColor = .textBackgroundColor
        view.navigationDelegate = context.coordinator
        view.pageZoom = 0.77
        view.loadHTMLString(html, baseURL: nil)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}
}
