import AppKit
import WhytapCaseKit

/// UI callbacks are the existing app's entry points. Tests supply ports
/// with temporary stores and never install another set of hotkeys.
@MainActor
struct AgentFeatureActions {
    enum Destination: Equatable {
        case panel(HoverInlinePanel)
        case feature(AppFeature)
        case settings(SettingsWindowTab)
        case tool(HoverTool)

        init(_ args: AgentFields) throws {
            guard args.count == 1 else { throw AgentWorkError.invalid }
            if let value = args["feature"]?.string, let feature = AppFeature(rawValue: value) {
                self = .feature(feature)
            } else if let value = args["settings"]?.string, let tab = SettingsWindowTab(rawValue: value) {
                self = .settings(tab)
            } else if let value = args["tool"]?.string, let tool = HoverTool(rawValue: value) {
                switch HoverSlotRouter.effect(for: tool) {
                case .openPanel(let panel): self = .panel(panel)
                case .toggleMeetingRecord, .toggleDropMode, .openSubtitles, .quit:
                    throw AgentWorkError.issue("explicit_action", AgentFeatureIndex.purpose(tool))
                case .comingSoon: throw AgentWorkError.unavailable
                default: self = .tool(tool)
                }
            } else { throw AgentWorkError.issue("unknown_destination", "Use exactly one tool, feature or settings id from whytap_features.") }
        }
    }

    var open: @MainActor (AgentWorkTurn, Destination) async throws -> Void = { _, _ in throw AgentWorkError.unavailable }
    var history: () -> SQLiteHistoryStore? = { nil }
    var meetings: () -> MeetingsCoordinator? = { nil }
    var notes: () -> MeetingsStore? = { nil }
    var subtitles: () -> TranslationWindowController? = { nil }
    var translate: (String, TranslationTarget) async throws -> String = { text, target in
        let service = try await TranslationService.live()
        try Task.checkCancellation()
        return try await service.translate(text, target: target)
    }
    var google: (URL) -> Bool = { NSWorkspace.shared.open($0) }

    func workspace() -> AgentWorkspace {
        let camera = AgentShotCapture()
        let work = AgentWorkspace(ports: .init(
            capture: { try await camera.take($0) },
            export: { try await AgentShotOutput.deliver($0, to: $1) },
            copy: { text in
                let board = NSPasteboard.general
                board.clearContents()
                guard board.setString(text, forType: .string) else {
                    throw AgentWorkError.issue("copy_failed", "Couldn’t copy the text.")
                }
            },
            clipboard: { NSPasteboard.general },
            mac: AgentMacAccess(bindPointer: { try await AgentMacWindow.pointerWindow($0, display: $1) },
                                cursor: LiveMacCursorPanel(),
                                readPage: { try await AgentMacWindow.page($0, display: $1) }),
            feature: { try await self.perform($0, $1, $2) }
        ))
        work.clearOnSleep()
        return work
    }

    func perform(_ turn: AgentWorkTurn, _ command: AgentWorkCommand, _ args: AgentFields) async throws -> AgentWorkResult {
        try turn.validate()
        switch command {
        case .show:
            try await open(turn, Destination(args))
            try turn.validate()
            return AgentWorkResult(data: ["requested": .object(args)], performed: true)
        case .permissions, .permissionOpen, .appLocate:
            return try await AgentPermissionAccess().perform(turn, command, args)
        case .historySearch, .historyRead:
            guard let store = history() else { throw AgentWorkError.unavailable }
            return try await AgentHistoryAccess(store: store).perform(turn, command, args)
        case .meetingDraft, .meetingSave: return try await meetingNote(turn, command, args)
        case .translate: return try await translation(turn, args)
        case .subtitles:
            guard let controller = subtitles() else { throw AgentWorkError.unavailable }
            return try await subtitleAction(controller, args: args)
        case .recording:
            guard let coordinator = meetings() else { throw AgentWorkError.unavailable }
            return try await Self.recording(coordinator, args: args)
        case .calendar: return try await AgentDayView.read(turn, args)
        case .calendarSave: return try AgentDayView.save(turn, args, store: .shared)
        case .costs: return try await AgentDashboard.costs(args, store: .shared)
        case .notifications: return try AgentDashboard.notifications(args, hub: .shared)
        case .monitor: return try await AgentDashboard.monitor(args, store: MonitorStore())
        case .display, .preferences, .changePreference, .switchWords:
            return try await AgentPreferenceActions().perform(command, args)
        case .google:
            try args.check(["query"])
            guard UserPreferencesCache.shared.currentGoogleEnabled else {
                throw AgentWorkError.issue("disabled", "Google search is off. Ask before enabling it.")
            }
            guard let url = GoogleSearchURL.make(query: try args.string("query", max: 2048)), google(url) else {
                throw AgentWorkError.issue("open_failed", "Couldn’t open the search.")
            }
            return AgentWorkResult(data: ["opened": .bool(true)], performed: true)
        default: throw AgentWorkError.invalid
        }
    }

    func translation(_ turn: AgentWorkTurn, _ args: AgentFields) async throws -> AgentWorkResult {
        let language = try args.string("target", max: 24)
        guard let target = AppLanguage.find(code: language) else {
            throw AgentWorkError.issue("unknown_language", "Use the target language code supported by Whytap.")
        }
        let original: AgentDraft?
        let text: String
        if args["id"] != nil {
            try args.check(["id", "revision", "target"])
            let draft = turn.store.drafts[try turn.findDraft(args, checkRevision: true)]
            original = draft
            text = draft.text
        } else {
            try args.check(["text", "target"])
            original = nil
            text = try args.string("text", max: AgentDraft.limit)
        }
        guard text.count <= TextTranslationModel.inputLimit else {
            throw AgentWorkError.issue("too_long", "Translate a shorter selection.")
        }
        let result: String
        do { result = try await translate(text, .language(target.code)) }
        catch is CancellationError { throw AgentWorkError.cancelled }
        catch { throw AgentWorkError.issue("translation_failed", "Whytap Translate could not translate this text. Check its model and connection.") }
        try turn.validate()
        guard let original else { return try turn.createDraft(result) }
        let index = try turn.findDraft(args, checkRevision: true)
        if result == original.text { return AgentWorkResult(data: original.metadata) }
        try AgentDraft.validate(result)
        turn.store.drafts[index].history.replace(result)
        turn.store.current = String(original.id)
        return AgentWorkResult(data: turn.store.drafts[index].metadata, performed: true)
    }

    func subtitleAction(_ controller: TranslationWindowController, args: AgentFields) async throws -> AgentWorkResult {
        try args.check(["action"])
        let action = try args.choice("action", ["status", "start", "stop", "read"])
        let model = controller.subtitles
        var changed = false
        if action == "read" {
            let rows: [AppControlValue] = model.lines.suffix(20).map {
                .object(["source": .string(String($0.source.prefix(500))),
                         "translation": $0.translation.map { .string(String($0.prefix(500))) } ?? .null])
            }
            return AgentWorkResult(data: ["lines": .array(rows), "phase": .string(String(describing: model.phase))])
        }
        if action == "start", !model.phase.isRunning {
            guard model.phase != .finishing else { throw AgentWorkError.busy }
            controller.show(.subtitles)
            let _ = model.start()
            // Never label a pending connection as a recording.
            for _ in 0..<80 where model.phase == .connecting {
                try await Task.sleep(for: .milliseconds(75))
            }
            guard model.phase != .failed else {
                throw AgentWorkError.issue("subtitles_failed", "Subtitles couldn’t start. Check the Subtitles panel for setup or permission errors.")
            }
            changed = model.phase == .listening
        } else if action == "stop", model.phase.isRunning {
            model.perform(model.sessionAction)
            changed = !model.phase.isRunning
        }
        return AgentWorkResult(data: ["phase": .string(String(describing: model.phase)), "changed": .bool(changed)],
                               performed: changed)
    }

    static func recording(_ coordinator: MeetingsCoordinator, args: AgentFields) async throws -> AgentWorkResult {
        try args.check(["action"])
        let action = try args.choice("action", ["status", "start", "stop"])
        let wasRecording = coordinator.isRecording
        if action != "status", (action == "start") != wasRecording {
            guard !coordinator.hasRecordingInProgress || wasRecording else { throw AgentWorkError.busy }
            if !wasRecording && !UserPreferencesCache.shared.currentMeetingsEnabled {
                throw AgentWorkError.issue("disabled", "Meeting Notes is off. Ask before turning it on.")
            }
            // Synchronous state check and entry on the main actor. A repeated
            // start must not become stop, nor a repeated stop become start.
            try Task.checkCancellation()
            await coordinator.toggleManualRecording()
        }
        let active = coordinator.isRecording
        let changed = active != wasRecording
        let phase = active ? "recording" : coordinator.hasRecordingInProgress ? "starting" : "idle"
        return AgentWorkResult(data: ["phase": .string(phase), "changed": .bool(changed)],
                               performed: changed && (active == (action == "start")))
    }
}
