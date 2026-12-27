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

/// The catalog is the only place that dismisses the sheet. A detail page
/// returns to its immediate parent, including when the user presses Escape.
enum ConnectorPage: Hashable {
    case catalog, imports, custom, telegramServer, jiraToken, githubToken
    case service(ConnectorService)

    var parent: ConnectorPage? {
        switch self {
        case .catalog: return nil
        case .telegramServer: return .service(.telegram)
        case .jiraToken: return .service(.jira)
        case .githubToken: return .service(.github)
        default: return .catalog
        }
    }

    var title: String {
        switch self {
        case .catalog: return "Add a connector"
        case .service(let service): return service.title
        case .imports: return "Import from this Mac"
        case .custom: return "Custom MCP server"
        case .telegramServer: return "Telegram server"
        case .jiraToken: return "Jira API token"
        case .githubToken: return "GitHub token"
        }
    }

    var navigationLabel: String { parent == nil ? "Cancel" : "Back" }
}

// WHY: .project-docs/decisions/2026-11-26-agent-sources.md
@MainActor
struct AddSourceSheet: View {
    @ObservedObject var controller: SourcesController
    let close: () -> Void

    @State private var scan: SourceImportScan?
    @State private var ghAvailable: Bool?
    @State private var pending: Task<Void, Never>?
    @State private var connecting: ConnectorService?
    @State private var loginProblem: String?
    @State private var ghFailed = false
    @State private var page: ConnectorPage
    @State private var returnFocus: ConnectorService?
    @FocusState private var focusedLink: ConnectorPage?
    @State private var detailHeight: CGFloat = 404
    @StateObject private var copier = PromptCopier(copy: FeaturesEnvironment.copyToClipboard)
    @State private var token = ""
    @State private var fields: [String: String] = [:]
    @State private var presetProblem: String?
    @State private var input: ServerInput
    @FocusState private var valuesFocused: Bool
    @State private var expanded: Set<String> = []

    init(controller: SourcesController, page: ConnectorPage = .catalog,
         scan: SourceImportScan? = nil, ghAvailable: Bool = false, remote: Bool = false,
         close: @escaping () -> Void) {
        self.controller = controller
        self.close = close
        _page = State(initialValue: page)
        _input = State(initialValue: ServerInput(remote: remote, name: page == .telegramServer ? "Telegram" : ""))
        _ghAvailable = State(initialValue: controller.isEnabled ? nil : ghAvailable)
        _scan = State(initialValue: scan ?? (controller.isEnabled ? nil : SourceImportScan()))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if page.parent != nil { navigationButton }
                Text(page.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(MacSettingsTheme.text)
                Spacer()
                if page.parent == nil { navigationButton }
            }
            if let loginProblem {
                Text(loginProblem).font(.system(size: 12)).foregroundStyle(MacSettingsTheme.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                content
                    .padding(.vertical, 4)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        if height > 0 { detailHeight = min(510, ceil(height)) }
                    }
            }
            .id(page)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: detailHeight)
        }
        .padding(20)
        .frame(width: 600)
        .background(MacSettingsTheme.bgContent)
        .onDisappear { stopSignIn() }
        .task {
            guard controller.isEnabled else { return }
            scan = await Task.detached(priority: .userInitiated) { MCPConfigImporter().scan() }.value
        }
        .task {
            guard controller.isEnabled else { return }
            ghAvailable = await Task.detached(priority: .utility) { LoginShellWhich.resolve("gh") != nil }.value
        }
    }

    private var navigationButton: some View {
        MacButton(title: page.navigationLabel, action: back)
            .keyboardShortcut(.cancelAction).fixedSize()
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .catalog: catalog
        case .imports: foundOnThisMac
        case .custom, .telegramServer: custom
        case .jiraToken: MacCard { presetForm(.jira) }
        case .githubToken: MacCard { presetForm(.github) }
        case .service(.telegram): telegramSetup
        case .service(.github):
            MacCard {
                if ghAvailable == false {
                    presetForm(.github)
                } else {
                    if ghAvailable == true {
                        githubCLI
                    } else {
                        MacRow(title: "Checking GitHub CLI…") { ProgressView().controlSize(.small) }
                    }
                    MacRowSeparator()
                    link(.githubToken, title: "Use a personal access token", icon: "key")
                }
            }
            .disabled(pending != nil)
        case .service(let item):
            VStack(alignment: .leading, spacing: 10) {
                ConnectorServiceLogin(service: item, pending: $pending) { id, label in
                    try await controller.connectService(item, clientID: id, label: label)
                } close: { close() }
                if item == .jira {
                    MacCard {
                        link(.jiraToken, title: "Use an API token", icon: "key", detail: "Read only")
                    }
                    .disabled(pending != nil)
                }
            }
        }
    }

    private var catalog: some View {
        VStack(alignment: .leading, spacing: 12) {
            ConnectorServicePicker(returnFocus: returnFocus, connecting: connecting,
                                   withLabel: { open(.service($0)) }, select: selectService)
            MacCard {
                link(.imports, title: "Import from this Mac", icon: "square.and.arrow.down")
                MacRowSeparator()
                MacRow(title: "Local folder") {
                    Image(systemName: "folder").frame(width: 22).foregroundStyle(MacSettingsTheme.text2)
                } trailing: {
                    MacButton(title: "Choose…", style: .tinted) { chooseFolder() }
                        .fixedSize().accessibilityLabel("Choose folder")
                        .help("Search file names and text. Hidden files, builds and credentials are skipped.")
                }
                MacRowSeparator()
                link(.custom, title: "Custom MCP server", icon: "server.rack")
            }
            Text("Read only by default. Your model provider receives results.")
                .font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text2)
                .padding(.horizontal, 5)
        }
        .disabled(pending != nil)
    }

    private func link(_ destination: ConnectorPage, title: String, icon: String,
                      detail: String? = nil) -> some View {
        Button { open(destination) } label: {
            MacRow(title: title) {
                Image(systemName: icon).frame(width: 22).accessibilityHidden(true)
            } trailing: {
                if let detail { Text(detail).font(.system(size: 12)) }
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(MacSettingsTheme.text2)
        }
        .buttonStyle(MacButtonInteractionStyle(focused: focusedLink == destination))
        .focused($focusedLink, equals: destination)
        .padding(4)
        .opacity(pending == nil ? 1 : 0.42)
    }

    private func open(_ destination: ConnectorPage) {
        guard pending == nil else { return }
        loginProblem = nil
        focusedLink = nil
        input = ServerInput(name: destination == .telegramServer ? "Telegram" : "")
        page = destination
    }

    private func add(_ draft: SourceDraft) {
        if let problem = draft.credentialProblem {
            switch page {
            case .telegramServer, .custom: input.problem = problem
            case .jiraToken, .githubToken, .service(.github): presetProblem = problem
            default: loginProblem = problem
            }
            return
        }
        Task { await controller.add(draft) }
        close()
    }

    private var importedSummaries: Set<String> { Set(controller.sources.map(\.summary)) }

    // MARK: Found on this Mac

    private var foundOnThisMac: some View {
        VStack(alignment: .leading, spacing: 8) {
            MacCard {
                if let scan {
                    if scan.candidates.isEmpty {
                        MacRow(title: "No MCP servers found") { EmptyView() }
                    }
                    ForEach(Array(scan.candidates.enumerated()), id: \.element.id) { index, candidate in
                        if index > 0 { MacRowSeparator() }
                        candidateRow(candidate)
                    }
                } else {
                    MacRow(title: "Looking for MCP servers…") { ProgressView().controlSize(.small) }
                }
            }
            if let problems = scan?.problems, !problems.isEmpty {
                Text(problems.joined(separator: "\n"))
                    .font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.orange)
                    .padding(.horizontal, 6)
            }
        }
    }

    private func candidateRow(_ candidate: SourceImportCandidate) -> some View {
        let done = candidate.draft.map { importedSummaries.contains(draftSummary($0)) } ?? false
        let canImport = candidate.draft != nil && !done
        let showDetails = expanded.contains(candidate.id)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(candidate.name).font(.system(size: 13)).foregroundStyle(MacSettingsTheme.text)
                    .lineLimit(2)
                Text(candidate.app).font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text2)
                Spacer()
                if let draft = candidate.draft {
                    MacButton(title: done ? "Added" : "Import", style: .tinted, isEnabled: !done) { add(draft) }
                        .fixedSize()
                        .accessibilityLabel(done ? "Already added" : "Import \(candidate.name) from \(candidate.app)")
                } else if !candidate.summary.isEmpty {
                    MacButton(title: showDetails ? "Hide details" : "Details", style: .ghost) {
                        if showDetails { expanded.remove(candidate.id) } else { expanded.insert(candidate.id) }
                    }.fixedSize()
                }
            }
            if (canImport || showDetails) && !candidate.summary.isEmpty {
                Text(candidate.summary)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(MacSettingsTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if canImport, case .stdio = candidate.draft?.transport {
                    Text("Runs with your Mac permissions.")
                        .font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text2)
                }
            }
            if let note = candidate.note, !done {
                Text(note).font(.system(size: 11.5))
                    .foregroundStyle(candidate.draft == nil ? MacSettingsTheme.text2 : MacSettingsTheme.orange)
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
        loginProblem = nil
        guard item.connectsDirectly else {
            open(.service(item))
            return
        }
        connecting = item
        pending = Task { @MainActor in
            defer {
                pending = nil
                connecting = nil
            }
            do {
                if item.usesGoogleClient {
                    let signedIn = try await GoogleConnectorLogin.connect(
                        item, choose: GoogleConnectorLogin.chooseClient
                    ) { id, secret in
                        try await controller.connectService(item, clientID: id, clientSecret: secret)
                    }
                    guard signedIn else { return }
                } else {
                    try Task.checkCancellation()
                    try await controller.connectService(item)
                }
                if !Task.isCancelled { close() }
            } catch {
                guard !Task.isCancelled else { return }
                loginProblem = (error as? LocalizedError)?.errorDescription ?? "Couldn’t sign in to \(item.title). Try again."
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
        guard let parent = page.parent else { close(); return }
        let origin = page
        loginProblem = nil
        token = ""
        fields = [:]
        presetProblem = nil
        ghFailed = false
        expanded.removeAll()
        input = ServerInput()
        if case .service(let item) = origin { returnFocus = item } else { returnFocus = nil }
        page = parent
        if returnFocus == nil { focusedLink = origin }
    }

    private var githubCLI: some View {
        MacRow(title: "GitHub CLI", subtitle: ghFailed ? "Sign in with gh or use a token." : "Read only") {
            Image(systemName: "terminal").frame(width: 22).foregroundStyle(MacSettingsTheme.text2)
        } trailing: {
            MacButton(title: pending != nil ? "Connecting…" : "Connect", style: .tinted, isEnabled: pending == nil) {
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

    private var telegramSetup: some View {
        MacCard {
            if let scan {
                let matches = scan.candidates.filter { $0.name.localizedCaseInsensitiveContains("telegram") }
                ForEach(matches) { candidate in
                    candidateRow(candidate)
                    MacRowSeparator()
                }
            } else {
                MacRow(title: "Looking for Telegram servers…") { ProgressView().controlSize(.small) }
                MacRowSeparator()
            }
            MacRow(title: "Claude Code or Codex") {
                MacButton(title: copier.copied ? "Copied" : "Copy prompt", style: .tinted) {
                    copier.copy("Connect Telegram for reading and sending with confirmation.\n\n" + AgentSourcesSection.setupPrompt)
                }.fixedSize().help("Paste this setup request into Claude Code or Codex.")
            }
            MacRowSeparator()
            link(.telegramServer, title: "Set up manually", icon: "server.rack")
        }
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
                MacButton(title: "Create token ↗") {
                    if !NSWorkspace.shared.open(item.tokenURL) { presetProblem = "Couldn’t open the token page." }
                }.fixedSize()
                MacField(placeholder: item == .github ? "Personal access token" : "API token", text: $token, isSecure: true)
                    .modifier(ConnectorFieldFeedback())
                    .accessibilityLabel("\(item.title) token")
                MacButton(title: "Connect", style: .primary, isEnabled: !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    if let problem = item.validate(token: token, fields: fields) { presetProblem = problem; return }
                    add(item.draft(token: token, fields: fields))
                }.fixedSize()
            }
            Text(item == .github
                 ? "Read-only access to selected repositories."
                 : "Read only. Runs mcp-atlassian locally with uvx.")
                .font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text3)
                .fixedSize(horizontal: false, vertical: true)
            if let presetProblem {
                Text(presetProblem).font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.red)
            }
        }
        .padding(14)
    }

    // MARK: Folder

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        panel.message = "The Agent can search this folder and share matches with your model."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        add(SourceDraft(name: url.lastPathComponent, kind: .folder, transport: .folder(path: url.path)))
    }

    // MARK: Custom

    private struct ServerInput {
        var remote = false
        var name = ""
        var command = ""
        var environment = ""
        var headers = ""
        var url = ""
        var problem: String?
    }

    private var serverAddress: String {
        input.remote ? input.url : input.command
    }

    private var custom: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        ForEach([false, true], id: \.self) { remote in
                            MacButton(title: remote ? "Remote address" : "Local command",
                                      style: input.remote == remote ? .primary : .default) {
                                guard input.remote != remote else { return }
                                input.remote = remote
                                input.problem = nil
                            }
                            .accessibilityAddTraits(input.remote == remote ? .isSelected : [])
                        }
                    }
                    MacField(placeholder: "Name", text: $input.name).modifier(ConnectorFieldFeedback())
                        .accessibilityLabel("Server name")
                    if input.remote {
                        MacField(placeholder: "https://example.com/mcp", text: $input.url, monospaced: true)
                            .modifier(ConnectorFieldFeedback())
                            .accessibilityLabel("Server address")
                        valuesEditor($input.headers, placeholder: "Authorization: Bearer your-token")
                    } else {
                        MacField(placeholder: "npx -y @scope/server --flag", text: $input.command, monospaced: true)
                            .modifier(ConnectorFieldFeedback())
                            .accessibilityLabel("Command")
                        valuesEditor($input.environment, placeholder: "API_TOKEN=your-token")
                    }
                    HStack {
                        if let problem = input.problem {
                            Text(problem).font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.red)
                        }
                        Spacer()
                        MacButton(title: "Connect", style: .primary,
                                  isEnabled: !serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                            addCustom()
                        }.fixedSize()
                    }
                }
                .padding(14)
            }
            Text(input.remote ? "Headers are stored in Keychain and sent to this address."
                 : "Runs with your Mac permissions. Variables are stored in Keychain.")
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
                .accessibilityLabel(input.remote ? "Headers" : "Environment variables")
            if values.wrappedValue.isEmpty {
                Text(placeholder).font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(MacSettingsTheme.text3).padding(.horizontal, 9).padding(.vertical, 4)
                    .allowsHitTesting(false)
            }
        }
    }

    private func addCustom() {
        input.problem = nil
        switch AddSourceSheet.customDraft(name: input.name, remote: input.remote, command: input.command,
                                          url: input.url, values: input.remote ? input.headers : input.environment) {
        case .success(let draft): add(draft)
        case .failure(let problem): input.problem = problem.message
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
