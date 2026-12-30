import AppKit
import Security
import WhytapCaseKit
import os.log

// WHY: .project-docs/decisions/2026-12-26-live-mac.md
/// A complete, single app-opening request from the user. The local route
/// never parses history, a model reply, a window title or an image.
struct LiveMacLaunch {
    let name: String
    let russian: Bool
    let startsComputer: Bool

    static func browser(_ name: String) -> Bool {
        switch name.lowercased() {
        case "browser", "web browser", "default browser", "default web browser",
             "браузер", "веб-браузер", "браузер по умолчанию": true
        default: false
        }
    }

    static func application(_ name: String) -> String {
        switch name.lowercased() {
        case "системные настройки", "настройки системы", "system preferences": "System Settings"
        case "сафари", "safari", "сафари браузер", "браузер сафари", "браузер safari": "Safari"
        case "хром", "гугл хром", "chrome", "google chrome", "браузер хром": "Google Chrome"
        case "фаерфокс", "файрфокс", "firefox": "Firefox"
        case "дискорд", "discord": "Discord"
        case "телеграм", "телеграмм", "telegram": "Telegram"
        default: name
        }
    }

    // In ordinary Live, take the shortcut only for an already permitted
    // local app launch. Leave any review decision to the normal tool flow.
    func permitted(in directory: URL) -> Bool {
        let command = AgentWorkCommand.macOpen
        guard command.policy == .local,
              case .allow = AgentActionPolicy.claude(tool: "mcp__whytap__" + command.name,
                                                     input: ["name": name], workspace: directory)
        else { return false }
        return true
    }

    init?(_ prompt: String) {
        let prefix = "User request:\n"
        guard prompt.hasPrefix(prefix), prompt.utf8.count <= 384 else { return nil }
        var request = String(prompt.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        guard !request.isEmpty, request.rangeOfCharacter(from: .newlines) == nil else { return nil }
        // A standalone request to enter Computer Use and open ONE app
        // already names both the tool and the target. Never infer a screen
        // grant from an ordinary launch, a quotation or a later clause.
        // WHY: .project-docs/decisions/2026-12-29-live-task-continuity.md
        let mode = [
            #"^(?:(?:так|ну|давай|please|пожалуйста)[, ]+){0,2}"#,
            #"(?:(?:войди в|перейди в|включи|запусти|через|в режиме|use|enter|start|using|in) )?"#,
            #"(?:computer|компьютер)[ -](?:use|[юу]з)(?: mode)?(?:[.,! ]+)(?:(?:и|and|then) )?"#
        ].joined()
        if let start = request.range(of: mode, options: [.regularExpression, .caseInsensitive]) {
            request.removeSubrange(start)
            startsComputer = true
        } else {
            startsComputer = false
        }
        // No substring matching. Questions about how to launch, negative
        // commands and multi-step instructions go to the full Agent.
        let pattern = [
            #"^(?:(?:привет|здравствуй|здравствуйте|ага|а|давай|hi|hello|hey)[,.!? ]+)?"#,
            #"(?:(?:пожалуйста|please)[, ]+)?"#,
            #"(?:(?:(?:ты )?(?:можешь|можете|мог бы ты)|(?:can|could|would) you)(?:,? (?:пожалуйста|please))?[, ]+)?"#,
            startsComputer ? "(?:зайди(?:те)? в|перейди(?:те)? в|открой(?:те)?|запусти(?:те)?|open|launch|start|go to)" :
                #"(?:открой(?:те)?|открыть|запусти(?:те)?|запустить|включи(?:те)?(?= (?:discord|дискорд|telegram|телеграмм?)[!.? ]*$)|open|launch|start)"#,
            #"(?:[, ]+(?:мне|пожалуйста|please|the|my|a)){0,2}[, ]+"#,
            #"([\p{L}\p{N}][\p{L}\p{N} -]{0,100}?)(?:[, ]+(?:пожалуйста|please|for me|теперь))?[!.? ]*$"#
        ].joined()
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: request, range: NSRange(request.startIndex..., in: request)),
              let range = Range(m.range(at: 1), in: request) else { return nil }
        let target = request[range].split(separator: " ").joined(separator: " ")
        guard !target.isEmpty, !target.split(separator: " ").contains(where: {
            ["и", "или", "если", "не", "and", "or", "if", "not", "then"].contains($0.lowercased())
        }) else { return nil }
        name = Self.application(target)
        russian = request.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    }
}

extension AgentMacAccess {
    /// Resolve a default browser without picking a brand. The handler is
    /// re-read for each command so a change in System Settings takes effect.
    func application(named raw: String) async throws -> AgentPermissionAccess.Candidate {
        let running = locations.running()
        let apps: [AgentPermissionAccess.Candidate]
        if LiveMacLaunch.browser(raw) {
            guard let url = locations.browser()?.resolvingSymlinksInPath(), url.isFileURL,
                  url.pathExtension.lowercased() == "app" else {
                throw AgentWorkError.issue("default_browser", "macOS has no available HTTPS browser. Check Default web browser in System Settings.")
            }
            apps = await AgentPermissionAccess.candidates(name: url.lastPathComponent, host: nil,
                roots: [url.deletingLastPathComponent()], running: running.filter { $0.resolvingSymlinksInPath().path == url.path })
                .filter { $0.url.path == url.path }
        } else {
            let app = LiveMacLaunch.application(raw)
            let roots = locations.roots + ["/System/Applications", "/System/Applications/Utilities",
                "/Applications/Utilities", "/System/Library/CoreServices"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            // A spoken category can precede the exact app name. Keep the
            // ordinary lookup roots and require a registered HTTPS handler.
            let prefix = "браузер "
            let namedBrowser = app.lowercased().hasPrefix(prefix)
            let target = namedBrowser ? LiveMacLaunch.application(String(app.dropFirst(prefix.count))) : app
            let name = try AgentPermissionAccess.name(target)
            var matches = await AgentPermissionAccess.candidates(name: name, host: nil, roots: roots, running: running)
            if matches.isEmpty { matches = await declared(target, roots: roots, running: running) }
            if namedBrowser {
                let registered = Set(locations.browsers().map { $0.standardizedFileURL.path })
                apps = matches.filter { registered.contains($0.url.path) }
            } else if app == "Discord", let current = await Self.runningDiscord(in: matches) {
                apps = [current]
            } else {
                apps = matches
            }
        }
        guard !apps.isEmpty else {
            throw AgentWorkError.issue("app_match", "No installed application has that name. For an unspecified browser use name:browser.")
        }
        guard apps.count == 1, let candidate = apps.first else {
            let names = apps.prefix(5).map { $0.url.deletingPathExtension().lastPathComponent }.joined(separator: ", ")
            throw AgentWorkError.issue("ambiguous_app", "More than one application matches this name: \(names). Use one exact name or ask which one.")
        }
        guard candidate.identifier != Bundle.main.bundleIdentifier else {
            throw AgentWorkError.issue("whytap", "Use whytap_show to open Whytap.")
        }
        return candidate
    }

    /// The same checks as for an exact name, on the bundle that declares it.
    // WHY: .project-docs/decisions/2026-12-28-agent-initiative.md
    private func declared(_ name: String, roots: [URL], running: [URL]) async -> [AgentPermissionAccess.Candidate] {
        var found = [AgentPermissionAccess.Candidate]()
        for url in await LiveMacApps.find(name, roots: roots, running: running) {
            found += await AgentPermissionAccess.candidates(name: url.lastPathComponent, host: nil,
                roots: [url.deletingLastPathComponent()], running: running).filter { $0.url.path == url.path }
        }
        return found
    }

    // Discord's /Applications launcher and its versioned, already running
    // client can have identical names. Only collapse this one signed pair.
    // Other duplicates, unsigned copies and ambiguous matches still ask.
    nonisolated private static func runningDiscord(in apps: [AgentPermissionAccess.Candidate]) async -> AgentPermissionAccess.Candidate? {
        guard apps.count == 2, apps.allSatisfy({ $0.identifier == "com.hnc.Discord" }),
              let current = apps.first(where: { $0.running }),
              apps.contains(where: { !$0.running && $0.url.path == "/Applications/Discord.app" }) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            let rule = #"anchor apple generic and identifier "com.hnc.Discord" and certificate leaf[subject.OU] = "53Q6R32WPB""#
            var requirement: SecRequirement?
            guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
                  let requirement else { return nil }
            for candidate in apps {
                var code: SecStaticCode?
                guard SecStaticCodeCreateWithPath(candidate.url as CFURL, [], &code) == errSecSuccess,
                      let code, SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess else { return nil }
            }
            return current
        }.value
    }

    /// The next step sees the new app only. Keep the words of the window that
    /// the model was just shown, so it need not come back for them.
    // WHY: .project-docs/decisions/2026-12-28-agent-initiative.md
    private func readBeforeLeaving(_ turn: AgentWorkTurn, for candidate: AgentPermissionAccess.Candidate) async {
        turn.leftPage = nil
        guard let readPage, let live = turn.liveTurn, live.usingMac, let computer = live.computer, computer.shown != nil,
              let app = turn.macSubject, app == front(), app.bundle != candidate.identifier, turn.pageRead != app,
              available(), app.pid != getpid(), !Self.sensitive(app.bundle),
              let page = try? await readPage(app, displayBounds(computer.display)), page.app == app, !page.text.isEmpty,
              !computer.closed, live.computer === computer, (try? turn.validate()) != nil else { return }
        turn.leftPage = page
        turn.pageRead = app
        computer.keep(page)
    }

    func open(_ candidate: AgentPermissionAccess.Candidate, turn: AgentWorkTurn, standalone: Bool) async throws -> (App, Bool) {
        try turn.validate()
        guard turn.allowActions else { throw AgentWorkError.unavailable }
        if !standalone { await readBeforeLeaving(turn, for: candidate) }
        try await turn.liveTurn?.beforeEffect(waitForSpeech: false)
        try turn.validate()
        guard turn.liveTurn?.hasAddition != true else {
            throw AgentWorkError.issue("updated_instruction", "Nothing was opened. Apply the user's latest direction first.")
        }
        let title = candidate.url.deletingPathExtension().lastPathComponent
        turn.liveTurn?.progress("Opening \(title)…")
        let issuedAt = ContinuousClock.now
        let app = try await launch(candidate)
        if let live = turn.liveTurn, live.canOperate {
            turn.lastClick = nil
            if turn.macSubject != app { turn.obstacle = nil }
            turn.macSubject = app
            live.follow(app)
            if !standalone && live.usingMac {
                turn.followsDisplay = true
                try await live.settle(after: issuedAt)
            }
        }
        try turn.validate()
        // The launch completion and foreground transition are independent.
        // Never report a background process as the new front window.
        let limit = ContinuousClock.now.advanced(by: .milliseconds(750))
        while front() != app, .now < limit, standalone || turn.liveTurn?.canOperate == true {
            if turn.liveTurn?.hasAddition == true { break }
            try await Task.sleep(for: .milliseconds(30))
            try turn.validate()
        }
        let active = front() == app
        // The model already sees this display. Let its next picture show
        // the window, not the moment before it. It can wait on its own too.
        if active, !standalone, let live = turn.liveTurn, live.usingMac {
            let asked = ContinuousClock.now
            if try await firstWindow(of: app, turn: turn, patience: .seconds(4)) == .ready, asked.duration(to: .now) >= .milliseconds(100) {
                try await live.settle(after: .now)
            }
        }
        turn.liveTurn?.progress(active ? "Opened \(app.name)" : "\(app.name) in background")
        return (app, active)
    }

    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "agent")

    enum FirstWindow: String {
        case ready, starting, background, elsewhere, restricted

        /// For the model. Nothing here ends the task.
        var note: String {
            switch self {
            case .ready: return "The app's window is open."
            case .starting: return "The app is open but has not shown a window yet. No display was shared. If it is still starting, call use_computer with the same app once more. Otherwise tell the user."
            case .background: return "The requested app opened in the background. No display was shared. Do not repeat the launch."
            case .elsewhere: return "The app's window is on another display. No display was shared. Ask the user to move it to the display with Whytap."
            case .restricted: return "Secure input is on: the app or macOS is asking for a password or other private input. No display was shared. Leave that step to the user."
            }
        }

        func notice(_ app: String, russian: Bool) -> String {
            switch self {
            case .ready: return russian ? "Открыл \(app)." : "Opened \(app)."
            case .starting: return russian ? "\(app) открывается, но окна ещё нет. Попробуй через пару секунд."
                : "\(app) is opening, but its window has not appeared yet. Try again in a moment."
            case .background: return russian ? "\(app) запущен, но его окно не вышло на передний план."
                : "\(app) is running, but its window did not come to the front."
            case .elsewhere: return russian ? "Окно \(app) на другом экране. Перенеси его на экран с Whytap."
                : "The \(app) window is on another display. Move it to the display with Whytap."
            case .restricted: return russian ? "На экране ввод пароля или других личных данных. Заверши его и попробуй ещё раз."
                : "A password or other private input is on screen. Finish it and try again."
            }
        }
    }

    /// macOS brings a starting app to the front before its first window
    /// exists. Wait for that window instead of judging the app by one look.
    /// What waiting cannot fix gets only a moment to settle.
    // WHY: .project-docs/decisions/2026-12-28-agent-initiative.md
    func firstWindow(of app: App, turn: AgentWorkTurn, patience: Duration = .seconds(10)) async throws -> FirstWindow {
        // Whytap itself and protected apps have their own answer later.
        guard let bindPointer, let live = turn.liveTurn, app.pid != getpid(), !Self.sensitive(app.bundle) else { return .ready }
        func look() async -> FirstWindow {
            guard front() == app else { return .background }
            guard available() else { return .restricted }
            guard let display = live.targetDisplay else { return .ready }
            do { _ = try await bindPointer(app, displayBounds(display)) }
            catch AgentWorkError.issue("wrong_display", _) { return .elsewhere }
            catch AgentWorkError.issue("protected", _) { return .restricted }
            catch { return .starting }
            return front() == app ? .ready : .background
        }
        let limit = min(patience, windowPatience), start = ContinuousClock.now
        var state = FirstWindow.starting, since = start
        while true {
            let next = await look()
            try turn.validate()
            let now = ContinuousClock.now
            if next != state { (state, since) = (next, now) }
            if state == .ready || live.hasAddition || start.duration(to: now) >= limit
                || (state != .starting && since.duration(to: now) >= .seconds(1)) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let waited = start.duration(to: .now)
        // A fixed state and a time. Never the app or its window title.
        os_log("live_computer first_window state=%{public}@ waited_ms=%{public}d", log: Self.log, type: .default,
               state.rawValue, Int(waited / .milliseconds(1)))
        return state
    }

    enum LaunchResult {
        case foreground(String, verifiedComputerApp: String?)
        case notice(String)
    }

    func openLocally(_ request: LiveMacLaunch, turn: AgentWorkTurn,
                     options: AgentRunOptions, progress: (String) -> Void) async throws -> LaunchResult? {
        guard let live = turn.liveTurn, live == options.liveTurn, !live.usingMac || live.computer != nil,
              options.allowActions, turn.allowActions, options.onlyTools == nil, options.codexReadOnly == nil,
              options.interruptedUtterance == nil, !live.hasAddition else { return nil }
        if request.startsComputer {
            guard turn.offersMacCommands, options.imageSupport != false, available() else { return nil }
        }
        try await live.waitForScreen()
        try live.checkDelivery(route: .init(options))
        let ru = request.russian
        let browser = LiveMacLaunch.browser(request.name)
        let candidate: AgentPermissionAccess.Candidate
        do {
            candidate = try await application(named: request.name)
        } catch AgentWorkError.issue(let code, _) {
            // “Open the form” and other page instructions are not launch failures.
            if code == "app_match" && !browser && request.name != "Safari" { return nil }
            if browser {
                return .notice(ru ? "Не нашёл браузер по умолчанию. Проверь выбор браузера в настройках macOS."
                          : "No default browser found. Check your default browser in System Settings.")
            }
            if code == "ambiguous_app" {
                return .notice(ru ? "Нашёл несколько приложений с этим именем. Какое открыть?" : "Several apps have this name. Which one should I open?")
            }
            if code != "app_match" { return nil }
            return .notice(ru ? "Не нашёл Safari в приложениях macOS." : "Safari was not found on this Mac.")
        }
        try live.checkDelivery(route: .init(options))
        guard !live.hasAddition else { return nil }
        let title = candidate.url.deletingPathExtension().lastPathComponent
        progress(ru ? "Открываю \(title)" : "Opening \(title)")
        let app: App, active: Bool
        do {
            (app, active) = try await open(candidate, turn: turn, standalone: true)
        } catch is CancellationError { throw CancellationError() }
        catch {
            try turn.validate()
            return .notice(ru ? "macOS не подтвердила открытие \(title)." : "macOS did not confirm opening \(title).")
        }
        guard active else {
            return .notice(FirstWindow.background.notice(app.name, russian: ru))
        }
        // Opening the app has already happened. A complete correction
        // takes priority over starting a new display share, and the next
        // job receives it through the normal queued-speech path.
        let receipt = FirstWindow.ready.notice(app.name, russian: ru)
        let window = request.startsComputer && !live.usingMac && !live.hasAddition
            ? try await firstWindow(of: app, turn: turn) : .ready
        if request.startsComputer && !live.usingMac && !live.hasAddition {
            guard window == .ready else { return .notice(window.notice(app.name, russian: ru)) }
            let result = try await turn.enterComputer(options: options, stays: false)
            guard let computer = live.computer, !computer.closed else { return .notice(result) }
            // Use the normal first-window check even though no model
            // request is needed. Never send a frame just to finish opening.
            computer.awaitsWindow = true
            guard try await computer.prepareForRequest(live.latestFrame()) else {
                return .notice(FirstWindow.background.notice(app.name, russian: ru))
            }
            try live.checkDelivery(route: .init(options))
            return .foreground(receipt, verifiedComputerApp: app.name)
        }
        return .foreground(receipt, verifiedComputerApp: nil)
    }
}
