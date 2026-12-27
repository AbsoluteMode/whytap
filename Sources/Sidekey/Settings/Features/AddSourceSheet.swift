import AppKit
import SwiftUI

/// MacField supplies the keyboard ring. Keep its geometry when pointing at
/// any of the connector fields, including the multiline values editor.
struct ConnectorFieldFeedback: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func body(content: Content) -> some View {
        content.overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(MacSettingsTheme.accent.opacity(enabled && hovered ? 0.65 : 0), lineWidth: 1)
                .allowsHitTesting(false)
        }.onHover { hovered = $0 }
    }
}

/// Choose a service before entering credentials. Folders, local imports
/// and custom servers remain available in the same sheet.
// WHY: .project-docs/decisions/2026-11-26-agent-sources.md
@MainActor
struct AddSourceSheet: View {
    @ObservedObject var controller: SourcesController
    let close: () -> Void

    @State private var scan: SourceImportScan?
    @State private var ghAvailable = false
    @State private var pending: Task<Void, Never>?
    @State private var connectingGoogle: ConnectorService?
    @State private var googleProblem: String?
    @State private var ghFailed = false
    @State private var service: ConnectorService?
    @State private var returnFocus: ConnectorService?
    @State private var detailHeight: CGFloat = 480
    @State private var jiraToken = false
    @StateObject private var copier = PromptCopier(copy: FeaturesEnvironment.copyToClipboard)
    @State private var token = ""
    @State private var fields: [String: String] = [:]
    @State private var presetProblem: String?
    @State private var manual = ServerInput()
    @State private var telegram = ServerInput(name: "Telegram")
    @FocusState private var valuesFocused: Bool

    init(controller: SourcesController, service: ConnectorService? = nil, close: @escaping () -> Void) {
        self.controller = controller
        self.close = close
        _service = State(initialValue: service?.usesGoogleClient == true ? nil : service)
        _scan = State(initialValue: controller.isEnabled ? nil : SourceImportScan())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if service != nil {
                    MacButton(title: "Back", action: back).fixedSize()
                }
                Text(service?.title ?? "Add a connector")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(MacSettingsTheme.text)
                Spacer()
                MacButton(title: "Cancel") {
                    stopSignIn()
                    close()
                }.keyboardShortcut(.cancelAction).fixedSize()
            }
            if let service {
                ScrollView {
                    serviceSetup(service)
                        .padding(.vertical, 5)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if height > 0 { detailHeight = min(520, ceil(height)) }
                        }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: detailHeight)
            } else {
                Text("New connectors start in Read only. Your selected model provider receives results. Whytap stores credentials in Keychain. Only run local commands you trust.")
                    .font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 6) {
                            if let googleProblem {
                                Text(googleProblem)
                                    .font(.system(size: 12)).foregroundStyle(MacSettingsTheme.red)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            ConnectorServicePicker(returnFocus: returnFocus, connecting: connectingGoogle,
                                                   select: selectService)
                        }
                        foundOnThisMac
                        folder
                        custom
                    }
                    .padding(.bottom, 4)
                    .disabled(pending != nil)
                }
                .frame(minHeight: 360, maxHeight: 510)
            }
        }
        .padding(20)
        .frame(width: 600)
        .background(MacSettingsTheme.bgContent)
        .onDisappear { stopSignIn() }
        .task {
            guard controller.isEnabled else { return }
            async let found = Task.detached(priority: .userInitiated) { MCPConfigImporter().scan() }.value
            async let gh = Task.detached(priority: .utility) { LoginShellWhich.resolve("gh") != nil }.value
            scan = await found
            ghAvailable = await gh
        }
    }

    private func add(_ draft: SourceDraft) {
        if let problem = draft.credentialProblem {
            if service == .telegram { telegram.problem = problem } else { manual.problem = problem }
            presetProblem = problem
            return
        }
        Task { await controller.add(draft) }
        close()
    }

    private var importedSummaries: Set<String> { Set(controller.sources.map(\.summary)) }

    // MARK: Found on this Mac

    private var foundOnThisMac: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Found on this Mac")
            MacCard {
                if let scan {
                    let rows = scan.candidates
                    if rows.isEmpty && !ghAvailable {
                        MacRow(title: "Nothing to import",
                               subtitle: "No MCP servers in Claude Code, Claude Desktop, Cursor, Codex or VS Code.") { EmptyView() }
                    }
                    if ghAvailable {
                        githubCLI
                        if !rows.isEmpty { MacRowSeparator() }
                    }
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, candidate in
                        if index > 0 { MacRowSeparator() }
                        candidateRow(candidate)
                    }
                } else {
                    MacRow(title: "Looking for MCP servers…", subtitle: nil) { ProgressView().controlSize(.small) }
                }
            }
            if let problems = scan?.problems, !problems.isEmpty {
                Text(problems.joined(separator: "\n"))
                    .font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.orange)
                    .padding(.horizontal, 6).padding(.top, 6)
            }
        }
    }

    private func candidateRow(_ candidate: SourceImportCandidate) -> some View {
        let done = importedSummaries.contains(candidate.draft.map { draftSummary($0) } ?? "\u{0}")
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(candidate.name).font(.system(size: 13)).foregroundStyle(MacSettingsTheme.text)
                Text(candidate.app).font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text3)
                Spacer()
                if let draft = candidate.draft {
                    MacButton(title: done ? "Added" : "Import", style: .tinted, isEnabled: !done) { add(draft) }
                        .fixedSize()
                        .accessibilityLabel("Import \(candidate.name) from \(candidate.app)")
                }
            }
            Text(candidate.summary)
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(MacSettingsTheme.text2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let note = candidate.note {
                Text(note).font(.system(size: 11.5))
                    .foregroundStyle(candidate.draft == nil ? MacSettingsTheme.text3 : MacSettingsTheme.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func draftSummary(_ draft: SourceDraft) -> String {
        SourceRecord(id: "", name: "", kind: draft.kind, transport: draft.transport).summary
    }

    // MARK: Services

    private func selectService(_ item: ConnectorService) {
        guard pending == nil else { return }
        googleProblem = nil
        guard item.usesGoogleClient else {
            service = item
            return
        }
        connectingGoogle = item
        pending = Task { @MainActor in
            defer {
                pending = nil
                connectingGoogle = nil
            }
            do {
                let signedIn = try await GoogleConnectorLogin.connect(
                    item, choose: GoogleConnectorLogin.chooseClient
                ) { id, secret in
                    try await controller.connectService(item, clientID: id, clientSecret: secret)
                }
                if signedIn && !Task.isCancelled { close() }
            } catch {
                guard !Task.isCancelled else { return }
                googleProblem = (error as? LocalizedError)?.errorDescription ?? "Couldn’t sign in to \(item.title). Try again."
            }
        }
    }

    private func stopSignIn() {
        pending?.cancel()
        pending = nil
        copier.cancel()
    }

    private func back() {
        stopSignIn()
        token = ""
        fields = [:]
        presetProblem = nil
        jiraToken = false
        returnFocus = service
        service = nil
    }

    @ViewBuilder private func serviceSetup(_ item: ConnectorService) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            switch item {
            case .github:
                MacCard {
                    if ghAvailable {
                        githubCLI
                        MacRowSeparator()
                    }
                    MacRow(title: "Personal access token", subtitle: item.setupGuidance) { EmptyView() }
                    presetForm(.github)
                }
                .disabled(pending != nil)
            case .telegram:
                telegramSetup
            default:
                if item == .jira && jiraToken {
                    MacCard {
                        MacRow(title: "Jira API token", subtitle: SourcePreset.jira.subtitle) { EmptyView() }
                        presetForm(.jira)
                    }
                } else {
                    ConnectorServiceLogin(service: item, pending: $pending) { id, label in
                        try await controller.connectService(item, clientID: id, label: label)
                    } close: {
                        close()
                    }
                }
                if item == .jira {
                    MacButton(title: jiraToken ? "Use browser sign-in" : "Use a read-only API token instead",
                              style: .ghost, isEnabled: pending == nil) {
                        jiraToken.toggle()
                        token = ""
                        fields = [:]
                        presetProblem = nil
                    }
                }
            }
        }
    }

    private var githubCLI: some View {
        MacRow(title: "GitHub CLI sign-in",
               subtitle: ghFailed ? "gh isn’t signed in. Run gh auth login or use a token."
                   : "Use the account gh is signed in to, read-only.") {
            Image(systemName: "terminal").frame(width: 22).foregroundStyle(MacSettingsTheme.text2)
        } trailing: {
            MacButton(title: pending != nil && connectingGoogle == nil ? "Reading…" : "Use it", style: .tinted, isEnabled: pending == nil) {
                guard pending == nil else { return }
                pending = Task {
                    let token = await GitHubCLISignIn.token()
                    guard !Task.isCancelled else { return }
                    pending = nil
                    guard let token else { ghFailed = true; return }
                    var draft = SourcePreset.github.draft(token: token, fields: [:])
                    draft.importedFrom = "GitHub CLI"
                    add(draft)
                }
            }.fixedSize()
        }
    }

    @ViewBuilder private var telegramSetup: some View {
        Text(ConnectorService.telegram.setupGuidance)
            .font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
        MacCard {
            if let scan {
                let matches = scan.candidates.filter { $0.name.localizedCaseInsensitiveContains("telegram") }
                ForEach(matches) { candidate in
                    candidateRow(candidate)
                    MacRowSeparator()
                }
                if matches.isEmpty {
                    MacRow(title: "No Telegram server found",
                           subtitle: "If yours uses a different name, go back to Found on this Mac or enter the server details below.") {
                        EmptyView()
                    }
                    MacRowSeparator()
                }
            } else {
                MacRow(title: "Looking for Telegram servers…") { ProgressView().controlSize(.small) }
                MacRowSeparator()
            }
            MacRow(title: "Set up with Claude Code or Codex",
                   subtitle: "Paste this prompt into your coding agent. Review the proposed connector in Whytap.") {
                MacButton(title: copier.copied ? "Copied" : "Copy prompt", style: .tinted) {
                    copier.copy("Connect Telegram for reading and sending with confirmation.\n\n" + AgentSourcesSection.setupPrompt)
                }.fixedSize()
            }
        }
        Text("For compatible servers, choose “Ask before sending” on the connector to confirm each message or file. Local commands run with your account’s permissions.")
            .font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
        custom
    }

    private func presetForm(_ item: SourcePreset) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(item.fields, id: \.name) { field in
                MacField(placeholder: field.placeholder,
                         text: Binding(get: { fields[field.name] ?? "" }, set: { fields[field.name] = $0 }))
                    .modifier(ConnectorFieldFeedback())
                    .accessibilityLabel(field.name == "site" ? "Jira site address" : "Account e-mail")
            }
            HStack(spacing: 8) {
                MacButton(title: "Create a token…") { NSWorkspace.shared.open(item.tokenURL) }.fixedSize()
                MacField(placeholder: "Paste the token", text: $token, isSecure: true)
                    .modifier(ConnectorFieldFeedback())
                    .accessibilityLabel("\(item.title) token")
                MacButton(title: "Connect", style: .primary) {
                    if let problem = item.validate(token: token, fields: fields) { presetProblem = problem; return }
                    add(item.draft(token: token, fields: fields))
                }.fixedSize()
            }
            Text(item == .github
                 ? "The page opens with read-only access already chosen. Pick the repositories, create the token and paste it here."
                 : "Create an API token for your Atlassian account and paste it here. Jira runs through uvx. Install uv first if needed (brew install uv).")
                .font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text3)
                .fixedSize(horizontal: false, vertical: true)
            if let presetProblem {
                Text(presetProblem).font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.red)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 12)
    }

    // MARK: Folder

    private var folder: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Folder")
            MacCard {
                MacRow(title: "A folder on this Mac",
                       subtitle: "Searches file names and text. Hidden files, build folders and credential files are skipped.") {
                    Image(systemName: "folder").frame(width: 22).foregroundStyle(MacSettingsTheme.text2)
                } trailing: {
                    MacButton(title: "Choose folder…", style: .tinted) { chooseFolder() }.fixedSize()
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        add(SourceDraft(name: url.lastPathComponent, kind: .folder, transport: .folder(path: url.path)))
    }

    // MARK: Custom

    // Keep secrets entered under Telegram separate from an unfinished
    // custom server on the first page, even when both use HTTP.
    private struct ServerInput {
        var remote = false
        var name = ""
        var command = ""
        var environment = ""
        var headers = ""
        var url = ""
        var problem: String?
    }

    private var server: Binding<ServerInput> { service == .telegram ? $telegram : $manual }

    private var custom: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Custom server")
            MacCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        ForEach([false, true], id: \.self) { remote in
                            MacButton(title: remote ? "Remote address" : "Command on this Mac",
                                      style: server.wrappedValue.remote == remote ? .primary : .default) {
                                guard server.wrappedValue.remote != remote else { return }
                                server.wrappedValue.remote = remote
                                server.wrappedValue.problem = nil
                            }
                            .accessibilityAddTraits(server.wrappedValue.remote == remote ? .isSelected : [])
                        }
                    }
                    MacField(placeholder: "Name", text: server.name).modifier(ConnectorFieldFeedback())
                        .accessibilityLabel("Server name")
                    if server.wrappedValue.remote {
                        MacField(placeholder: "https://example.com/mcp", text: server.url, monospaced: true)
                            .modifier(ConnectorFieldFeedback())
                            .accessibilityLabel("Server address")
                        valuesEditor(server.headers, placeholder: "Authorization: Bearer your-token")
                    } else {
                        MacField(placeholder: "npx -y @scope/server --flag", text: server.command, monospaced: true)
                            .modifier(ConnectorFieldFeedback())
                            .accessibilityLabel("Command")
                        valuesEditor(server.environment, placeholder: "API_TOKEN=your-token")
                    }
                    HStack {
                        if let problem = server.wrappedValue.problem {
                            Text(problem).font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.red)
                        }
                        Spacer()
                        MacButton(title: "Add server", style: .primary) { addCustom() }.fixedSize()
                    }
                }
                .padding(14)
            }
            Text(server.wrappedValue.remote ? "One header per line. Header values are kept in Keychain and sent only to this address."
                 : "One variable per line. Values are kept in Keychain and given only to this server’s process.")
                .font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text3)
                .padding(.horizontal, 6).padding(.top, 7)
        }
    }

    private func valuesEditor(_ values: Binding<String>, placeholder: String) -> some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: values)
                .focused($valuesFocused)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .frame(height: 56)
                .padding(4)
                .background(MacSettingsTheme.fieldBg, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(
                    valuesFocused ? MacSettingsTheme.accent : MacSettingsTheme.switchBorder,
                    lineWidth: valuesFocused ? 2 : 0.5).allowsHitTesting(false))
                .modifier(ConnectorFieldFeedback())
                .accessibilityLabel(server.wrappedValue.remote ? "Headers" : "Environment variables")
            if values.wrappedValue.isEmpty {
                Text(placeholder).font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(MacSettingsTheme.text3).padding(.horizontal, 9).padding(.vertical, 4)
                    .allowsHitTesting(false)
            }
        }
    }

    private func addCustom() {
        server.wrappedValue.problem = nil
        let input = server.wrappedValue
        switch AddSourceSheet.customDraft(name: input.name, remote: input.remote, command: input.command,
                                          url: input.url, values: input.remote ? input.headers : input.environment) {
        case .success(let draft): add(draft)
        case .failure(let problem): server.wrappedValue.problem = problem.message
        }
    }

    struct Problem: Error { let message: String }

    /// The custom form as a draft. Every value is a secret.
    nonisolated static func customDraft(name: String, remote: Bool, command: String, url: String, values: String) -> Result<SourceDraft, Problem> {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        var draft = SourceDraft(name: trimmedName.isEmpty ? "Server" : trimmedName, kind: .custom, transport: .http(url: ""))
        let lines = values.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if remote {
            let address = url.trimmingCharacters(in: .whitespaces)
            guard let parsed = URL(string: address), parsed.host != nil else { return .failure(Problem(message: "Enter the server’s address.")) }
            _ = parsed
            draft.transport = .http(url: address)
            for line in lines {
                guard let colon = line.firstIndex(of: ":") else { return .failure(Problem(message: "Write each header as Name: value.")) }
                let header = line[..<colon].trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                guard !header.isEmpty, !value.isEmpty else { return .failure(Problem(message: "Write each header as Name: value.")) }
                guard header.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
                    return .failure(Problem(message: "Write each header as Name: value."))
                }
                guard SourceCredentialPolicy.isPlainValueAcceptable(value) else {
                    return .failure(Problem(message: "A value is too long."))
                }
                draft.headers.append(SourceValue(name: header, secret: true, value: nil))
                draft.secrets["header." + header] = value
            }
            if let problem = draft.credentialProblem { return .failure(Problem(message: problem)) }
        } else {
            let words = splitCommand(command)
            guard let executable = words.first else { return .failure(Problem(message: "Enter the command that starts the server.")) }
            let arguments = Array(words.dropFirst())
            // One credential policy for every source: secrets go in variables below, never argv.
            draft.transport = .stdio(command: executable, arguments: arguments, directory: nil)
            if let problem = draft.credentialProblem { return .failure(Problem(message: problem)) }
            for line in lines {
                guard let equals = line.firstIndex(of: "=") else { return .failure(Problem(message: "Write each variable as NAME=value.")) }
                let variable = line[..<equals].trimmingCharacters(in: .whitespaces)
                guard !variable.isEmpty, variable.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
                    return .failure(Problem(message: "Write each variable as NAME=value."))
                }
                let value = String(line[line.index(after: equals)...])
                guard SourceCredentialPolicy.isPlainValueAcceptable(value) else {
                    return .failure(Problem(message: "A value is too long."))
                }
                draft.environment.append(SourceValue(name: variable, secret: true, value: nil))
                draft.secrets[variable] = value
            }
        }
        if let problem = draft.credentialProblem { return .failure(Problem(message: problem)) }
        return .success(draft)
    }

    /// Splits like a shell would for simple quoting; nothing is expanded or run.
    nonisolated static func splitCommand(_ text: String) -> [String] {
        var words: [String] = [], current = "", quote: Character?, started = false
        for character in text {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character; started = true
            } else if character == " " || character == "\t" {
                if started || !current.isEmpty { words.append(current); current = ""; started = false }
            } else { current.append(character); started = true }
        }
        if started || !current.isEmpty { words.append(current) }
        return words
    }
}
