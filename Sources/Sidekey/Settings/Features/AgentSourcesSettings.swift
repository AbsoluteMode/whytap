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
    var bypassMode = false
    @State private var adding = false
    @State private var review: AgentConnectorProposal?

    static let footnote = "Your model may process results and tool descriptions. API charges may apply."

    static let setupPrompt = """
    Help me connect a service or folder to Whytap Agent on this Mac. If I haven’t specified the source and what the Agent should be able to do, ask me first.

    Use the Whytap plugin. Check whytap_connectors_list for an existing connection or pending request. Reuse a suitable MCP server or prepare a custom one that Whytap can run directly. Limit access to what I requested. Set readOnlyHint only for read operations. Return short results with links or IDs.

    For Telegram downloads, use download_media(chat, message_id). If I request sending, support send_message(chat, text, reply_to?) and send_file(chat, path, caption?). Never mark either send operation as read-only.

    Call whytap_connector_propose with a name and one target. For a local server, use command with optional args and secretEnv arrays. For a remote server, use an HTTPS url and optional secretHeaders array. For a folder, use folder with its absolute path. Only pass credential names. Never put secrets in chat, arguments, URLs, files or the proposal.

    If the Whytap plugin is unavailable, pass the same JSON object on standard input to /Applications/Whytap.app/Contents/Helpers/whytap app propose-connector -

    Tell me what you proposed and how to review it in Whytap → Settings → Integrations → Connectors. I’ll enter any credentials there. New connectors start with read-only access. If I asked to send messages or files, show me how to choose Ask before sending (Read and send in Bypass mode). Give me a question to test the connection.
    """

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                IntegrationHeading(title: "Ask Whytap")
                Spacer(minLength: 12)
                MacButton(title: "Add connector…", style: .primary) { adding = true }
                    .fixedSize()
            }
            if let error = controller.error {
                Text(error).font(.system(size: 12)).foregroundStyle(MacSettingsTheme.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            MacCard {
                if controller.sources.isEmpty && controller.proposals.isEmpty && controller.error == nil {
                    MacRow(title: "No connectors yet", subtitle: "Add a service or folder for the Agent to use.") {
                        Image(systemName: "link").foregroundStyle(MacSettingsTheme.text2)
                            .frame(width: 22).accessibilityHidden(true)
                    } trailing: { EmptyView() }
                }
                ForEach(controller.sources) { record in
                    if record.id != controller.sources.first?.id { MacRowSeparator() }
                    SourceRow(controller: controller, record: record,
                              status: controller.statuses[record.id] ?? .off, bypassMode: allowActions && bypassMode)
                }
                ForEach(controller.proposals) { proposal in
                    if !controller.sources.isEmpty || proposal.id != controller.proposals.first?.id { MacRowSeparator() }
                    MacRow(title: proposal.name, subtitle: "Pending review") {
                        Image(systemName: "clock").foregroundStyle(MacSettingsTheme.text2)
                            .frame(width: 22).accessibilityHidden(true)
                    } trailing: {
                        MacButton(title: "Review…", style: .tinted) { review = proposal }
                            .fixedSize()
                            .accessibilityLabel("Review \(proposal.name)")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                if controller.sources.contains(where: { $0.access == .askBeforeSending }) {
                    Label {
                        Text(allowActions ? SourceRow.sendingNote(bypassMode: bypassMode) : "Read only while “Allow file edits and commands” is off.")
                    } icon: {
                        Image(systemName: allowActions && bypassMode ? "exclamationmark.triangle" : "hand.raised")
                            .frame(width: 16)
                    }
                }
                Label {
                    Text(Self.footnote)
                } icon: {
                    Image(systemName: "info.circle").frame(width: 16)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(MacSettingsTheme.text2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
            MacCard {
                MacRow(title: "Web", subtitle: "Public links. Search depends on your model.") {
                    Image(systemName: "globe").foregroundStyle(MacSettingsTheme.text2)
                        .frame(width: 22).accessibilityHidden(true)
                } trailing: {
                    Text("Built in").font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
                }
            }
            .padding(.top, 8)
        }
        .task { controller.loadIfNeeded() }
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
    @State private var problem: String?

    static func warning(for transport: SourceTransport) -> String {
        switch transport {
        case .stdio:
            return "Only run trusted commands. They use your account’s permissions even when the Agent has read-only access."
        case .http:
            return "This server receives your credentials and search queries. Check its address."
        case .folder:
            return "The Agent can search this folder and share matches with your model’s provider."
        }
    }

    var body: some View {
        let pending = controller.isEnabled && controller.proposals.contains { $0.id == proposal.id }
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
                .foregroundStyle(.white)
                .padding(15)
            }
            .frame(minHeight: 120, maxHeight: 230)
            .confirmationSurface()
            MacBanner(tone: .warn, systemImage: "exclamationmark.triangle",
                      title: "Read-only access by default",
                      text: Self.warning(for: proposal.draft.transport))
                .fixedSize(horizontal: false, vertical: true)
            if !connecting && !pending {
                Text("This request is no longer available.").foregroundStyle(MacSettingsTheme.text2)
            } else if !connecting, let problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(MacSettingsTheme.red)
            }
            HStack {
                if connecting {
                    ProgressView().controlSize(.small)
                    Text("Connecting…").foregroundStyle(MacSettingsTheme.text2)
                } else if pending {
                    ConfirmationActionButton(title: "Decline", destructive: true) {
                        controller.dismissProposal(proposal.id)
                        close()
                    }
                    .help("Remove this request without connecting.")
                }
                Spacer()
                ConfirmationActionButton(title: connecting || !pending ? "Close" : "Later", hint: [.text("Esc")], action: close)
                    .keyboardShortcut(.cancelAction)
                    .help(connecting || !pending ? "Close this window." : "Keep this request for later review.")
                if !connecting && pending {
                    ConfirmationActionButton(title: "Connect") {
                        problem = nil
                        connecting = true
                        Task {
                            let added = await controller.acceptProposal(proposal.id) { problem = $0 }
                            if added != nil { close() }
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
    var bypassMode = false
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

    static func accessOptions(supportsSending: Bool, bypassMode: Bool = false) -> [MacPopup<SourceAccess>.Item] {
        var options: [MacPopup<SourceAccess>.Item] = [
            .init(value: .off, label: "Off"), .init(value: .readOnly, label: "Read only")
        ]
        if supportsSending {
            options.append(.init(value: .askBeforeSending, label: bypassMode ? "Read and send" : "Ask before sending"))
        }
        return options
    }

    static func sendingNote(bypassMode: Bool) -> String {
        bypassMode ? "Bypass mode is on. Enabled actions run without confirmation." : "You approve each outgoing action."
    }

    private var needsValue: Bool {
        if case .needsValue = status { return true }
        return false
    }

    var canCheck: Bool {
        record.access != .off && status != .connecting && !needsValue
    }

    var showsCheckAgain: Bool {
        guard record.neverConnected, record.access != .off,
              record.service == .gmail || record.service == .googleCalendar else { return false }
        switch status {
        case .notChecked, .failed, .connecting: return true
        default: return false
        }
    }

    private func checkAgain() {
        guard canCheck else { return }
        Task {
            guard controller.statuses[record.id] != .connecting else { return }
            await controller.check(record.id)
        }
    }

    private var retry: some View {
        MacButton(title: "Check again", style: .tinted, isEnabled: canCheck, action: checkAgain)
            .fixedSize()
            .accessibilityLabel("Check \(record.name) again")
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(record.name)
                .font(.system(size: 13))
                .foregroundStyle(MacSettingsTheme.text)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.text2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // A custom server may support sending without being a verified Telegram account.
    // Only use the stored service or capabilities, never an arbitrary display name.
    var symbol: String {
        record.service?.settingsSymbol ?? (record.supportsSending ? "paperplane" : Self.symbol(record.kind))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                if showsCheckAgain {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { summary.fixedSize(); retry }
                        VStack(alignment: .leading, spacing: 6) { summary; retry }
                    }
                } else {
                    summary
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    if status == .connecting { ProgressView().controlSize(.small) }
                    MacPopup(items: Self.accessOptions(supportsSending: record.supportsSending, bypassMode: bypassMode),
                             selection: Binding(get: { record.access }, set: { access in
                                 guard access != record.access else { return }
                                 editCredentials = false
                                 Task { await controller.setAccess(access, id: record.id) }
                             }), minWidth: 174, maxWidth: 174, showsFeedback: true)
                        .accessibilityLabel("Access to \(record.name)")
                    actions
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            if record.service == nil && (needsValue || editCredentials) {
                ConnectorCredentialFields(controller: controller, record: record, editing: $editCredentials)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(record.name), \(statusText)")
    }

    var statusText: String {
        // Before the first successful tools/list, the Agent has no tool to trigger a check.
        if status == .notChecked && showsCheckAgain {
            return "Setup incomplete"
        }
        return status.text
    }

    private var subtitle: String? {
        if record.access == .off && status == .off {
            return record.importedFrom.map { "From \($0)" }
        }
        let origin = record.importedFrom.map { "From \($0) · " } ?? ""
        if record.service != nil && needsValue {
            return "Remove and re-add to sign in."
        }
        if needsValue { return origin + "Credentials required" }
        return origin + statusText
    }

    private var actions: some View {
        Menu {
            Button("Check again", action: checkAgain)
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
        .confirmRemoval("Remove \(record.name)?",
                        message: "Whytap will remove this connector and its saved credentials from this Mac.",
                        action: "Remove", isPresented: $confirmRemove) { Task { await controller.remove(record.id) } }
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
                Text("Stored in Keychain.").font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text3)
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
