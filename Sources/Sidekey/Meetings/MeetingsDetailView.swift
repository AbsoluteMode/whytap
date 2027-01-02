import AppKit
import Foundation
import SwiftUI
import os.log

/// Detail pane of the Notes surface. Renders the meeting protocol **natively**
/// (SwiftUI `MeetingNoteView`) instead of a BlockNote WKWebView — styled like
/// the rest of Settings. Two tabs share one renderer:
///
/// - **Note** (default) — the LLM summary markdown stored in
///   `note.markdown` (transcript section stripped upstream). Editable via an
///   inline markdown editor (Edit -> type -> Done); Done persists through the
///   same `MeetingsEditBridge` -> `saveNoteEdit` path the webview used.
/// - **Transcribe** — the diarised transcript formatted via
///   `TranscriptMarkdownFormatter`. Read-only. Meetings recorded before
///   transcript persistence shipped have no local transcript, so the tab is
///   disabled and a placeholder shows.
///
/// The `[Note] [Transcribe]` control lives in the SwiftUI top bar; this view
/// exposes `showTab(_:)` and reports state via `onTabState`. The public API is
/// unchanged from the old WKWebView version so `MeetingsContentController`
/// (Settings + standalone) and the coordinator are untouched.
@MainActor
final class MeetingsDetailView: NSView {

    private static let log = OSLog(subsystem: "com.sidekey.meetings", category: "detail-view")

    enum Tab: Int {
        case note = 0
        case transcribe = 1
    }

    /// Notifies the host (SwiftUI top bar) when the active tab or transcript
    /// availability changes, so the segmented control stays in sync.
    var onTabState: ((_ current: Int, _ transcribeEnabled: Bool) -> Void)?

    var onEditingFinished: (() -> Void)?
    var onDiscardFailedEdit: ((UUID) -> Void)?

    func didSaveEdit(_ event: MeetingsEditBridge.EditEvent, result: MeetingsEditBridge.SaveResult) {
        guard model.currentMeetingId == event.meetingId else { return }
        model.acknowledge(result, base: event.clientVersion)
    }

    private let model: MeetingDetailModel
    private weak var editBridge: MeetingsEditBridge?

    private(set) var currentTab: Tab = .note
    var currentMeetingId: UUID? { model.currentMeetingId }
    var todoStore: PlannerStore? {
        get { model.todoStore }
        set { model.todoStore = newValue }
    }

    /// True while either editor is open — the host skips
    /// background reloads so an in-progress edit isn't stomped.
    var isEditing: Bool { model.isEditing || model.taskEdit != nil }

    func attachTaskSaver(_ save: @escaping MeetingDetailModel.TaskSaver) {
        model.onSaveTask = save
    }
    /// What the Note tab says when the meeting has no note to show.
    var unavailableMessage: String? { model.unavailableMessage }
    /// The button under that message, when there is one.
    var offeredNotesAction: NotesAction? { model.onRetryNotes == nil ? nil : model.notesAction }
    func performNotesAction() { model.onRetryNotes?() }

    /// `bundleURL` / `bundleAccessRoot` are retained in the signature so the
    /// `MeetingsContentController` call site is untouched during the BlockNote
    /// retirement; the native renderer ignores them.
    init(
        bundleURL: URL?,
        bundleAccessRoot: URL?,
        meetingSharePresenter: @escaping @MainActor (MeetingSharePayload) -> Void = MeetingSharePresenter.present
    ) {
        self.model = MeetingDetailModel(
            meetingSharePresenter: meetingSharePresenter
        )
        super.init(frame: .zero)
        _ = bundleURL
        _ = bundleAccessRoot

        // Done in the editor forwards the new markdown to the edit bridge,
        // which debounces + persists through the coordinator (local store) —
        // the same path the old BlockNote webview used.
        model.onEditingFinished = { [weak self] in self?.onEditingFinished?() }
        model.onDiscardFailedEdit = { [weak self] id in
            self?.editBridge?.discardEdit(for: id)
            self?.onDiscardFailedEdit?(id)
        }
        model.onSave = { [weak self] markdown, version in
            self?.editBridge?.submitEdit(markdown: markdown, clientVersion: version)
        }

        let host = NSHostingView(rootView: MeetingDetailContentView(model: model))
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("MeetingsDetailView only supports programmatic init.")
    }

    // MARK: - Public API

    /// Load both tabs for a meeting. The Note tab is selected by default on
    /// every fresh load. `transcript == nil` disables the Transcribe tab and
    /// primes the placeholder. `version` is the note's known stored version,
    /// sent with edits so `saveNoteEdit` PUTs against the right base.
    func loadMeeting(
        id: UUID,
        noteMarkdown: String,
        transcript: [TranscriptSegment]?,
        version: Int = 1,
        preservingTab: Bool = false
    ) async {
        let previousTab = currentTab
        let failed = editBridge?.failedEdit(for: id)
        let noteMarkdown = failed?.event.markdown ?? noteMarkdown
        let noteBlocks = MeetingNoteMarkdownParser.parse(noteMarkdown)

        let transcriptBlocks: [NoteBlock]
        let hasTranscript: Bool
        if let transcript, !transcript.isEmpty {
            let markdown = TranscriptMarkdownFormatter.format(transcript)
            transcriptBlocks = MeetingNoteMarkdownParser.parse(markdown)
            hasTranscript = true
        } else {
            transcriptBlocks = []
            hasTranscript = false
        }

        editBridge?.attachMeeting(id: id)
        model.load(
            id: id,
            noteMarkdown: noteMarkdown,
            noteBlocks: noteBlocks,
            transcriptBlocks: transcriptBlocks,
            hasTranscript: hasTranscript,
            version: failed?.event.clientVersion ?? version,
            transcriptCopyText: transcript.map(TranscriptMarkdownFormatter.plainText) ?? ""
        )
        model.saveIssue = failed?.message
        showTab(preservingTab ? previousTab : .note)
    }

    /// Selects a meeting whose note is not available yet (or failed to load).
    /// This is deliberately a real model transition, not just an overlay: the
    /// previous meeting id/content/edit target must be cleared immediately or a
    /// failed in-flight row appears to open the previously viewed meeting.
    ///
    /// `transcript` is a transcript kept while the note is missing: the
    /// Transcript tab then works although the Note tab shows `message`.
    /// `onRetryNotes` adds a Retry notes button under the message.
    func loadUnavailableMeeting(
        id: UUID, message: String, isLoading: Bool = false,
        transcript: [TranscriptSegment]? = nil, onRetryNotes: (() -> Void)? = nil,
        notesAction: NotesAction = .retryNotes,
        audio: MeetingAudioRecovery? = nil,
        preservingTab: Bool = false
    ) {
        // A background refresh must not pull a reader off the Transcript tab.
        let keepTranscriptTab = preservingTab && currentTab == .transcribe
            && currentMeetingId == id && transcript?.isEmpty == false
        editBridge?.attachMeeting(id: id)
        model.loadUnavailable(id: id, message: message, isLoading: isLoading)
        if let transcript, !transcript.isEmpty {
            model.attachKeptTranscript(
                blocks: MeetingNoteMarkdownParser.parse(TranscriptMarkdownFormatter.format(transcript)),
                copyText: TranscriptMarkdownFormatter.plainText(transcript)
            )
        }
        model.onRetryNotes = onRetryNotes
        model.notesAction = notesAction
        model.audioRecovery = audio
        model.exportMessage = nil
        switchTo(keepTranscriptTab ? .transcribe : .note)
    }

    /// What the button under a missing note does. A failed note is retried;
    /// a meeting stored without a notes model has its notes made for the
    /// first time, which is not an error.
    enum NotesAction: Equatable {
        case retryNotes
        case retryTranscription
        case makeNotes

        var title: String {
            switch self {
            case .retryTranscription: "Retry transcription"
            case .makeNotes: "Make notes"
            case .retryNotes: "Retry notes"
            }
        }
        var help: String {
            if self == .retryTranscription { return "Transcribe the saved recording" }
            return self == .makeNotes ? "Make the notes from the saved transcript"
                : "Write the notes again from the saved transcript"
        }
        /// A calm document for a meeting without notes; a warning for a failure.
        var symbol: String { self == .makeNotes ? "doc.text" : "waveform.badge.exclamationmark" }
    }

    /// Wire the edit bridge so Done-in-editor persists. Stored weakly — the
    /// coordinator owns the bridge for the controller's lifetime.
    func attachEditBridge(_ bridge: MeetingsEditBridge) {
        editBridge = bridge
    }

    // MARK: - Tab switching

    /// Switch tabs from the top bar. Falls back to Note if Transcribe is
    /// requested but unavailable for the current meeting.
    func showTab(_ tab: Tab) {
        if tab == .transcribe && !model.hasTranscript {
            switchTo(.note)
            return
        }
        switchTo(tab)
    }

    private func switchTo(_ tab: Tab) {
        currentTab = tab
        model.activeTab = tab
        let wasEditing = isEditing
        onTabState?(tab.rawValue, model.hasTranscript)
        if wasEditing { model.cancelEdit() }
    }
}

// MARK: - Model

/// Holds the parsed blocks + raw markdown for both tabs, which tab is active,
/// and the edit state for the Note tab.
@MainActor
final class MeetingDetailModel: ObservableObject {
    @Published var todoStore: PlannerStore?
    @Published var noteBlocks: [NoteBlock] = []
    @Published var transcriptBlocks: [NoteBlock] = []
    @Published var hasTranscript = false
    @Published var activeTab: MeetingsDetailView.Tab = .note
    @Published var isEditing = false
    @Published var taskEdit: MeetingTaskEdit?
    typealias TaskSaver = (UUID, MeetingTask, MeetingTask) async throws -> (markdown: String, version: Int)?
    var onSaveTask: TaskSaver?
    @Published private(set) var currentMeetingId: UUID?
    @Published private(set) var unavailableMessage: String?
    @Published private(set) var unavailableIsLoading = false

    /// Structured protocol when the note is in the canonical schema; nil for
    /// legacy / freely-edited notes (which fall back to the generic renderer).
    @Published private(set) var noteProtocol: MeetingProtocol?

    /// Full transcript as plain text, including speaker labels and timestamps.
    private(set) var transcriptCopyText = ""
    @Published private(set) var transcriptCopied = false
    /// Raw note markdown — the source the editor edits and the renderer parses.
    private(set) var noteMarkdown = ""
    private(set) var version = 1
    @Published var saveIssue: String?
    var onDiscardFailedEdit: ((UUID) -> Void)?

    func acknowledge(_ result: MeetingsEditBridge.SaveResult, base: Int) {
        switch result {
        case .failed(let message): saveIssue = message
        case .deleted: saveIssue = nil
        case .saved(let savedVersion):
            saveIssue = nil
            // A concurrent continuation needs the full merged snapshot.
            if savedVersion - 1 == base { version = savedVersion }
        }
    }

    func cancelFromEditor() {
        if saveIssue != nil, let id = currentMeetingId {
            saveIssue = nil
            cancelEdit()
            onDiscardFailedEdit?(id)
        } else {
            cancelEdit()
        }
    }

    /// Called on Done with the edited markdown + base version. Wired by
    /// `MeetingsDetailView` to the edit bridge.
    var onSave: ((_ markdown: String, _ version: Int) -> Void)?
    var onEditingFinished: (() -> Void)?
    /// Set while a meeting without a note can have its notes written again.
    @Published var onRetryNotes: (() -> Void)?
    @Published var audioRecovery: MeetingAudioRecovery?
    @Published var exportMessage: String?
    @Published var notesAction: MeetingsDetailView.NotesAction = .retryNotes

    private let meetingSharePresenter: @MainActor (MeetingSharePayload) -> Void

    init(
        meetingSharePresenter: @escaping @MainActor (MeetingSharePayload) -> Void = MeetingSharePresenter.present
    ) {
        self.meetingSharePresenter = meetingSharePresenter
    }

    func load(
        id: UUID,
        noteMarkdown: String,
        noteBlocks: [NoteBlock],
        transcriptBlocks: [NoteBlock],
        hasTranscript: Bool,
        version: Int,
        transcriptCopyText: String = ""
    ) {
        currentMeetingId = id
        saveIssue = nil
        unavailableMessage = nil
        unavailableIsLoading = false
        onRetryNotes = nil
        notesAction = .retryNotes
        self.noteMarkdown = noteMarkdown
        self.noteBlocks = noteBlocks
        self.noteProtocol = MeetingProtocolParser.parse(noteMarkdown)
        self.transcriptCopyText = hasTranscript ? transcriptCopyText : ""
        transcriptCopied = false
        self.transcriptBlocks = transcriptBlocks
        self.hasTranscript = hasTranscript
        self.version = version
        activeTab = .note
        isEditing = false
        taskEdit = nil
    }

    /// Replaces every user-visible field when the selected meeting has no note.
    /// Keeping the old blocks around would make the new row render stale content
    /// and, worse, leave edits attached to the previous meeting id.
    func loadUnavailable(id: UUID, message: String, isLoading: Bool = false) {
        currentMeetingId = id
        saveIssue = nil
        unavailableMessage = message
        unavailableIsLoading = isLoading
        noteMarkdown = ""
        noteBlocks = []
        noteProtocol = nil
        transcriptBlocks = []
        transcriptCopyText = ""
        transcriptCopied = false
        hasTranscript = false
        version = 1
        activeTab = .note
        isEditing = false
        taskEdit = nil
        onRetryNotes = nil
        notesAction = .retryNotes
    }

    /// The transcript of a meeting whose note is missing. The note fields
    /// stay empty, so nothing here can be edited or shared as a note.
    func attachKeptTranscript(blocks: [NoteBlock], copyText: String) {
        transcriptBlocks = blocks
        transcriptCopyText = copyText
        hasTranscript = !blocks.isEmpty
    }

    /// Commit an edit: re-render locally for an instant update, then persist.
    func commitEdit(_ draft: String) {
        let markdown = MeetingProtocolParser.preservingTaskIDs(in: draft, from: noteMarkdown)
        noteMarkdown = markdown
        noteBlocks = MeetingNoteMarkdownParser.parse(markdown)
        noteProtocol = MeetingProtocolParser.parse(markdown)
        isEditing = false
        saveIssue = nil
        onSave?(markdown, version)
        onEditingFinished?()
    }

    func cancelEdit() {
        isEditing = false
        taskEdit = nil
        onEditingFinished?()
    }

    func saveTaskEdit() async {
        guard let edit = taskEdit, !edit.saving, let updated = edit.updated,
              let id = currentMeetingId, let onSaveTask else { return }
        guard updated != edit.original else { cancelEdit(); return }
        edit.saving = true
        defer { edit.saving = false }
        do {
            let saved = try await onSaveTask(id, edit.original, updated)
            guard taskEdit === edit, currentMeetingId == id else { return }
            guard let saved else {
                edit.error = "The task changed. Cancel and reopen it to edit the latest version."
                return
            }
            version = saved.version
            noteMarkdown = NoteMarkdownStripper.stripTranscript(saved.markdown)
            noteBlocks = MeetingNoteMarkdownParser.parse(noteMarkdown)
            noteProtocol = MeetingProtocolParser.parse(noteMarkdown)
            taskEdit = nil
            onEditingFinished?()
        } catch {
            edit.error = "Couldn’t save the task. Try again."
        }
    }

    func copyTranscript(to pasteboard: NSPasteboard = .general) {
        guard hasTranscript, !transcriptCopyText.isEmpty else { return }
        pasteboard.clearContents()
        transcriptCopied = pasteboard.setString(transcriptCopyText, forType: .string)
    }

    var hasNoteContent: Bool {
        guard let note = noteProtocol, !note.hasAdditionalContent else { return !noteBlocks.isEmpty }
        return !note.name.isEmpty || !note.description.isEmpty || !note.tasks.isEmpty
            || !note.decisions.isEmpty || !note.other.isEmpty
    }

    func shareCurrentNote() {
        let markdown = MeetingShareMarkdownFormatter.format(noteMarkdown: noteMarkdown)
        guard let payload = MeetingSharePayload(markdown: markdown) else { return }
        meetingSharePresenter(payload)
    }
}

// MARK: - SwiftUI content

struct MeetingDetailContentView: View {
    @ObservedObject var model: MeetingDetailModel
    @State private var draft = ""
    @State private var editingInstructions = false
    @StateObject private var menu = MeetingDownloadMenu()
    @FocusState private var focused: Action?
    private enum Action { case instructions, edit, share, download }
    private static let toolbarInset: CGFloat = 12

    var body: some View {
        Group {
            // A meeting without a note can still have its transcript: the
            // message owns the Note tab only.
            if let message = model.unavailableMessage, model.activeTab == .note || !model.hasTranscript {
                unavailable(message)
            } else if model.activeTab == .transcribe && !model.hasTranscript {
                placeholder
            } else if model.activeTab == .note && model.isEditing {
                editor
            } else {
                reader
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top) {
            if let issue = model.saveIssue, model.activeTab == .note {
                Text(issue).font(.callout).foregroundStyle(.red).padding(.horizontal, 16)
            }
        }
    }

    private func unavailable(_ message: String) -> some View {
        VStack(spacing: 10) {
            if model.unavailableIsLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: model.notesAction.symbol)
                    .font(.system(size: 24, weight: .regular))
                    .foregroundStyle(MacSettingsTheme.text2)
            }
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(MacSettingsTheme.text2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 10) {
                if let audio = model.audioRecovery {
                    MacButton(title: "Save audio…") {
                        let id = model.currentMeetingId
                        audio.export { success in
                            guard model.currentMeetingId == id else { return }
                            model.exportMessage = success ? "Audio saved." : "Couldn’t save the recording. Check the file and free space."
                        }
                    }
                }
                if let retry = model.onRetryNotes {
                    MacButton(title: model.notesAction.title, style: .primary, action: retry)
                        .help(model.notesAction.help)
                }
            }.padding(.top, 4)
            if let message = model.exportMessage { Text(message).font(.caption) }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var noteBody: some View {
        if model.activeTab == .note, let note = model.noteProtocol {
            // Canonical structured protocol -> rich structured render.
            MeetingProtocolView(
                note: note,
                model: model
            )
        } else {
            // Transcript, or legacy / freely-edited note -> generic markdown.
            MeetingNoteView(
                blocks: model.activeTab == .note ? model.noteBlocks : model.transcriptBlocks
            )
        }
    }

    private var reader: some View {
        VStack(spacing: 0) {
            if model.activeTab == .note {
                noteToolbar
            } else if model.hasTranscript {
                transcriptToolbar
            }
            noteBody
                // Keep the gap outside the scroll view but inside the preview's hover area.
                .padding(.top, Self.toolbarInset)
                .opacity(menu.download == nil ? 1 : 0.32)
                .accessibilityHidden(menu.presentation == .pinned)
                .overlay(alignment: .topTrailing) {
                    if let download = menu.download, model.activeTab == .note {
                        if menu.presentation == .pinned {
                            Color.clear.contentShape(Rectangle()).onTapGesture { menu.dismiss() }
                        }
                        MeetingDownloadPreview(menu: menu, download: download)
                            .frame(maxWidth: 384, maxHeight: 432)
                            .padding(.top, Self.toolbarInset)
                            .padding(.bottom, 18)
                            .contentShape(Rectangle())
                            .onHover { menu.hover(button: false, inside: $0, source: model.noteMarkdown) }
                            .padding(.horizontal, MeetingProtocolView.inset)
                            .frame(maxWidth: MeetingProtocolView.columnWidth + 2 * MeetingProtocolView.inset,
                                   alignment: .trailing)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .onExitCommand {
                                menu.dismiss()
                                focused = .download
                            }
                    }
                }
        }
        .padding(.top, Self.toolbarInset)
        .onChange(of: model.currentMeetingId) { menu.dismiss() }
        .onChange(of: model.noteMarkdown) { menu.dismiss() }
        .onChange(of: model.activeTab) { menu.dismiss() }
        .onChange(of: model.taskEdit != nil) { menu.dismiss() }
        .onDisappear { menu.dismiss() }
        .sheet(isPresented: $editingInstructions) { MeetingNoteInstructionsSheet() }
    }

    private var transcriptToolbar: some View {
        HStack {
            Spacer(minLength: 0)
            Button { model.copyTranscript() } label: {
                Label(model.transcriptCopied ? "Copied" : "Copy transcript",
                      systemImage: model.transcriptCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MacSettingsTheme.text)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(MacSettingsTheme.controlBg))
            }
            .buttonStyle(.plain)
            .disabled(model.transcriptCopyText.isEmpty)
            .help("Copy the full transcript with speakers and timestamps")
        }
        .padding(.trailing, 16)
    }

    private var noteToolbar: some View {
        let canExport = model.taskEdit == nil && model.hasNoteContent
        return HStack(spacing: 4) {
            action(.instructions) {
                menu.dismiss()
                editingInstructions = true
            } label: {
                ViewThatFits(in: .horizontal) {
                    Label("Instructions", systemImage: "slider.horizontal.3").fixedSize()
                    Label("Note instructions", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
                }
            }
            .padding(.leading, -9)
            .help("Edit instructions for future notes")
            Spacer(minLength: 0)
            action(.edit, enabled: model.taskEdit == nil) {
                menu.dismiss()
                draft = MeetingProtocolParser.editableMarkdown(model.noteMarkdown)
                model.isEditing = true
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            action(.share, enabled: canExport) {
                menu.dismiss()
                model.shareCurrentNote()
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            action(.download, enabled: canExport) {
                menu.toggle(model.noteMarkdown)
            } label: {
                Label("Download", systemImage: "arrow.down.to.line")
            }
            .accessibilityValue(menu.download == nil ? "Collapsed" : "Expanded")
            .accessibilityHint("Preview and save as HTML or Markdown")
            .onHover { inside in
                if canExport { menu.hover(button: true, inside: inside, source: model.noteMarkdown) }
            }
        }
        .frame(maxWidth: MeetingProtocolView.columnWidth)
        .padding(.horizontal, MeetingProtocolView.inset)
        .frame(maxWidth: .infinity)
    }

    private func action<Content: View>(_ key: Action, enabled: Bool = true, perform: @escaping () -> Void,
                                       @ViewBuilder label: () -> Content) -> some View {
        let download = key == .download
        return Button(action: perform) {
            label()
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(MacSettingsTheme.text)
                .padding(.horizontal, 9)
                .frame(height: 28)
        }
        .buttonStyle(MacButtonInteractionStyle(
            background: download ? (menu.download == nil ? MacSettingsTheme.segBg : MacSettingsTheme.selection) : .clear,
            focused: focused == key, cornerRadius: 7))
        .focused($focused, equals: key)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.42)
    }

    private var editor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { model.cancelFromEditor() } label: {
                    Text("Cancel")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MacSettingsTheme.text2)
                }
                .buttonStyle(.plain)

                Spacer()

                Button { model.commitEdit(draft) } label: {
                    Text("Done")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(MacSettingsTheme.accentFill))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Rectangle().fill(MacSettingsTheme.sep).frame(height: 1)

            TextEditor(text: $draft)
                .switchLayoutOnTyping()
                .font(.system(size: 13.5, design: .monospaced))
                .foregroundStyle(MacSettingsTheme.text)
                .scrollContentBackground(.hidden)
                .lineSpacing(3)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
        }
    }

    private var placeholder: some View {
        Text("Transcript not available for meetings recorded before this update.")
            .font(.system(size: 13))
            .foregroundStyle(MacSettingsTheme.text2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private enum MeetingSharePresenter {
    @MainActor
    static func present(_ payload: MeetingSharePayload) {
        guard let anchor = NSApp.keyWindow?.contentView ?? NSApp.mainWindow?.contentView else {
            return
        }

        var items: [Any] = [payload.markdown as NSString]
        if let attachmentURL = try? MeetingShareAttachmentWriter.writeMarkdownAttachment(for: payload) {
            items.append(attachmentURL as NSURL)
        }

        let picker = NSSharingServicePicker(items: items)
        picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }
}
