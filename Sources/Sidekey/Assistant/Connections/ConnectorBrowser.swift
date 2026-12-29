import AppKit

/// Scoped to one Add a connector sheet. Launch Services also returns terminals,
/// automation tools and browser test runners as HTTPS handlers.
struct ConnectorBrowser: Hashable, Sendable {
    let applicationURL: URL?
    static let system = Self(applicationURL: nil)

    struct Option: Hashable {
        let browser: ConnectorBrowser
        let name: String
    }

    private static let browserIDs: Set<String> = [
        "com.apple.safari", "com.apple.safaritechnologypreview",
        "com.google.chrome", "com.google.chrome.beta", "com.google.chrome.dev", "com.google.chrome.canary",
        "org.chromium.chromium", "com.microsoft.edgemac", "com.microsoft.edgemac.beta",
        "com.microsoft.edgemac.dev", "com.microsoft.edgemac.canary",
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
        "com.brave.browser", "com.brave.browser.beta", "com.brave.browser.nightly",
        "company.thebrowser.browser", "company.thebrowser.dia", "net.mullvad.mullvadbrowser",
        "com.vivaldi.vivaldi", "com.operasoftware.opera", "com.operasoftware.operagx",
        "ru.yandex.desktop.yandex-browser", "com.duckduckgo.macos.browser", "org.torproject.torbrowser",
        "com.kagi.kagimacos", "app.zen-browser.zen", "com.openai.atlas"
    ]

    @MainActor
    static func installed() -> [Option] {
        // Only look up a scheme handler. Never use an authorization URL for discovery.
        let probe = URL(string: "https://example.com/")!
        let workspace = NSWorkspace.shared
        let current = workspace.urlForApplication(toOpen: probe)
        return options(defaultURL: current, handlers: workspace.urlsForApplications(toOpen: probe),
                       identifier: { Bundle(url: $0)?.bundleIdentifier })
    }

    static func options(defaultURL: URL?, handlers: [URL], identifier: (URL) -> String?) -> [Option] {
        var seen = Set<String>()
        if let defaultID = defaultURL.flatMap(identifier) { seen.insert(defaultID.lowercased()) }
        let systemName = defaultURL.map { $0.deletingPathExtension().lastPathComponent + " (default)" } ?? "System default"
        let alternatives = handlers.compactMap { url -> Option? in
            guard url != defaultURL, let id = identifier(url)?.lowercased(), browserIDs.contains(id),
                  seen.insert(id).inserted else { return nil }
            return Option(browser: Self(applicationURL: url), name: url.deletingPathExtension().lastPathComponent)
        }
        return [Option(browser: .system, name: systemName)] +
            alternatives.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @MainActor
    func open(_ url: URL) async -> Bool {
        await open(url) { destination, application in
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.addsToRecentItems = false
            if let application {
                config.allowsRunningApplicationSubstitution = false
                _ = try await NSWorkspace.shared.open([destination], withApplicationAt: application, configuration: config)
            } else {
                _ = try await NSWorkspace.shared.open(destination, configuration: config)
            }
        }
    }

    @MainActor
    func open(_ url: URL, launch: @MainActor (URL, URL?) async throws -> Void) async -> Bool {
        guard !Task.isCancelled, url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return false }
        do {
            try await launch(url, applicationURL)
            return true
        } catch {
            // Falling back could sign in to a different account. Never log the URL or error.
            return false
        }
    }
}
