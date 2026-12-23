import AppKit
import SwiftUI

/// Proposals are separate from active connectors. The user reviews the exact
/// launch or access request before any code runs or a folder becomes readable.
// WHY: .project-docs/decisions/2026-12-23-agent-connectors.md
// WHY: .project-docs/decisions/2026-11-26-agent-sources.md
@MainActor
struct AgentSourcesSection: View {
    @ObservedObject var controller: SourcesController
    @StateObject private var copier = PromptCopier(copy: FeaturesEnvironment.copyToClipboard)
    @State private var adding = false
    @State private var details: SourceSheetID?
    @State private var review: AgentConnectorProposal?

    struct SourceSheetID: Identifiable { let id: String }

    static let footnote = "The Agent can search several connectors when you ask. Your model provider receives read results and may process tool descriptions during setup. API charges may apply."

    static let setupPrompt = """
    Help me connect a source to Whytap Agent on this Mac. If I haven’t specified the service and what the Agent should be able to read, ask me first.

    Use the Whytap plugin. Check whytap_connectors_list for an existing connection or pending request. Reuse a suitable MCP server or prepare a custom one that Whytap can run directly. Limit access to the requested data and mark read tools with readOnlyHint. Return short results with links or IDs.

    Call whytap_connector_propose with a name and one target. For a local server, use command with optional args and secretEnv arrays. For a remote server, use an HTTPS url and optional secretHeaders array. For a folder, use folder with its absolute path. Only pass credential names. Never put secrets in chat, arguments, URLs, files or the proposal.

    If the Whytap plugin is unavailable, pass the same JSON object on standard input to /Applications/Whytap.app/Contents/Helpers/whytap app propose-connector -

    Tell me what you proposed and how to review it in Whytap → Settings → Features → Agent → Connectors. I’ll enter any credentials and approve the read tools there. Give me a question to test the connection.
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
                    SourceRow(record: record, status: controller.statuses[record.id] ?? .off,
                              toggle: { on in Task { await controller.setEnabled(on, id: record.id) } },
                              open: { details = SourceSheetID(id: record.id) })
                    MacRowSeparator()
                }
                MacRow(title: "Web", subtitle: "Read public pages by URL. Search depends on your Agent model.") {
                    Image(systemName: "globe").foregroundStyle(MacSettingsTheme.text2)
                        .frame(width: 22).accessibilityHidden(true)
                } trailing: {
                    Text("Built in").font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
                }
                MacRowSeparator()
                MacRow(title: "Set up with Claude Code or Codex",
                       subtitle: "Paste the prompt into your coding agent and tell it what to connect.") {
                    MacButton(title: copier.copied ? "Copied" : "Copy prompt", style: .primary) {
                        copier.copy(Self.setupPrompt)
                    }.fixedSize()
                }
                MacRowSeparator()
                MacRow(title: "Add directly", subtitle: "GitHub, Jira, a folder or an MCP server.") {
                    MacButton(title: "Add connector…") { adding = true }.fixedSize()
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
            AgentConnectorReviewSheet(controller: controller, proposal: proposal) { review = nil }
        }
        .sheet(isPresented: $adding) {
            AddSourceSheet(controller: controller) { adding = false }
        }
        .sheet(item: $details) { item in
            SourceDetailSheet(controller: controller, id: item.id) { details = nil }
        }
    }
}

@MainActor
struct AgentConnectorReviewSheet: View {
    @ObservedObject var controller: SourcesController
    let proposal: AgentConnectorProposal
    let close: () -> Void
    @State private var connecting = false
    @State private var connectedID: String?

    static func warning(for transport: SourceTransport) -> String {
        switch transport {
        case .stdio:
            return "This command runs on your Mac with your account’s permissions. Only run code you trust. Approving read tools later does not limit the program itself."
        case .http:
            return "Check the server address before connecting. This server will receive the credentials you enter and the Agent’s search queries."
        case .folder:
            return "The Agent can search this folder and send matching text to your selected model’s provider. Check the full path before granting access."
        }
    }

    var body: some View {
        if let connectedID {
            SourceDetailSheet(controller: controller, id: connectedID, close: close)
        } else {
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
                                connectedID = await controller.acceptProposal(proposal.id)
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
}

@MainActor
struct SourceRow: View {
    let record: SourceRecord
    let status: SourceStatus
    let toggle: (Bool) -> Void
    let open: () -> Void

    static func symbol(_ kind: SourceKind) -> String {
        switch kind {
        case .github: return "chevron.left.forwardslash.chevron.right"
        case .jira: return "checklist"
        case .folder: return "folder"
        case .imported, .custom: return "server.rack"
        }
    }

    static func tone(_ status: SourceStatus) -> MacPill.Tone {
        switch status {
        case .ready: return .green
        case .warning, .needsValue: return .orange
        case .failed: return .red
        case .connecting, .connected: return .blue
        case .off, .notChecked: return .neutral
        }
    }

    var body: some View {
        MacRow(title: record.name, subtitle: subtitle) {
            Image(systemName: Self.symbol(record.kind))
                .font(.system(size: 14))
                .foregroundStyle(MacSettingsTheme.text2)
                .frame(width: 22)
                .accessibilityHidden(true)
        } trailing: {
            HStack(spacing: 10) {
                if case .connecting = status { ProgressView().controlSize(.small) }
                MacButton(title: actionTitle, style: needsAttention ? .tinted : .default, action: open)
                    .fixedSize()
                    .accessibilityLabel("\(actionTitle) \(record.name)")
                MacSwitch(isOn: Binding(get: { record.enabled }, set: toggle), size: .compact,
                          label: "Search \(record.name) when I ask")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(record.name), \(status.text)")
    }

    private var needsAttention: Bool {
        switch status {
        case .failed, .needsValue, .warning: return true
        default: return false
        }
    }

    private var actionTitle: String {
        switch status {
        case .failed, .needsValue: return "Fix…"
        default: return "Details…"
        }
    }

    private var subtitle: String {
        let origin = record.importedFrom.map { "From \($0) · " } ?? ""
        return origin + status.text
    }
}

/// One source: its values (secrets stay in Keychain; only presence is shown),
/// its tools with their classes, and removal.
@MainActor
struct SourceDetailSheet: View {
    @ObservedObject var controller: SourcesController
    let id: String
    let close: () -> Void
    @State private var values: [String: String] = [:]
    @State private var confirmRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let record = controller.record(id) {
                header(record)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !record.secretNames.isEmpty { valuesCard(record) }
                        toolsCard(record)
                    }
                }
                .frame(minHeight: 260, maxHeight: 460)
                footer(record)
            } else {
                Text("This connector was removed.").foregroundStyle(MacSettingsTheme.text2)
                HStack { Spacer(); MacButton(title: "Done", style: .primary, action: close) }
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(MacSettingsTheme.bgContent)
    }

    private func header(_ record: SourceRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(MacSettingsTheme.text)
            Text(record.summary)
                .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(MacSettingsTheme.text2)
                .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            if let status = controller.statuses[id] {
                MacPill(text: status.text, tone: SourceRow.tone(status), showsDot: true)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func valuesCard(_ record: SourceRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Values", trailing: "Kept in Keychain")
            MacCard {
                ForEach(Array(record.secretNames.enumerated()), id: \.element) { index, name in
                    if index > 0 { MacRowSeparator() }
                    let stored = controller.hasSecret(name, id: id)
                    MacRow(title: SourcesController.displayName(name), subtitle: stored ? "Saved" : "Missing") {
                        HStack(spacing: 8) {
                            MacField(placeholder: stored ? "Replace…" : "Paste the value",
                                     text: Binding(get: { values[name] ?? "" }, set: { values[name] = $0 }), isSecure: true)
                                .frame(width: 200)
                                .modifier(ConnectorFieldFeedback())
                                .accessibilityLabel("Value for \(SourcesController.displayName(name))")
                            MacButton(title: "Save", isEnabled: !(values[name] ?? "").isEmpty) {
                                let value = values[name] ?? ""
                                values[name] = nil
                                Task { await controller.setSecret(value, name: name, id: id) }
                            }.fixedSize()
                        }
                    }
                }
            }
        }
    }

    private func toolsCard(_ record: SourceRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Tools", trailing: record.tools.isEmpty ? nil : "\(record.readTools.count) of \(record.tools.count) usable by the Agent")
            if record.pendingReviewCount > 0 {
                let count = record.pendingReviewCount
                MacBanner(tone: .warn, systemImage: "exclamationmark.triangle",
                          title: "\(count) tool\(count == 1 ? "" : "s") waiting for you",
                          text: record.kind.trustedOnConnect || record.tools.contains(where: { record.decisions[$0.name]?.needsReview == false && record.decisions[$0.name]?.toolClass == .read })
                              ? "The server changed how these tools are described. They stay unavailable until you approve them."
                              : "Check the tools below. Whytap can’t verify their behavior. The Agent uses only tools you approve as Read.")
                    .padding(.bottom, 8)
                HStack {
                    Spacer()
                    MacButton(title: "Approve tools", style: .tinted) { Task { await controller.approveChanges(id: id) } }.fixedSize()
                }
                .padding(.bottom, 8)
            }
            MacCard {
                if record.tools.isEmpty {
                    MacRow(title: "No tools yet", subtitle: emptyToolsHint) { EmptyView() }
                }
                ForEach(Array(record.tools.enumerated()), id: \.element.name) { index, tool in
                    if index > 0 { MacRowSeparator() }
                    let decision = record.decisions[tool.name]
                    MacRow(title: tool.title ?? tool.name,
                           subtitle: (decision?.needsReview == true ? "Waiting for approval · " : "")
                               + String(tool.description.replacingOccurrences(of: "\n", with: " ").prefix(140))) {
                        MacPopup(items: [SourceToolClass.read, .outward, .destructive].map { .init(value: $0, label: $0.label) },
                                 selection: Binding(get: { decision?.toolClass ?? .outward },
                                                    set: { controller.setClass($0, tool: tool.name, id: id) }),
                                 minWidth: 130, maxWidth: 150, showsFeedback: true)
                            .accessibilityLabel("Class of \(tool.name)")
                    }
                }
            }
            Text("The Agent can use only tools marked Read.")
                .font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text3)
                .padding(.horizontal, 6).padding(.top, 7)
        }
    }

    private var emptyToolsHint: String {
        switch controller.statuses[id] {
        case .needsValue: return "Save the missing values above. Whytap will check the connector automatically."
        case .connecting: return "Checking the connector…"
        case .off: return "Turn on this connector to check its tools."
        default: return "Choose Check again once the connector is ready."
        }
    }

    private var canCheck: Bool {
        switch controller.statuses[id] {
        case .needsValue, .connecting, .off: return false
        default: return true
        }
    }

    private func footer(_ record: SourceRecord) -> some View {
        HStack {
            MacButton(title: "Remove…", style: .danger) { confirmRemove = true }.fixedSize()
                .confirmationDialog("Remove \(record.name)?", isPresented: $confirmRemove) {
                    Button("Remove", role: .destructive) {
                        Task { await controller.remove(id) }
                        close()
                    }
                } message: {
                    Text("Its saved values are deleted from Keychain. Nothing changes in \(record.importedFrom ?? "the service").")
                }
            Spacer()
            MacButton(title: "Check again", isEnabled: record.enabled && canCheck) {
                Task { await controller.check(id) }
            }.fixedSize()
            MacButton(title: "Done", style: .primary, action: close).fixedSize()
                .keyboardShortcut(.defaultAction)
        }
    }
}
