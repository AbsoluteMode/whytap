import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension ConnectorService {
    var settingsSymbol: String {
        switch self {
        case .gmail: return "envelope"
        case .googleCalendar: return "calendar"
        case .slack: return "number"
        case .telegram: return "paperplane"
        case .notion: return "doc.text"
        case .linear: return "circle.lefthalf.filled"
        case .jira: return "checklist"
        case .github: return "chevron.left.forwardslash.chevron.right"
        }
    }

    var settingsSummary: String {
        switch self {
        case .gmail: return "Read and send email"
        case .googleCalendar: return "Events and availability"
        case .slack: return "Search and send messages"
        case .telegram: return "Connect an MCP server"
        case .notion: return "Search and create pages"
        case .linear, .jira: return "Search and create issues"
        case .github: return "Issues, pull requests and code"
        }
    }

    var usesGoogleClient: Bool { self == .gmail || self == .googleCalendar }

    var setupGuidance: String {
        switch self {
        case .gmail, .googleCalendar:
            return "Choose your Google Desktop client JSON."
        case .slack:
            return "Copy the manifest, then open Slack apps. Choose Create New App → From a manifest. Paste the JSON for your workspace and copy the Client ID from Basic Information."
        case .notion:
            return "Sign in to Notion and choose the workspace the Agent can search."
        case .linear:
            return "Sign in to Linear and select your workspace to search issues and create tasks."
        case .jira:
            return "Sign in with Atlassian to search and create issues in Jira Cloud."
        case .github:
            return "Use a read-only token for the repositories you choose, or use GitHub CLI if it’s installed."
        case .telegram:
            return "Telegram needs a signed-in MCP server. Review the command or address before importing it. Only connect a server you trust."
        }
    }

    var consent: String {
        switch self {
        case .gmail:
            return "Use a model provider that won’t train on your email."
        case .googleCalendar:
            return "Use a model provider that won’t train on your calendar data."
        case .slack:
            return "Your selected model provider receives Slack results, including private messages you authorize. Continue only if your provider does not store this data or use it for training."
        default:
            return "Your selected model provider receives the results the Agent reads."
        }
    }
}

/// Keep all eight choices visible above the list of detected MCP servers.
@MainActor
struct ConnectorServicePicker: View {
    var returnFocus: ConnectorService? = nil
    var connecting: ConnectorService? = nil
    let select: (ConnectorService) -> Void
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: ConnectorService?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Services")
            MacCard {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 4) {
                    ForEach(ConnectorService.allCases) { service in
                        Button {
                            select(service)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: service.settingsSymbol)
                                    .frame(width: 22).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(service.title).font(.system(size: 13, weight: .medium))
                                    Text(connecting == service ? "Continue in browser…" : service.settingsSummary)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(MacSettingsTheme.text2)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                if connecting == service {
                                    ProgressView().controlSize(.small)
                                        .accessibilityLabel("Connecting to \(service.title)")
                                } else if service.usesGoogleClient {
                                    Text("Connect")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(MacSettingsTheme.accent)
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(MacSettingsTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                                        .fixedSize()
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(MacSettingsTheme.text2)
                                        .accessibilityHidden(true)
                                }
                            }
                            .foregroundStyle(MacSettingsTheme.text)
                            .padding(9)
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        }
                        .buttonStyle(MacButtonInteractionStyle(focused: focused == service))
                        .focused($focused, equals: service)
                        .opacity(enabled ? 1 : 0.42)
                        .accessibilityLabel(service.usesGoogleClient ? "Connect \(service.title)" : service.title)
                        .accessibilityHint(connecting == service ? "Continue in your browser" : service.settingsSummary)
                    }
                }
                .padding(7)
            }
        }
        .onAppear {
            if let returnFocus { focused = returnFocus }
        }
    }
}

/// The sheet owns cancellation. Credentials only live in this form until
/// the controller has stored the authorized connection in Keychain.
@MainActor
struct ConnectorServiceLogin: View {
    let service: ConnectorService
    @Binding var pending: Task<Void, Never>?
    let connect: @MainActor (String?, String) async throws -> Void
    let close: () -> Void

    @StateObject private var copier = PromptCopier(copy: FeaturesEnvironment.copyToClipboard)
    @State private var accountLabel = ""
    @State private var clientID = ""
    @State private var problem: String?

    /// Only public app configuration is copied. No customer values or credentials.
    static var slackManifest: String {
        let app: [String: Any] = [
            "display_information": [
                "name": "Whytap",
                "description": "Search Slack and confirm outgoing messages in Whytap for Mac.",
                "long_description": """
                Whytap Agent uses Slack keyword search to answer your questions. Slack can also use semantic search on Pro, Business+ and Enterprise+ plans. Your selected model receives the results. You confirm each outgoing message in Whytap.
                """
            ],
            "oauth_config": [
                "pkce_enabled": true,
                "redirect_urls": [ConnectorOAuth.slackRedirectURI],
                "scopes": ["user": ConnectorService.slackScopes]
            ] as [String: Any]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: app, options: [.prettyPrinted, .sortedKeys]) else {
            return ""
        }
        return String(decoding: data, as: UTF8.self)
    }

    private var trimmedID: String { clientID.trimmingCharacters(in: .whitespacesAndNewlines) }

    // Slack places this public value in the browser URL. Catch common
    // accidental pastes of a token or a client secret before opening it.
    static func acceptsSlackClientID(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 256, !SourceCredentialPolicy.isSecretLooking(value),
              value.utf8.allSatisfy({ (33...126).contains($0) }) else { return false }
        return !(value.count == 32 && value.allSatisfy(\.isHexDigit))
    }

    private var canConnect: Bool {
        if pending != nil { return false }
        if service == .slack { return Self.acceptsSlackClientID(trimmedID) }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MacCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text(service.setupGuidance)
                    if service == .slack { slackSetup }
                    MacField(placeholder: "Account label shown to the Agent (optional, e.g. Work)", text: $accountLabel)
                        .modifier(ConnectorFieldFeedback())
                        .accessibilityLabel("Account label shown to the Agent")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .disabled(pending != nil)
            }
            Text("Sign-in includes permission to \(action). Whytap starts in Read only. Choose “Ask before sending” on the connector to confirm each action.")
            Text(service.consent)
            if let problem {
                Text(problem).foregroundStyle(MacSettingsTheme.red)
            }
            HStack {
                if pending != nil {
                    ProgressView().controlSize(.small)
                    Text("Complete sign-in in your browser…")
                }
                Spacer()
                MacButton(title: "Sign in with \(service == .jira ? "Atlassian" : service.title)",
                          style: .primary, isEnabled: canConnect, action: start)
                    .fixedSize()
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(MacSettingsTheme.text)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { copier.cancel() }
    }

    private var action: String {
        switch service {
        case .slack: return "post messages as you"
        case .notion: return "create pages"
        default: return "create issues"
        }
    }

    @ViewBuilder private var slackSetup: some View {
        HStack {
            MacButton(title: copier.copied ? "Copied" : "Copy manifest") { copier.copy(Self.slackManifest) }
            setupLink("Open Slack apps")
        }
        VStack(alignment: .leading, spacing: 5) {
            Text("PKCE redirect URL").fontWeight(.medium)
            Text(verbatim: ConnectorOAuth.slackRedirectURI).textSelection(.enabled)
            Text("User token scopes").fontWeight(.medium)
            Text(verbatim: ConnectorService.slackScopes.joined(separator: ", ")).textSelection(.enabled)
        }
        .font(.system(size: 11.5, design: .monospaced))
        .foregroundStyle(MacSettingsTheme.text2)
        MacField(placeholder: "Client ID", text: $clientID, isSecure: true)
            .modifier(ConnectorFieldFeedback())
            .accessibilityLabel("Slack Client ID")
        if !trimmedID.isEmpty && !Self.acceptsSlackClientID(trimmedID) {
            Text("Paste the public Client ID from Basic Information. Keep tokens and the Client Secret in Slack.")
                .foregroundStyle(MacSettingsTheme.red)
        }
    }

    @ViewBuilder private func setupLink(_ title: String) -> some View {
        if let url = service.setupURL {
            MacButton(title: title, style: .tinted) {
                if !NSWorkspace.shared.open(url) { problem = "Couldn’t open the setup page. Check your default browser." }
            }.fixedSize()
        }
    }

    private func start() {
        guard canConnect else { return }
        problem = nil
        let id = trimmedID
        pending = Task { @MainActor in
            guard !Task.isCancelled else { return }
            do {
                try await connect(id.isEmpty ? nil : id, accountLabel)
                guard !Task.isCancelled else { return }
                pending = nil
                close()
            } catch {
                guard !Task.isCancelled else { return }
                pending = nil
                problem = (error as? LocalizedError)?.errorDescription ?? "Couldn’t sign in. Check your connection and try again."
            }
        }
    }
}

/// Google Personal mode needs a Desktop client before browser authorization.
/// Keep the file and its credentials out of SwiftUI state, including on retry.
@MainActor
enum GoogleConnectorLogin {
    static func connect(_ service: ConnectorService,
                        choose: (ConnectorService) -> URL?,
                        authorize: (String, String) async throws -> Void) async throws -> Bool {
        guard service.usesGoogleClient else { throw ConnectorOAuthError.configuration }
        try Task.checkCancellation()
        guard let file = choose(service) else { return false }
        try Task.checkCancellation()
        guard let client = try? googleClient(at: file) else {
            throw ConnectorService.InvalidGoogleClient()
        }
        try await authorize(client.clientID, client.clientSecret)
        return true
    }

    static func chooseClient(for service: ConnectorService) -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Connect \(service.title)"
        panel.message = service.setupGuidance
        panel.prompt = "Sign In"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        let accessory = NSHostingView(rootView: GoogleClientAccessory(service: service))
        accessory.setFrameSize(accessory.fittingSize)
        panel.accessoryView = accessory
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    static func googleClient(at url: URL) throws -> (clientID: String, clientSecret: String) {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = 64 * 1024
        guard let data = try handle.read(upToCount: limit + 1), data.count <= limit else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try ConnectorService.googleCredentials(from: data)
    }
}

@MainActor
struct GoogleClientAccessory: View {
    let service: ConnectorService
    @State private var failed = false

    var body: some View {
        VStack(spacing: 6) {
            if let url = service.setupURL {
                MacButton(title: "Get JSON from Google ↗", style: .tinted) {
                    failed = !NSWorkspace.shared.open(url)
                }
                .help("Create a Desktop client for an AI-powered agent in Google Personal mode.")
            }
            Text(failed ? "Couldn’t open Google. Check your default browser." : service.consent)
                .font(.system(size: 11.5))
                .foregroundStyle(failed ? MacSettingsTheme.red : MacSettingsTheme.text2)
        }
        .fixedSize().padding(8)
    }
}
