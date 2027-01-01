import AppKit
import WhytapCaseKit

/// Use only passive Whytap checks, fixed macOS panes and exact app matches.
/// An app being present/running says nothing about its privacy grants.
@MainActor
struct AgentPermissionAccess {
    enum Pane: String, CaseIterable {
        case screenRecording = "ScreenCapture"
        case accessibility = "Accessibility"
        case microphone = "Microphone"
        case inputMonitoring = "ListenEvent"
        case calendars = "Calendars"

        var key: String { String(describing: self) }
        var url: URL? { URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + rawValue) }
    }

    struct Candidate: Sendable {
        let url: URL
        let identifier: String
        let running: Bool
    }

    var read: () -> PermissionsHelper.Snapshot = { PermissionsHelper.snapshot() }
    var screen: () -> Bool = { PermissionsHelper.screenRecordingGranted() }
    var open: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    var running: () -> [URL] = { NSWorkspace.shared.runningApplications.compactMap(\.bundleURL) }
    var roots: [URL] = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
    var browser: () -> URL? = {
        // Ask Launch Services for the HTTPS handler. No URL is opened.
        guard let probe = URL(string: "https://example.invalid/") else { return nil }
        return NSWorkspace.shared.urlForApplication(toOpen: probe)
    }
    var browsers: () -> [URL] = {
        guard let probe = URL(string: "https://example.invalid/") else { return [] }
        return NSWorkspace.shared.urlsForApplications(toOpen: probe)
    }

    /// macOS publishes Safari as a symlink into its system volume. Resolve
    /// only this OS-managed alias, and only when the registered bundle
    /// agrees. Other app paths, including user-created symlinks, still fail.
    // WHY: .project-docs/decisions/2026-12-26-live-mac.md
    private static func systemSafari() -> URL? {
        let path = URL(fileURLWithPath: "/Applications/Safari.app", isDirectory: true)
            .resolvingSymlinksInPath()
        guard path.path.hasPrefix("/System/"), path.lastPathComponent == "Safari.app",
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari"),
              path.path == url.resolvingSymlinksInPath().path,
              Bundle(url: path)?.bundleIdentifier == "com.apple.Safari" else { return nil }
        return path
    }

    func perform(_ turn: AgentWorkTurn, _ command: AgentWorkCommand, _ args: AgentFields) async throws -> AgentWorkResult {
        try turn.validate()
        switch command {
        case .permissions:
            try args.check([])
            let current = read()
            return AgentWorkResult(data: [
                "scope": .string("Whytap only"), "accessibility": .bool(current.accessibilityGranted),
                "microphone": .bool(current.microphoneGranted), "screenRecording": .bool(screen()),
                "postEvent": .bool(current.postEventGranted), "inputMonitoring": .bool(current.listenEventGranted),
                "panes": .array(Pane.allCases.map { .string($0.key) }),
                "macOS": .string(ProcessInfo.processInfo.operatingSystemVersionString)
            ])
        case .permissionOpen:
            try args.check(["pane"])
            guard let pane = Pane.allCases.first(where: { $0.key == args["pane"]?.string }),
                  let url = pane.url else { throw AgentWorkError.invalid }
            guard open(url) else { throw AgentWorkError.issue("open_failed", "macOS could not open this pane.") }
            return AgentWorkResult(data: ["requestedPane": .string(pane.key), "permissionChanged": .bool(false)],
                                   performed: true)
        case .appLocate:
            try args.check(["name", "host", "reveal"])
            let name = try Self.name(args.string("name", max: 160))
            let host = try args["host"].map { _ in try Self.name(args.string("host", max: 160)) }
            guard args["reveal"] == nil || args["reveal"]?.bool != nil else { throw AgentWorkError.invalid }
            let apps = await Self.candidates(name: name, host: host, roots: roots, running: running())
            try turn.validate()
            guard !apps.isEmpty else {
                throw AgentWorkError.issue("not_found", "No exact match among running apps or in Applications. For an embedded app specify its host. Do not substitute a different app.")
            }
            guard apps.count == 1, let candidate = apps.first else {
                throw AgentWorkError.issue("ambiguous_app", "Several applications match that name. No app was selected.")
            }
            let requested = args["reveal"]?.bool == true
            if requested { reveal(candidate.url) }
            return AgentWorkResult(data: [
                "name": .string(candidate.url.lastPathComponent), "bundleID": .string(candidate.identifier),
                "path": .string(candidate.url.path), "running": .bool(candidate.running), "revealRequested": .bool(requested),
                "permissions": .string("Unknown. The user controls access in macOS.")
            ], performed: requested)
        default: throw AgentWorkError.invalid
        }
    }

    static func name(_ requested: String) throws -> String {
        let name = requested.lowercased().hasSuffix(".app") ? String(requested.dropLast(4)) : requested
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { throw AgentWorkError.invalid }
        return name + ".app"
    }

    /// No filesystem search or arbitrary path supplied by the model. A named
    /// embedded helper may live inside a host app (Resources, Helpers etc).
    nonisolated static func candidates(name: String, host: String?, roots: [URL], running: [URL]) async -> [Candidate] {
        func matches(_ url: URL, _ value: String) -> Bool {
            url.lastPathComponent.caseInsensitiveCompare(value) == .orderedSame
        }
        let target = host ?? name
        let base = roots.map { $0.appendingPathComponent(target, isDirectory: true) }
            + running.filter { matches($0, target) }
        var potential = base
        if host == nil, name.caseInsensitiveCompare("Safari.app") == .orderedSame,
           roots.contains(where: { $0.standardizedFileURL.path == "/Applications" }),
           let safari = await systemSafari() {
            potential.append(safari)
        }
        if host != nil {
            potential = base.flatMap { parent in
                ["Resources", "Helpers", "SharedSupport", "Library/LoginItems", "MacOS"].map {
                    parent.appendingPathComponent("Contents/" + $0).appendingPathComponent(name, isDirectory: true)
                }
            }
        }
        var seen: Set<String> = []
        return potential.compactMap { source -> Candidate? in
            guard source.isFileURL else { return nil }
            let url = source.standardizedFileURL.resolvingSymlinksInPath()
            guard matches(url, name), url.path == source.standardizedFileURL.path,
                  let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, !id.isEmpty,
                  bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
                  seen.insert(url.path.lowercased()).inserted else { return nil }
            return Candidate(url: url, identifier: id, running: running.contains {
                $0.path.caseInsensitiveCompare(url.path) == .orderedSame
            })
        }
    }
}
