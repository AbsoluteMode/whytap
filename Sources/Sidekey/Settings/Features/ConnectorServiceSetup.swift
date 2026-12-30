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

    var connectsDirectly: Bool { usesGoogleClient || supportsDirectLabel }
    var supportsDirectLabel: Bool { self == .linear || self == .notion }
}

/// Keep all eight choices visible above manual MCP setup.
@MainActor
struct ConnectorServicePicker: View {
    var returnFocus: ConnectorService? = nil
    var connecting: ConnectorService? = nil
    var withLabel: ((ConnectorService) -> Void)? = nil
    let select: (ConnectorService) -> Void
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: ConnectorService?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacCard {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 4) {
                    ForEach(ConnectorService.allCases) { service in
                        Button {
                            select(service)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: service.settingsSymbol)
                                    .frame(width: 22).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(service.title).font(.system(size: 13, weight: .medium))
                                    if connecting == service {
                                        Text("Continue in browser…").font(.system(size: 11.5))
                                            .foregroundStyle(MacSettingsTheme.text2)
                                    }
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                if connecting == service {
                                    ProgressView().controlSize(.small)
                                        .accessibilityLabel("Connecting to \(service.title)")
                                } else if service.connectsDirectly {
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
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .buttonStyle(MacButtonInteractionStyle(focused: focused == service))
                        .focused($focused, equals: service)
                        .opacity(enabled || connecting == service ? 1 : 0.42)
                        .accessibilityLabel(service.connectsDirectly ? "Connect \(service.title)" : service.title)
                        .accessibilityHint(connecting == service ? "Continue in your browser" : service.settingsSummary)
                        .help(service.settingsSummary)
                        .contextMenu {
                            if service.supportsDirectLabel, let withLabel {
                                Button("Connect with account label…") { withLabel(service) }
                            }
                        }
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
    var browser: ConnectorBrowser = .system
    @State var details = false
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
                "description": "Search Slack and send messages with Whytap for Mac.",
                "long_description": """
                Whytap Agent uses Slack keyword search to answer your questions. Slack can also use semantic search on Pro, Business+ and Enterprise+ plans. Your selected model receives the results. Sending is off by default. When enabled, Whytap asks before sending unless Bypass mode is on.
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
        VStack(alignment: .leading, spacing: 10) {
            MacCard {
                VStack(alignment: .leading, spacing: 10) {
                    if service == .slack { slackSetup }
                    HStack(spacing: 8) {
                        if service == .slack {
                            MacField(placeholder: "Slack Client ID", text: $clientID, isSecure: true)
                                .modifier(ConnectorFieldFeedback())
                                .accessibilityLabel("Slack Client ID")
                        } else {
                            labelField
                        }
                        if pending != nil { ProgressView().controlSize(.small) }
                        MacButton(title: pending == nil ? "Connect" : "Connecting…",
                                  style: .primary, isEnabled: canConnect, action: start)
                            .fixedSize()
                    }
                    if service == .slack {
                        if !trimmedID.isEmpty && !Self.acceptsSlackClientID(trimmedID) {
                            Text("Use the Client ID from Basic Information. Don’t enter a token or secret.")
                                .foregroundStyle(MacSettingsTheme.red)
                        }
                        if details { slackDetails }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .disabled(pending != nil)
            }
            if service == .slack {
                Text("Use a model provider that won’t store Slack messages or train on them.")
                    .foregroundStyle(MacSettingsTheme.text2)
            }
            if let problem {
                Text(problem).foregroundStyle(MacSettingsTheme.red)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(MacSettingsTheme.text)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { copier.cancel() }
    }

    private var labelField: some View {
        MacField(placeholder: "Account label (optional)", text: $accountLabel)
            .modifier(ConnectorFieldFeedback())
            .accessibilityLabel("Account label shown to the Agent")
    }

    private var slackSetup: some View {
        HStack {
            MacButton(title: copier.copied ? "Copied" : "Copy manifest") { copier.copy(Self.slackManifest) }
            setupLink("Create Slack app ↗")
            Spacer()
            MacButton(title: details ? "Hide details" : "Details", style: .ghost) { details.toggle() }
        }
    }

    private var slackDetails: some View {
        VStack(alignment: .leading, spacing: 7) {
            labelField
            Text("In Slack, choose From a manifest and paste the JSON. Copy the Client ID from Basic Information.")
            Text("Redirect URL").fontWeight(.medium)
            Text(verbatim: ConnectorOAuth.slackRedirectURI).textSelection(.enabled)
            Text("User scopes").fontWeight(.medium)
            Text(verbatim: ConnectorService.slackScopes.joined(separator: ", ")).textSelection(.enabled)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(MacSettingsTheme.text2)
    }

    @ViewBuilder private func setupLink(_ title: String) -> some View {
        if let url = service.setupURL {
            MacButton(title: title, style: .tinted) {
                problem = nil
                Task { @MainActor in
                    if !(await browser.open(url)) { problem = "Couldn’t open the setup page." }
                }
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
                        choose: (ConnectorService) async throws -> URL?,
                        authorize: (String, String) async throws -> Void) async throws -> Bool {
        guard service.usesGoogleClient else { throw ConnectorOAuthError.configuration }
        try Task.checkCancellation()
        guard let file = try await choose(service) else { return false }
        try Task.checkCancellation()
        guard let client = try? googleClient(at: file) else {
            throw ConnectorService.InvalidGoogleClient()
        }
        try await authorize(client.clientID, client.clientSecret)
        return true
    }

    static func chooseClient(for service: ConnectorService, browser: ConnectorBrowser, in window: NSWindow) async -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Connect \(service.title)"
        panel.message = "Choose your Google Desktop client JSON."
        panel.prompt = "Sign In"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        let accessory = NSHostingView(rootView: GoogleClientAccessory(service: service, browser: browser))
        accessory.setFrameSize(accessory.fittingSize)
        panel.accessoryView = accessory
        panel.isAccessoryViewDisclosed = true
        // A document-modal sheet follows Settings behind the browser while
        // the user creates their client, and comes back with it from the Dock.
        return await withTaskCancellationHandler {
            guard !Task.isCancelled, await panel.beginSheetModal(for: window) == .OK else { return nil }
            return panel.url
        } onCancel: {
            Task { @MainActor [weak panel] in panel?.cancel(nil) }
        }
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
    var browser: ConnectorBrowser = .system
    @State private var failed = false

    var body: some View {
        VStack(spacing: 6) {
            if let url = service.setupURL {
                MacButton(title: "Get JSON from Google ↗", style: .tinted) {
                    Task { @MainActor in failed = !(await browser.open(url)) }
                }
                .help("Create a Desktop client for an AI-powered agent in Google Personal mode.")
            }
            Text(failed ? "Couldn’t open Google. Check your browser."
                 : service == .gmail ? "Use a model provider that won’t train on your email."
                 : "Use a model provider that won’t train on your calendar data.")
                .font(.system(size: 11.5))
                .foregroundStyle(failed ? MacSettingsTheme.red : MacSettingsTheme.text2)
        }
        .fixedSize().padding(8)
    }
}
