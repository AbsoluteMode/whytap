import AppKit
import Carbon.HIToolbox
import WhytapCaseKit

/// Each permission is bound to the front application before presenting the
/// card. A later turn must inspect again; the model cannot provide a PID,
/// a filesystem path, a keyboard shortcut or screen coordinates.
// WHY: .project-docs/decisions/2026-12-26-agent-live.md
@MainActor
struct AgentMacAccess {
    struct App: Equatable, Sendable {
        let pid: pid_t
        let bundle: String
        let name: String
        let launch: Date?

        init(pid: pid_t, bundle: String, name: String, launch: Date? = nil) {
            self.pid = pid
            self.bundle = bundle
            self.name = name
            self.launch = launch
        }

        init?(_ app: NSRunningApplication?) {
            guard let app, let identifier = app.bundleIdentifier, let name = app.localizedName,
                  app.processIdentifier > 0, !app.isTerminated else { return nil }
            self.init(pid: app.processIdentifier, bundle: identifier, name: name, launch: app.launchDate)
        }

        func matches(_ query: String) -> Bool {
            name.caseInsensitiveCompare(query) == .orderedSame || bundle.caseInsensitiveCompare(query) == .orderedSame
        }
    }

    enum Operation: String, Sendable {
        case press, focus, setText = "set_text", increment, decrement
    }

    struct Control: Sendable {
        let id: String
        let role: String
        let label: String
        let text: String?
        let actions: [Operation]
        let perform: @Sendable (Operation, String?) async throws -> Void

        var result: AppControlValue {
            var item: AgentFields = ["id": .string(id), "role": .string(role), "label": .string(label),
                                     "actions": .array(actions.map { .string($0.rawValue) })]
            if let text { item["text"] = .string(text) }
            return .object(item)
        }
    }

    struct Window: Sendable {
        let app: App
        let title: String
        let controls: [Control]
        let truncated: Bool
        let created: ContinuousClock.Instant
        init(app: App, title: String, controls: [Control], truncated: Bool = false, created: ContinuousClock.Instant = .now) {
            self.app = app
            self.title = title
            self.controls = controls
            self.truncated = truncated
            self.created = created
        }
    }

    nonisolated static let changed = AgentWorkError.issue("window_changed", "The application, window or control changed. Nothing was attempted. Inspect it again.")
    nonisolated static let protected = AgentWorkError.issue("protected", "This control is private or requires a manual action.")
    nonisolated static let unknown = AgentWorkError.issue("unconfirmed", "Could not verify the result. Do not retry automatically. Read the current state or ask.")

    var front: () -> App? = { App(NSWorkspace.shared.frontmostApplication) }
    var available: () -> Bool = { AXIsProcessTrusted() && !IsSecureEventInputEnabled() }
    var locations = AgentPermissionAccess()
    var launch: (AgentPermissionAccess.Candidate) async throws -> App = { candidate in
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = false
        try Task.checkCancellation()
        let running = try await NSWorkspace.shared.openApplication(at: candidate.url, configuration: config)
        guard let app = App(running), app.bundle == candidate.identifier,
              running.bundleURL?.resolvingSymlinksInPath().path == candidate.url.path else { throw unknown }
        return app
    }
    var inspect: @Sendable (App, String?, Bool) async throws -> Window = { app, match, text in
        try await AgentMacWindow.inspect(app, match: match, text: text)
    }

    func perform(_ turn: AgentWorkTurn, _ command: AgentWorkCommand, _ args: AgentFields) async throws -> AgentWorkResult {
        try turn.validate()
        let prior = turn.window
        turn.window = nil
        let expected = turn.pendingMac
        turn.pendingMac = nil
        if command == .macOpen {
            try args.check(["name"])
            let name = try AgentPermissionAccess.name(args.string("name", max: 160))
            let roots = locations.roots + ["/System/Applications", "/System/Applications/Utilities",
                "/Applications/Utilities", "/System/Library/CoreServices"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            let apps = await AgentPermissionAccess.candidates(name: name, host: nil, roots: roots,
                                                             running: locations.running())
            try turn.validate()
            guard apps.count == 1, let candidate = apps.first else {
                throw AgentWorkError.issue("app_match", "No unique installed app by this exact name. Verify the application name. Never guess a path.")
            }
            guard candidate.identifier != Bundle.main.bundleIdentifier else {
                throw AgentWorkError.issue("whytap", "Use whytap_show to open Whytap.")
            }
            let app = try await launch(candidate)
            try turn.validate()
            return .init(data: ["opened": .string(app.name), "bundleID": .string(app.bundle),
                                "frontmost": .bool(front() == app)], performed: true)
        }
        guard let app = expected, app == front() else { throw Self.changed }
        guard available() else {
            throw AgentWorkError.issue("accessibility", "Whytap needs Accessibility and a non-secure input. Only the user can grant access.")
        }
        guard app.pid != getpid(), !Self.sensitive(app.bundle) else { throw Self.protected }
        switch command {
        case .macInspect:
            try args.check(["app", "match", "text"])
            if args["app"] != nil, !app.matches(try args.string("app")) { throw Self.changed }
            let match = try args["match"].map { _ in try args.string("match", max: 128) }
            guard args["text"] == nil || args["text"]?.bool != nil else { throw AgentWorkError.invalid }
            let view = try await inspect(app, match, args["text"]?.bool == true)
            try turn.validate()
            guard app == front(), view.app == app, available() else { throw Self.changed }
            turn.window = view
            return .init(data: ["application": .string(app.name), "bundleID": .string(app.bundle),
                "window": .string(view.title), "controls": .array(view.controls.map(\.result)), "partial": .bool(view.truncated)])
        case .macAction:
            try args.check(["id", "action", "text"])
            let id = try args.string("id", max: 60)
            guard let window = prior, window.app == app, window.created.duration(to: .now) < .seconds(90),
                  let target = window.controls.first(where: { $0.id == id }) else { throw Self.changed }
            guard let action = Operation(rawValue: try args.string("action")),
                  target.actions.contains(action), (action == .setText) == (args["text"] != nil) else {
                throw AgentWorkError.invalid
            }
            let text = try args["text"].map { _ in try args.string("text", max: 8_192) }
            guard app.bundle != "com.apple.systempreferences" else { throw Self.protected }
            try turn.validate()
            try await target.perform(action, text)
            // This is a receipt for the UI action only. Network delivery can
            // only be established by a connector or another observation.
            return .init(data: ["application": .string(app.name), "control": .string(target.label),
                                "performed": .string(action.rawValue), "deliveryVerified": .bool(false)],
                         performed: true)
        default: throw AgentWorkError.invalid
        }
    }

    nonisolated static func sensitive(_ bundle: String) -> Bool {
        let name = bundle.lowercased()
        return ["com.apple.securityagent", "com.apple.loginwindow", "com.apple.passwords",
                "com.apple.keychainaccess", "com.apple.localauthentication.uiagent",
                "com.apple.coreauthui"].contains(name)
    }
}
