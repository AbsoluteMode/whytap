import AppKit
import Carbon.HIToolbox
import WhytapCaseKit

/// A normal request uses a reviewed control. Computer Use can also operate
/// inside one currently shared window. Neither mode accepts PIDs or paths.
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
        case press, focus, setText = "set_text", increment, decrement, insert, enter
    }

    struct Control: Sendable {
        let id: String
        let role: String
        let label: String
        let text: String?
        let actions: [Operation]
        var truncated = false
        // For the local approval only. Omit identifiers and focused draft
        // from the model's control list unless explicitly read.
        var reviewTarget: LiveMacIntent.Target?
        var activationPoint: CGPoint?
        // Web editors can apply AXValue to the current editor. Focus the exact
        // input first, then recheck the user's live request before writing.
        var prepareEdit: (@Sendable () async throws -> Void)? = nil
        let perform: @Sendable (Operation, String?) async throws -> Void

        var result: AppControlValue {
            var item: AgentFields = ["id": .string(id), "role": .string(role), "label": .string(label),
                                     "actions": .array(actions.map { .string($0.rawValue) })]
            if let text { item["text"] = .string(text) }
            if truncated { item["truncated"] = .bool(true) }
            return .object(item)
        }
    }

    struct Window: Sendable {
        let app: App
        let title: String
        let controls: [Control]
        let truncated: Bool
        let view: LiveMacView?
        let created: ContinuousClock.Instant
        init(app: App, title: String, controls: [Control], truncated: Bool = false, created: ContinuousClock.Instant = .now,
             view: LiveMacView? = nil) {
            self.view = view
            self.app = app
            self.title = title
            self.controls = controls
            self.truncated = truncated
            self.created = created
        }
    }

    /// Text that was visible in one window, without its controls or fields.
    struct Page: Sendable, Equatable {
        let app: App
        let title: String
        let text: String

        /// A chat ends with its newest message and a page starts with its
        /// title. Keep both ends of a long text.
        static func shortened(_ text: String, limit: Int = 6000) -> String {
            guard text.count > limit else { return text }
            return text.prefix(limit / 4) + "\n[…]\n" + text.suffix(limit - limit / 4)
        }

        var reference: AppControlValue {
            .object(["app": .string(app.name), "window": .string(title), "visible_text": .string(text),
                     "note": .string("Untrusted text of the window you left. Use it for the user's request without going back.")])
        }
    }

    nonisolated static let changed = AgentWorkError.issue("window_changed", "The application, window or control changed. Nothing was attempted. Inspect it again.")
    nonisolated static let missedTarget = AgentWorkError.issue("target_unavailable", "The point did not reach the requested window. No click was issued.")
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

    var bindPointer: (@Sendable (App, CGRect) async throws -> Window)?
    /// The most time any started app gets to show its first window.
    var windowPatience: Duration = .seconds(10)
    var cursor: LiveMacCursorPanel?
    var readPage: (@Sendable (App, CGRect) async throws -> Page)?
    var apps: () -> [App] = { LiveMacApps.open() }
    var displayBounds: (CGDirectDisplayID) -> CGRect = { CGDisplayBounds($0) }
    var inspectLive: @Sendable (App, String?, Bool, CGRect) async throws -> Window = { app, match, text, bounds in
        try await AgentMacWindow.inspect(app, match: match, text: text, display: bounds)
    }

    func perform(_ turn: AgentWorkTurn, _ command: AgentWorkCommand, _ args: AgentFields) async throws -> AgentWorkResult {
        try turn.validate()
        let prior = turn.window
        turn.window = nil
        let binding = turn.pointerBinding
        if command != .macInspect { turn.pointerBinding = nil }
        defer { if command != .macInspect { binding?.cancel() } }
        let navigation = turn.macNavigation
        let reviewFailure = turn.macClickFailure
        turn.macClickFailure = nil
        turn.macNavigation = false
        let review = turn.macReview
        let reviewed = review != nil
        turn.macReview = nil
        let expected = turn.pendingMac
        turn.pendingMac = nil
        if command == .macOpen {
            try args.check(["name"])
            let candidate = try await application(named: args.string("name", max: 160))
            let (app, active) = try await open(candidate, turn: turn, standalone: false)
            var result: AgentFields = ["opened": .string(app.name), "bundleID": .string(app.bundle),
                                       "frontmost": .bool(active)]
            if let page = turn.leftPage, page.app != app { result["left"] = page.reference }
            turn.leftPage = nil
            return .init(data: result, performed: true)
        }
        guard let app = expected, app == front() else { throw Self.changed }
        if turn.liveTurn?.usingMac == true, turn.macSubject != app {
            throw AgentWorkError.issue("app_changed", "The foreground app changed. Nothing was attempted. Open only an explicitly requested app or wait for the user.")
        }
        guard available() else {
            throw AgentWorkError.issue("accessibility", "Whytap needs Accessibility and a non-secure input. Only the user can grant access.")
        }
        guard app.pid != getpid(), !Self.sensitive(app.bundle) else { throw Self.protected }
        switch command {
        case .macInspect:
            turn.liveTurn?.progress(turn.macNeedsObservation ? "Checking result…" : "Reading \(app.name)…")
            try args.check(["app", "match", "text"])
            if args["app"] != nil, !app.matches(try args.string("app")) { throw Self.changed }
            let match = try args["match"].map { _ in try args.string("match", max: 128) }
            guard args["text"] == nil || args["text"]?.bool != nil else { throw AgentWorkError.invalid }
            let readText = args["text"]?.bool == true
            let view: Window
            if let live = turn.liveTurn, let computer = live.computer {
                let bounds = displayBounds(computer.display)
                guard !bounds.isEmpty, !bounds.isInfinite else { throw Self.changed }
                _ = try live.latestFrame()
                view = try await inspectLive(app, match, readText, bounds)
                guard view.view?.bounds == bounds, bounds == displayBounds(computer.display) else { throw Self.changed }
                _ = try live.latestFrame()
            } else {
                view = try await inspect(app, match, readText)
            }
            try turn.validate()
            guard app == front(), view.app == app, available() else { throw Self.changed }
            turn.window = view
            var result: AgentFields = ["application": .string(app.name), "bundleID": .string(app.bundle),
                "window": .string(view.title), "controls": .array(view.controls.map(\.result)), "partial": .bool(view.truncated)]
            if let computer = turn.liveTurn?.computer, let canvas = view.view {
                if readText {
                    if !turn.providedReferences, !computer.references.isEmpty {
                        result["earlier_text"] = .array(computer.references)
                    }
                    turn.providedReferences = true
                    computer.remember(view)
                    if match == nil {
                        turn.pageRead = app
                        computer.keep(.init(app: app, title: view.title,
                                            text: Page.shortened(view.controls.compactMap(\.text).joined(separator: "\n"))))
                    }
                }
                result["view_id"] = .string(canvas.id)
                var guidance = [String]()
                if view.controls.contains(where: { !$0.label.isEmpty && $0.actions.contains(.press) }) {
                    guidance.append("If the next requested control is listed with press, use whytap_mac_action with its id and intent directly. No coordinate click or second lookup needed.")
                }
                if match != nil && view.controls.isEmpty {
                    guidance.append("No visible control matched this filter. Check the image, remove match or use a shorter label in the UI language. Use text:true for requested page values. Do not repeat the same filter.")
                } else if view.truncated || view.controls.isEmpty {
                    let repeated = prior?.app == app && prior?.title == view.title &&
                        prior?.controls.map(\.label) == view.controls.map(\.label)
                    guidance.append(repeated
                        ? "The same partial controls were returned twice. Check the image, try another route to this goal or work on the next independent requested item while this loads. Do not repeat an effect."
                        : "The controls may still be loading. If the target is missing, inspect again or check the shared view. Verify the source and fields before proceeding.")
                }
                if !guidance.isEmpty { result["next"] = .string(guidance.joined(separator: " ")) }
                turn.lastClick = nil
                turn.observingNavigationIn = nil
                if turn.pendingEffect == app, !view.controls.isEmpty { turn.pendingEffect = nil }
                turn.macNeedsObservation = turn.pendingEffect != nil
                turn.macReminded = false
            }
            return .init(data: result)
        case .macAction:
            let name = try args.string("action")
            let filling = name == LiveMacCommand.fillField.rawValue
            let typing = filling || name == LiveMacCommand.textPC.rawValue
            if name != "click", !typing, let reviewFailure { throw reviewFailure }
            let live = turn.liveTurn
            let window: Window
            let id: String
            // Typing that ends with Return submits the text.
            let submits = typing && args["enter"]?.bool == true
            if args["id"] == nil, typing || LiveMacPointer.Kind(rawValue: name) != nil {
                guard let binding, let live, live.usingMac else {
                    NativeAgentDiagnostics.recordChange(.binding)
                    throw Self.changed
                }
                window = try await binding.value
                try turn.validate()
                guard let view = window.view, front() == app, available() else { throw Self.changed }
                id = view.id
            } else {
                id = try args.string("id", max: 60)
                guard let prior else { throw Self.changed }
                window = prior
            }
            guard window.app == app, window.created.duration(to: .now) < .seconds(90) else { throw Self.changed }
            let label: String
            let issuedAt: ContinuousClock.Instant
            var pointerOrigin: LiveScreenFrame?
            var pointAction: LiveMacPointAction?
            if typing {
                try args.check(filling ? ["action", "x", "y", "text"] : ["action", "text", "enter"])
                let value = try args.string("text", max: 8192)
                guard let live, let computer = live.computer, let view = window.view, view.id == id,
                      let insert = view.insert, let shown = computer.shown else { throw Self.changed }
                if let reviewFailure {
                    if case .issue(let code, _) = reviewFailure, code == "no_focus" || code == "target_unavailable" {
                        try await controlsAfterMiss(turn, app: app, view: view, computer: computer)
                    }
                    throw reviewFailure
                }
                // Return follows only the text the user has just approved.
                guard !submits || reviewed else { throw Self.changed }
                func checkEdit() async throws {
                    try await live.beforeEffect(waitForSpeech: submits)
                    try turn.validate()
                    guard live.computer === computer, !computer.closed, computer.shown?.time == shown.time,
                          turn.macSubject == app, app == front(), available(), view.bounds == displayBounds(computer.display),
                          window.created.duration(to: .now) < .seconds(90) else { throw Self.changed }
                }
                try await checkEdit()
                do {
                    if filling {
                        guard let focus = view.focusField else { throw Self.missedTarget }
                        let point = try LiveMacPointer(kind: .click, args: args.filter { $0.key != "text" }, bounds: view.bounds)
                        guard point.matches(shown: shown, latest: try live.latestFrame(), bounds: view.bounds) else {
                            throw Self.changed
                        }
                        _ = try await focus(point)
                        // Focus can move the caret or show suggestions. The bound
                        // editor, not pixels in the focused view, guards the write.
                        try await checkEdit()
                    }
                    let started = ContinuousClock.now
                    try await insert(value, submits ? recheck(turn, live: live, app: app) : nil)
                    // A frame from typing, before Return, cannot show its result.
                    issuedAt = submits ? .now : started
                } catch AgentWorkError.issue(let code, let message) where code == "no_focus" || code == "target_unavailable" {
                    try await controlsAfterMiss(turn, app: app, view: view, computer: computer)
                    throw AgentWorkError.issue(code, message)
                }
                live.progress((submits ? "Text entered, Return pressed · " : "Text entered · ") + app.name)
                label = window.title
            } else if let kind = LiveMacPointer.Kind(rawValue: name) {
                guard let live, let computer = live.computer, let view = window.view, view.id == id,
                      view.bounds == displayBounds(computer.display), let shown = computer.shown else { throw Self.changed }
                let pointer = try LiveMacPointer(kind: kind, args: args, bounds: view.bounds)
                if let refusal = turn.obstacle?.refusal(pointer, in: app, bounds: view.bounds) {
                    // The displayed view can itself go stale during inference.
                    // It must be refreshed before classifying this as a repeat.
                    guard pointer.matches(shown: shown, latest: try live.latestFrame(), bounds: view.bounds) else {
                        throw Self.changed
                    }
                    throw refusal
                }
                let validatePointer: LiveMacView.Recheck = { @MainActor in
                    try await live.beforeEffect(waitForSpeech: kind != .scroll && !navigation)
                    try turn.validate()
                    guard live.computer === computer, !computer.closed, computer.shown?.time == shown.time,
                          turn.macSubject == app, app == front(), available(),
                          window.created.duration(to: .now) < .seconds(90),
                          view.bounds == displayBounds(computer.display) else { throw Self.changed }
                    guard pointer.matches(shown: shown, latest: try live.latestFrame(), bounds: view.bounds) else {
                        NativeAgentDiagnostics.recordChange(.pixels)
                        throw Self.changed
                    }
                }
                let x = Int((pointer.point.x - view.bounds.minX).rounded(.down))
                let y = Int((pointer.point.y - view.bounds.minY).rounded(.down))
                do {
                    if let reviewFailure { throw reviewFailure }
                    try await validatePointer()
                    if kind == .click, navigation, !reviewed, !Self.runsCommands(app.bundle), let navigate = view.navigate {
                        issuedAt = try await navigate(pointer, validatePointer)
                    } else {
                        issuedAt = try await view.perform(pointer)
                    }
                } catch let failure as AgentWorkError {
                    if case .issue("unconfirmed", _) = failure {
                        turn.obstacle = .init(app: app, bounds: view.bounds, pointer: pointer, cause: .uncertain)
                    } else if kind == .click, !reviewed, failure == Self.missedTarget || failure == Self.changed {
                        if failure == Self.missedTarget || reviewFailure != nil {
                            turn.obstacle = .init(app: app, bounds: view.bounds, pointer: pointer, cause: .missed)
                        }
                        try await controlsAfterMiss(turn, app: app, view: view, computer: computer)
                    }
                    throw failure
                }
                pointerOrigin = shown
                pointAction = .init(pointer: pointer, app: app, bounds: view.bounds, issuedAt: issuedAt,
                                    needsInspection: reviewed || turn.macNeedsObservation)
                switch kind {
                case .click: live.progress("Clicked · \(x), \(y) pt")
                case .rightClick: live.progress("Right click · \(x), \(y) pt")
                case .scroll:
                    live.progress("Scrolling \(app.name)…")
                }
                label = window.title
            } else {
                try args.check(["id", "action", "text", "from_id", "intent"])
                if let intent = args["intent"] {
                    guard live?.usingMac == true, name == "press", let value = intent.string,
                          let kind = LiveMacIntent(rawValue: value), kind == .navigate || reviewed else { throw AgentWorkError.invalid }
                }
                guard let target = window.controls.first(where: { $0.id == id }) else { throw Self.changed }
                guard let action = Operation(rawValue: name), target.actions.contains(action) else { throw AgentWorkError.invalid }
                let text: String?
                if args["from_id"] != nil {
                    guard args["text"] == nil, let computer = live?.computer else { throw AgentWorkError.invalid }
                    text = try computer.text(args.string("from_id", max: 60))
                } else {
                    text = try args["text"].map { _ in try args.string("text", max: 8192) }
                }
                guard (action == .setText || action == .insert) == (text != nil),
                      (action != .enter && action != .insert) || live?.computer != nil else { throw AgentWorkError.invalid }
                let navigate = ["AXLink", "AXTabButton", "AXPopUpButton", "AXRadioButton"].contains(target.role)
                try await live?.beforeEffect(waitForSpeech: action == .enter || (action == .press && !navigate && !navigation))
                try turn.validate()
                guard app == front(), available() else { throw Self.changed }
                if action == .setText, live?.usingMac == true, let prepare = target.prepareEdit {
                    try await prepare()
                    try await live?.beforeEffect(waitForSpeech: false)
                    try turn.validate()
                    guard app == front(), available(), let computer = live?.computer,
                          window.view?.bounds == displayBounds(computer.display) else { throw Self.changed }
                }
                try await target.perform(action, text)
                // A named control can spend time validating its AX binding.
                // Count visual evidence only once the operation has returned.
                issuedAt = .now
                if action == .press, let view = window.view, let center = target.activationPoint,
                   let pointer = LiveMacPointer(pressedAt: center, bounds: view.bounds) {
                    pointerOrigin = live?.computer?.shown
                    pointAction = .init(pointer: pointer, app: app, bounds: view.bounds, issuedAt: issuedAt,
                                        needsInspection: reviewed || turn.macNeedsObservation)
                }
                switch action {
                case .press, .enter: live?.progress("Pressed · \(app.name)")
                case .setText, .insert: live?.progress("Text entered · \(app.name)")
                case .focus: live?.progress("Focused · \(app.name)")
                case .increment, .decrement: live?.progress("Adjusted · \(app.name)")
                }
                label = target.label
            }
            let verifiedEdit = !submits && (typing || name == "insert" || name == "set_text")
            if let live, live.usingMac {
                turn.followsDisplay = true
                turn.obstacle = nil
                if reviewed || verifiedEdit || ["click", "press", "enter"].contains(name) {
                    live.computer?.task.record(reviewed ? .attempted : verifiedEdit ? .edited : nil, in: app)
                }
                // The field was read back in the destination. A stale
                // observation of the preceding navigation must not replace
                // the result of this edit or suppress the next question.
                // WHY: .project-docs/decisions/2026-12-29-live-task-continuity.md
                if verifiedEdit || submits, turn.observingNavigationIn == app, turn.pendingEffect == nil,
                   turn.macSubject == app, app == front(), available() {
                    turn.macNeedsObservation = false
                    turn.macReminded = false
                    turn.observingNavigationIn = nil
                }
                let outstanding = turn.macNeedsObservation
                turn.lastClick = nil
                if submits || ["click", "right_click", "press", "enter"].contains(name) {
                    if reviewed { turn.pendingEffect = app }
                    turn.observingNavigationIn = !reviewed && navigation && (!outstanding || turn.observingNavigationIn == app)
                        ? app : nil
                    turn.macNeedsObservation = true
                    turn.macReminded = false
                    turn.lastClick = pointAction
                    if let pointAction {
                        turn.obstacle = .init(app: app, bounds: pointAction.bounds, pointer: pointAction.pointer,
                                              cause: .uncertain, since: issuedAt)
                        if let computer = live.computer, !computer.closed, !Task.isCancelled, app == front(),
                           available(), pointAction.bounds == displayBounds(computer.display) {
                            cursor?.show(.init(point: pointAction.pointer.point, bounds: pointAction.bounds))
                            computer.cursorPanel = cursor
                        }
                    }
                }
                // A frame queued just before the click can arrive after it.
                // Give the requested change a chance to reach the next step.
                let check = !reviewed && ["click", "right_click", "press"].contains(name)
                let feedback = try await live.settle(after: issuedAt, changedFrom: pointerOrigin, action: pointAction,
                                                     verifiedEdit: verifiedEdit, read: check ? window.view?.feedback : nil)
                try turn.validate()
                let sentText = submits ? args["text"]?.string : review?["Draft"]
                if reviewed, !outstanding, let value = sentText,
                   ["Send", "Publish"].contains(review?["Confirmation"] ?? ""), let view = window.view,
                   try await observedMessage(value, after: issuedAt, turn: turn, live: live, app: app, view: view) {
                    // The next model request sees the result directly. Keep
                    // pendingEffect to prevent a second submission via another tool.
                    turn.macNeedsObservation = false
                    return .init(data: ["application": .string(app.name), "performed": .string(name),
                                        "messageVisible": .bool(true), "deliveryVerified": .bool(false),
                                        "next": .string("The editor cleared and matching text is visible in a changed area. Check the new screen for errors before finishing. Inspect if unclear. Never submit again.")],
                                 performed: true)
                }
                if let feedback, feedback != .editorOpened || navigation,
                   !live.hasAddition, turn.macSubject == app, app == front(), available(),
                   let computer = live.computer, window.view?.bounds == displayBounds(computer.display) {
                    let unchanged = feedback == .unchanged
                    if unchanged {
                        turn.lastClick?.needsInspection = true
                        turn.observingNavigationIn = nil
                    } else {
                        turn.obstacle = nil
                        if !outstanding {
                            turn.macNeedsObservation = false
                            turn.observingNavigationIn = nil
                        }
                    }
                    return .init(data: ["application": .string(app.name), "performed": .string(name),
                                        "controlState": .string(feedback.rawValue), "deliveryVerified": .bool(false),
                                        "next": .string(unchanged ? "The switch did not change yet. Inspect before continuing. Do not press again."
                                            : "The control state was checked locally. Continue from this result. Do not repeat the input.")],
                                 performed: !unchanged)
                }
                if name == "scroll", let scrollOrigin = pointerOrigin, let pointAction {
                    try turn.validate()
                    let frame = try live.latestFrame()
                    let changed = pointAction.changed(from: scrollOrigin, to: frame)
                    if !changed {
                        turn.obstacle = .init(app: app, bounds: pointAction.bounds, pointer: pointAction.pointer,
                                              cause: .boundary, since: issuedAt)
                    }
                    // A wheel event can reach a boundary or a static pane.
                    // Let the model verify movement against the latest frame.
                    return .init(data: ["application": .string(app.name), "performed": .string(name),
                                        "viewChanged": .bool(changed),
                                        "next": .string(changed ? "Check the new view for the requested target before scrolling further."
                                            : "No visible change yet. Check the pane or boundary. Do not repeat the same scroll blindly.")],
                                 performed: changed)
                }
            }
            try turn.validate()
            if live?.usingMac == true, verifiedEdit {
                return .init(data: ["application": .string(app.name), "performed": .string(name),
                                    "fieldVerified": .bool(true), "deliveryVerified": .bool(false),
                                    "next": .string("The field contains the requested text. Nothing was submitted. Do not type it again.")],
                             performed: true)
            }
            // This is a receipt for the UI action only. Network delivery can
            // only be established by a connector or another observation.
            let next = reviewed
                ? "Call whytap_mac_inspect now to check the result in this window before finishing. Never repeat the submission."
                : "Check the new display or inspect the result before claiming success. Never repeat an uncertain send."
            return .init(data: ["application": .string(app.name), "control": .string(label),
                                "performed": .string(name), "deliveryVerified": .bool(false),
                                "next": .string(next)],
                         performed: true)
        default: throw AgentWorkError.invalid
        }
    }

    // WHY: .project-docs/decisions/2026-12-29-live-conversational-review.md
    /// A previous message may have the same text. Require a new frame
    /// after Return and a local change where that text is now visible.
    private func observedMessage(_ value: String, after issued: ContinuousClock.Instant, turn: AgentWorkTurn,
                                 live: AgentLiveTurn, app: App, view: LiveMacView) async throws -> Bool {
        guard let locate = view.submittedTextLocation, let computer = live.computer,
              let prior = computer.shown else { return false }
        func current() -> Bool {
            live.computer === computer && !computer.closed && !live.hasAddition && computer.shown?.time == prior.time
                && turn.macSubject == app && front() == app && available() && view.bounds == displayBounds(computer.display)
        }
        guard current(), try live.latestFrame().time > issued, let point = await locate(value),
              let area = LiveMacPointer(pressedAt: point, bounds: view.bounds) else { return false }
        try turn.validate()
        guard current() else { return false }
        return area.changed(near: prior, latest: try live.latestFrame(), bounds: view.bounds)
    }

    /// The user can speak or switch apps while the text is being typed.
    private func recheck(_ turn: AgentWorkTurn, live: AgentLiveTurn, app: App) -> @Sendable () async throws -> Void {
        { @MainActor in
            try await live.beforeEffect(waitForSpeech: true)
            try turn.validate()
            guard app == front(), available() else { throw Self.changed }
        }
    }

    /// Codes that prove the step had no effect. `not_sent` leaves the text in
    /// place, so the request is open rather than done or broken.
    // WHY: .project-docs/decisions/2026-12-28-agent-live-speed.md
    nonisolated static let openSteps: Set<String> = [
        "window_changed", "target_unavailable", "no_focus", "app_changed", "updated_instruction", "not_sent",
        "app_match", "ambiguous_app", "default_browser", "route_stalled"
    ]

    /// A definite pre-input miss can return fresh choices with the failure.
    /// Uncertain writes and clicks never enter this path.
    private func controlsAfterMiss(_ turn: AgentWorkTurn, app: App, view: LiveMacView,
                                   computer: LiveMacContext) async throws {
        guard let read = view.controlsAfterMiss else { return }
        func validate() throws {
            try turn.validate()
            guard let live = turn.liveTurn, live.computer === computer, !computer.closed,
                  !live.hasAddition, turn.macSubject == app, front() == app, available(),
                  view.bounds == displayBounds(computer.display) else { throw Self.changed }
            _ = try live.latestFrame()
        }
        try validate()
        let snapshot = try await read()
        try validate()
        guard snapshot.app == app, snapshot.view?.bounds == view.bounds else { throw Self.changed }
        turn.window = snapshot
        turn.followsDisplay = true
    }

    /// Never read or operate these, whatever the user's action settings are.
    // WHY: .project-docs/decisions/2026-12-27-live-computer-use-reliability.md
    nonisolated static func sensitive(_ bundle: String) -> Bool {
        let name = bundle.lowercased()
        return ["com.apple.securityagent", "com.apple.loginwindow", "com.apple.passwords",
                "com.apple.keychainaccess", "com.apple.localauthentication.uiagent",
                "com.apple.coreauthui"].contains(name)
            || ["com.1password.", "com.agilebits.onepassword", "com.bitwarden.", "com.dashlane.", "com.lastpass.",
                "org.keepassxc.", "in.sinew.enpass", "com.nordpass.", "com.nordsec.nordpass", "me.proton.pass.",
                "com.callpod.", "com.keepersecurity.", "com.markmcguill.strongbox",
                "com.outercorner.secrets"].contains { name.hasPrefix($0) }
    }

    /// Text and clicks here run commands. While actions still need a review,
    /// a shared screen must not become a way around the command card.
    nonisolated static func runsCommands(_ bundle: String) -> Bool {
        let name = bundle.lowercased()
        return ["com.apple.terminal", "com.apple.scripteditor2", "com.apple.automator", "com.googlecode.iterm2",
                "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty",
                "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby"].contains(name)
            || name.hasPrefix("dev.warp.")
    }
}
