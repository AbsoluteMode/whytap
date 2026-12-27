import AppKit
import SwiftUI

/// Proposals are separate from active connectors. The user reviews the exact
/// launch or access request before any code runs or a folder becomes readable.
// WHY: .project-docs/decisions/2026-12-23-agent-connectors.md
// WHY: .project-docs/decisions/2026-11-26-agent-sources.md
@MainActor
struct AgentSourcesSection: View {
    @ObservedObject var controller: SourcesController
    var allowActions = true
    @StateObject private var copier = PromptCopier(copy: FeaturesEnvironment.copyToClipboard)
    @State private var adding = false
    @State private var review: AgentConnectorProposal?

    static let footnote = "The Agent can search several connectors when you ask. Your model provider receives read results and may process tool descriptions during setup. API charges may apply."

    static let setupPrompt = """
    Help me connect a service or folder to Whytap Agent on this Mac. If I haven’t specified the source and what the Agent should be able to do, ask me first.

    Use the Whytap plugin. Check whytap_connectors_list for an existing connection or pending request. Reuse a suitable MCP server or prepare a custom one that Whytap can run directly. Limit access to what I requested. Set readOnlyHint only for read operations. Return short results with links or IDs.

    For Telegram downloads, use download_media(chat, message_id). If I request sending, support send_message(chat, text, reply_to?) and send_file(chat, path, caption?). Never mark either send operation as read-only.

    Call whytap_connector_propose with a name and one target. For a local server, use command with optional args and secretEnv arrays. For a remote server, use an HTTPS url and optional secretHeaders array. For a folder, use folder with its absolute path. Only pass credential names. Never put secrets in chat, arguments, URLs, files or the proposal.

    If the Whytap plugin is unavailable, pass the same JSON object on standard input to /Applications/Whytap.app/Contents/Helpers/whytap app propose-connector -

    Tell me what you proposed and how to review it in Whytap → Settings → Features → Agent → Connectors. I’ll enter any credentials there. New connectors start with read-only access. If I asked to send messages or files, show me how to choose Ask before sending. Give me a question to test the connection.
    """

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Connectors")
            MacCard {
                ForEach(controller.proposals) { proposal in
                    MacRow(title: proposal.name, subtitle: "Waiting for your review") {
                        MacButton(title: "Review…", style: .tinted) { review = proposal }
                            .fixedSize()
                            .accessibilityLabel("Review \(proposal.name)")
                    }
                    MacRowSeparator()
                }
                ForEach(controller.sources) { record in
                    SourceRow(controller: controller, record: record,
                              status: controller.statuses[record.id] ?? .off, allowActions: allowActions)
                    MacRowSeparator()
                }
                MacRow(title: "Web", subtitle: "Read public pages by URL. Search depends on your Agent model.") {
                    Image(systemName: "globe").foregroundStyle(MacSettingsTheme.text2)
                        .frame(width: 22).accessibilityHidden(true)
                } trailing: {
                    Text("Built in").font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
                }
                MacRowSeparator()
                MacRow(title: "Add directly", subtitle: "Email, calendars, chats, project tools, folders and MCP servers.") {
                    MacButton(title: "Add connector…", style: .primary) { adding = true }.fixedSize()
                }
                MacRowSeparator()
                MacRow(title: "Set up with Claude Code or Codex",
                       subtitle: "Paste the prompt into your coding agent and tell it what to connect.") {
                    MacButton(title: copier.copied ? "Copied" : "Copy prompt") {
                        copier.copy(Self.setupPrompt)
                    }.fixedSize()
                }
            }
            Text(Self.footnote)
                .font(.system(size: 11.5))
                .foregroundStyle(MacSettingsTheme.text3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6).padding(.top, 7)
            if let error = controller.error {
                Text(error).font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.red)
                    .padding(.horizontal, 6).padding(.top, 4)
            }
        }
        .task { controller.loadIfNeeded() }
        .onDisappear { copier.cancel() }
        .sheet(item: $review) { proposal in
            AgentConnectorReviewSheet(controller: controller, proposal: proposal) {
                // A slow connection can finish after a different review has opened.
                if review?.id == proposal.id { review = nil }
            }
        }
        .sheet(isPresented: $adding) {
            AddSourceSheet(controller: controller) { adding = false }
        }
    }
}

@MainActor
struct AgentConnectorReviewSheet: View {
    @ObservedObject var controller: SourcesController
    let proposal: AgentConnectorProposal
    let close: () -> Void
    @State private var connecting = false

    static func warning(for transport: SourceTransport) -> String {
        switch transport {
        case .stdio:
            return "This command runs on your Mac with your account’s permissions. Read-only access in Whytap does not restrict the program itself. Only run code you trust."
        case .http:
            return "Check the server address before connecting. This server will receive the credentials you enter and the Agent’s search queries."
        case .folder:
            return "The Agent can search this folder and send matching text to your selected model’s provider. Check the full path before granting access."
        }
    }

    var body: some View {
        let pending = controller.proposals.contains { $0.id == proposal.id }
        VStack(alignment: .leading, spacing: 14) {
            Text("Review connector")
                .font(.system(size: 17, weight: .semibold)).foregroundStyle(MacSettingsTheme.text)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: proposal.name).font(.system(size: 14, weight: .medium))
                    Text(verbatim: proposal.preview).font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(MacSettingsTheme.text)
                .padding(12)
            }
            .frame(minHeight: 120, maxHeight: 230)
            .background(MacSettingsTheme.bgCard, in: RoundedRectangle(cornerRadius: 9))
            MacBanner(tone: .warn, systemImage: "exclamationmark.triangle",
                      title: "The Agent starts with read-only access.",
                      text: Self.warning(for: proposal.draft.transport))
                .fixedSize(horizontal: false, vertical: true)
            if !connecting, let error = controller.error {
                Text(error).font(.system(size: 12)).foregroundStyle(MacSettingsTheme.red)
            } else if !connecting && !pending {
                Text("This request is no longer available.").foregroundStyle(MacSettingsTheme.text2)
            }
            HStack {
                if connecting {
                    ProgressView().controlSize(.small)
                    Text("Connecting…").foregroundStyle(MacSettingsTheme.text2)
                } else if pending {
                    MacButton(title: "Decline", style: .danger) {
                        controller.dismissProposal(proposal.id)
                        close()
                    }
                }
                Spacer()
                MacButton(title: connecting || !pending ? "Close" : "Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                if !connecting && pending {
                    MacButton(title: "Connect", style: .primary) {
                        connecting = true
                        Task {
                            if await controller.acceptProposal(proposal.id) != nil { close() }
                            connecting = false
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(MacSettingsTheme.bgContent)
    }
}

/// One access choice for the entire connector. Missing credentials can be
/// supplied here immediately after Connect, without opening another sheet.
@MainActor
struct SourceRow: View {
    @ObservedObject var controller: SourcesController
    let record: SourceRecord
    let status: SourceStatus
    var allowActions = true
    @State private var confirmRemove = false
    @State private var editCredentials = false
    @FocusState private var menuFocused: Bool

    static func symbol(_ kind: SourceKind) -> String {
        switch kind {
        case .github: return "chevron.left.forwardslash.chevron.right"
        case .jira: return "checklist"
        case .folder: return "folder"
        case .imported, .custom: return "server.rack"
        }
    }

    static func accessOptions(supportsSending: Bool) -> [MacPopup<SourceAccess>.Item] {
        var options: [MacPopup<SourceAccess>.Item] = [
            .init(value: .off, label: "Off"), .init(value: .readOnly, label: "Read only")
        ]
        if supportsSending {
            options.append(.init(value: .askBeforeSending, label: "Ask before sending"))
        }
        return options
    }

    static let sendingNote = "The Agent can read and download without asking. You confirm each message or file before it’s sent, even in Bypass mode."

    private var confirmationNote: String {
        guard allowActions else { return "Read only while “Allow file edits and commands” is off." }
        let item: String
        switch record.service {
        case .gmail: item = "outgoing email"
        case .slack: item = "outgoing message"
        case .linear, .jira: item = "new issue"
        case .notion: item = "new page"
        default: return Self.sendingNote
        }
        return "The Agent can read without asking. You confirm each \(item), even in Bypass mode."
    }

    private var needsValue: Bool {
        if case .needsValue = status { return true }
        return false
    }

    private var canCheck: Bool {
        record.access != .off && status != .connecting && !needsValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacRow(title: record.name, subtitle: subtitle) {
                Image(systemName: record.service?.settingsSymbol ?? Self.symbol(record.kind))
                    .font(.system(size: 14))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .frame(width: 22)
                    .accessibilityHidden(true)
            } trailing: {
                HStack(spacing: 6) {
                    if status == .connecting { ProgressView().controlSize(.small) }
                    MacPopup(items: Self.accessOptions(supportsSending: record.supportsSending),
                             selection: Binding(get: { record.access }, set: { access in
                                 guard access != record.access else { return }
                                 editCredentials = false
                                 Task { await controller.setAccess(access, id: record.id) }
                             }), minWidth: 105, maxWidth: 174, showsFeedback: true)
                        .accessibilityLabel("Access to \(record.name)")
                    actions
                }
            }
            if record.access == .askBeforeSending && record.supportsSending {
                Text(confirmationNote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
            if record.service == nil && (needsValue || editCredentials) {
                ConnectorCredentialFields(controller: controller, record: record, editing: $editCredentials)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(record.name), \(status.text)")
    }

    private var subtitle: String {
        let origin = record.importedFrom.map { "From \($0) · " } ?? ""
        if record.service != nil && needsValue {
            return "Sign-in required. Remove this connector and add it again."
        }
        if needsValue { return origin + "Credentials required" }
        return origin + status.text
    }

    private var actions: some View {
        Menu {
            Button("Check again") { Task { await controller.check(record.id) } }
                .disabled(!canCheck)
            if record.service == nil && !record.secretNames.isEmpty {
                Button("Change credentials…") { editCredentials = true }
                    .disabled(editCredentials)
            }
            Divider()
            Button("Remove…", role: .destructive) { confirmRemove = true }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(MacSettingsTheme.text2)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(MacButtonInteractionStyle(focused: menuFocused))
        .menuIndicator(.hidden)
        .fixedSize()
        .focused($menuFocused)
        .accessibilityLabel("More options for \(record.name)")
        .help("More options for \(record.name)")
        .confirmationDialog("Remove \(record.name)?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { Task { await controller.remove(record.id) } }
        } message: {
            Text("Whytap will remove this connector and its saved credentials from this Mac.")
        }
    }
}

@MainActor
private struct ConnectorCredentialFields: View {
    @ObservedObject var controller: SourcesController
    let record: SourceRecord
    @Binding var editing: Bool
    @State private var values: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(record.secretNames, id: \.self) { name in
                let stored = controller.hasSecret(name, id: record.id)
                if editing || !stored {
                    let label = SourcesController.displayName(name)
                    Text(label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MacSettingsTheme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        MacField(placeholder: stored ? "Replace…" : "Paste the value",
                                 text: Binding(get: { values[name] ?? "" }, set: { values[name] = $0 }), isSecure: true)
                            .modifier(ConnectorFieldFeedback())
                            .accessibilityLabel("Value for \(label)")
                        MacButton(title: "Save", isEnabled: !(values[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                            guard let value = values.removeValue(forKey: name) else { return }
                            Task { await controller.setSecret(value, name: name, id: record.id) }
                        }
                        .fixedSize()
                        .accessibilityLabel("Save \(label)")
                    }
                }
            }
            HStack {
                Text("Credentials are stored in Keychain.").font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text3)
                Spacer()
                if editing {
                    MacButton(title: "Done") {
                        values.removeAll()
                        editing = false
                    }
                }
            }
        }
    }
}
