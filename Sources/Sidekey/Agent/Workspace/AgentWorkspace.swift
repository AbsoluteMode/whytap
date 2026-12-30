import AppKit
import WhytapCaseKit

// WHY: .project-docs/decisions/2026-12-26-agent-objects.md
/// Kept by the signed app, not by a provider instance (which may be
/// recreated between two requests). A new conversation invalidates all
/// handles. Tool output, draft text, OCR and pixels are never serialized here.
@MainActor
final class AgentWorkspace: ObservableObject {
    static var installed: AgentWorkspace?

    struct Scope: Equatable {
        let conversation: String
        let directory: URL
        let route: String
    }

    struct Ports {
        var capture: @MainActor (CGDirectDisplayID?) async throws -> AgentShotSource = { _ in throw AgentWorkError.unavailable }
        var export: @MainActor (Data, String) async throws -> String? = { _, _ in throw AgentWorkError.unavailable }
        var copy: @MainActor (String) throws -> Void = { _ in throw AgentWorkError.unavailable }
        var clipboard: @MainActor () -> NSPasteboard? = { nil }
        var mac: AgentMacAccess?
        var feature: @MainActor (AgentWorkTurn, AgentWorkCommand, AgentFields) async throws -> AgentWorkResult = { _, _, _ in
            throw AgentWorkError.unavailable
        }
    }

    let ports: Ports
    private var scope: Scope?
    private var liveConversation: UUID?
    private(set) var generation: UUID?
    private var expiry: Task<Void, Never>?
    private let lifetime: Duration
    private let clock = ContinuousClock()
    private var deadline: ContinuousClock.Instant?
    private var observers: [NSObjectProtocol] = []
    private var lockObserver: NSObjectProtocol?

    var shots: [AgentShot] = []
    var drafts: [AgentDraft] = []
    var references: [String: String] = [:]
    var events: [UUID: AgentDayView.Snapshot] = [:]
    var current: String?
    @Published private(set) var preview: AgentShotPreview?
    // References only. Pixels stay in the bounded, expiring Shot workspace.
    private var previewTurns: [String: String] = [:]

    init(ports: Ports, lifetime: Duration = .seconds(AgentSessionStore.resumeWindow)) {
        self.ports = ports
        self.lifetime = lifetime
    }

    func clearOnSleep() {
        guard observers.isEmpty else { return }
        lockObserver = DistributedNotificationCenter.default().addObserver(
            forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.clear() } }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.screensDidSleepNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.clear() }
            })
        }
    }

    deinit {
        expiry?.cancel()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        if let lockObserver { DistributedNotificationCenter.default().removeObserver(lockObserver) }
    }

    func clear() {
        expiry?.cancel()
        expiry = nil
        scope = nil
        liveConversation = nil
        generation = nil
        deadline = nil
        shots = []
        drafts = []
        references = [:]
        events = [:]
        current = nil
        previewTurns.removeAll()
        preview = nil
    }

    func begin(conversation: NativeAgentConversation, directory: URL, options: AgentRunOptions) -> AgentWorkTurn? {
        guard options.onlyTools == nil, options.codexReadOnly == nil else { return nil }
        if let live = options.liveTurn, !live.current { return nil }
        let scope = Scope(conversation: conversation.id, directory: directory.standardizedFileURL, route: conversation.route)
        // A new conversation isn't written to disk until a successful
        // reply. Keep a first, interrupted Live turn's already created
        // objects only for a correction in this exact open conversation.
        let liveID = options.liveTurn?.conversation
        let correcting = liveID != nil && liveID == liveConversation && options.interruptedUtterance != nil
            && self.scope?.route == scope.route && self.scope?.directory == scope.directory && conversation.pairs.isEmpty
        if (scope != self.scope && !correcting) || expired { clear() }
        self.scope = scope
        liveConversation = liveID
        let generation = UUID()
        self.generation = generation
        // A spoken aside can end silently. The card and hasPreview both
        // check the exact turn ID before showing or reporting a Shot.
        if options.liveTurn?.typed != false {
            previewTurns.removeAll()
            preview = nil
        }
        refresh()
        return AgentWorkTurn(store: self, generation: generation, allowActions: options.allowActions, liveTurn: options.liveTurn)
    }

    fileprivate var expired: Bool { deadline.map { clock.now >= $0 } ?? true }

    fileprivate func refresh() {
        expiry?.cancel()
        deadline = clock.now.advanced(by: lifetime)
        expiry = Task { [weak self, lifetime] in
            do { try await Task.sleep(for: lifetime) } catch { return }
            if self?.expired == true { self?.clear() }
        }
    }

    func present(_ shot: AgentShot, turn: String) {
        previewTurns = previewTurns.filter { id, _ in shots.contains { $0.id == id } }
        previewTurns[shot.id] = turn
        preview = .init(turn: turn, id: shot.id, revision: shot.revision, image: shot.rendered)
    }

    func preview(for turn: String) -> AgentShotPreview? {
        guard !expired, let shot = shots.last(where: { previewTurns[$0.id] == turn }) else { return nil }
        return .init(turn: turn, id: shot.id, revision: shot.revision, image: shot.rendered)
    }

    func currentGeneration(for item: AgentShotPreview) -> UUID? {
        guard let visible = preview(for: item.turn), visible.id == item.id,
              visible.revision == item.revision else { return nil }
        return generation
    }

    var metadata: AgentFields {
        var values: AgentFields = [
            "shots": .array(shots.map { .object(["id": .string($0.id), "revision": .int($0.revision)]) }),
            "drafts": .array(drafts.map { .object(["id": .string($0.id), "revision": .int($0.revision)]) }),
            "references": .object(references.mapValues(AppControlValue.string))
        ]
        if let current { values["current"] = .string(current) }
        return values
    }
}

struct AgentShotPreview {
    let turn: String
    let id: String
    let revision: Int
    let image: CGImage
}

struct AgentWorkResult {
    var data: AgentFields
    var image: String?
    var performed = false
    var change: String?

    @MainActor var modelResult: NativeAgentToolResult {
        .init(text: NativeAgentAppControl.encode(.success(.object(data))), image: image,
              change: change, actionSucceeded: performed, workspaceSucceeded: data["readError"] == nil)
    }
}

@MainActor
final class AgentWorkTurn {
    let store: AgentWorkspace
    let generation: UUID
    let allowActions: Bool
    let liveTurn: AgentLiveTurn?
    var pendingClipboard: AgentClipboardAccess?
    var pendingMac: AgentMacAccess.App?
    var macReview: [String: String]?
    var macClickFailure: AgentWorkError?
    var macNavigation = false
    var pointerBinding: Task<AgentMacAccess.Window, Error>?
    var macSubject: AgentMacAccess.App?
    /// Where the user was when they spoke. The Agent's own app switches
    /// do not change it.
    private(set) var spokenIn: AgentMacAccess.App?
    /// The window the Agent is about to leave, for the result of the switch.
    var leftPage: AgentMacAccess.Page?
    /// The model already has the text of this app's window in this request.
    var pageRead: AgentMacAccess.App?
    var computerStartFailure: String?
    var routeRecovery = LiveInitiative.Recovery()
    var followsDisplay = false
    var lastClick: LiveMacPointAction?
    var obstacle: LiveMacObstacle?
    var macNeedsObservation = false
    /// A reversible navigation can be superseded by a verified edit in
    /// that app. A submission or a switch that didn't change cannot.
    var observingNavigationIn: AgentMacAccess.App?
    /// A different button, keyboard action or visual refresh must not
    /// submit again before the previous reviewed result has been read.
    var pendingEffect: AgentMacAccess.App?
    var reviewedSubmissions = [LiveMacSubmission]()
    var macReminded = false
    var providedReferences = false
    var window: AgentMacAccess.Window?
    var editedDraft: String?
    var turnID: String { generation.uuidString }

    init(store: AgentWorkspace, generation: UUID, allowActions: Bool, liveTurn: AgentLiveTurn? = nil) {
        self.store = store
        self.generation = generation
        self.allowActions = allowActions
        self.liveTurn = liveTurn
        if liveTurn?.canOperate == true {
            macSubject = liveTurn?.commandApp ?? store.ports.mac?.front()
            spokenIn = macSubject
            if allowActions { liveTurn?.computer?.work = self }
        }
    }

    /// A user follow-up may refer to a newly selected app. A model request
    /// alone cannot retarget a running action after an app switch.
    func followUser() {
        routeRecovery.reset()
        guard liveTurn?.canOperate == true else { return }
        let app = liveTurn?.commandApp ?? store.ports.mac?.front()
        followsDisplay = false
        lastClick = nil
        obstacle = nil
        if macSubject != app {
            window = nil
            observingNavigationIn = nil
        }
        macSubject = app
        spokenIn = app
    }

    // The full workspace context still includes the active IDs. The native
    // wire format can place them after the cacheable instructions.
    var prompt: String { promptInstructions + referencePrompt }

    var promptInstructions: String {
        let review = liveTurn?.canOperate == true ? "" : "\nEach Mac control action needs review in the app."
        return "\n" + AgentWorkCommand.instructions + review
    }

    var referencePrompt: String {
        var values = store.metadata
        // Only the app's name. Without it the model has to guess whether the
        // thing the user talks about is already in front of them.
        // WHY: .project-docs/decisions/2026-12-28-agent-initiative.md
        if offersMacCommands, let app = spokenIn, app.pid != getpid(), !AgentMacAccess.sensitive(app.bundle) {
            values["front_app_when_user_spoke"] = app.reference
            if let step = liveTurn?.computer?.task.step(in: app) {
                values["last_computer_step"] = .string(step.rawValue)
            }
        }
        let summary = NativeAgentAppControl.encode(.success(.object(values)))
        return "\nLive object references (metadata only): \(summary)"
    }

    var offersMacCommands: Bool {
        allowActions && liveTurn?.canOperate == true && store.ports.mac?.bindPointer != nil
    }

    var hasPreview: Bool { store.preview?.turn == turnID && store.generation == generation }
    func validate() throws {
        if let liveTurn, !liveTurn.current { throw AgentWorkError.cancelled }
        guard !Task.isCancelled, store.generation == generation, !store.expired else { throw AgentWorkError.cancelled }
    }

    func finish() {
        pointerBinding?.cancel()
        pointerBinding = nil
        if store.generation == generation { store.refresh() }
    }

    /// Only identifiers from a successful native operation, never the
    /// title, transcript or text supplied by a provider.
    func remember(_ operation: String, response: AppControlResponse, preservingWorkingCopy: Bool = false) {
        guard response.ok, (try? validate()) != nil, let data = response.data.object else { return }
        let candidate: String?
        let kind: String
        switch operation {
        case "todo_add", "todo_list", "todo_update", "todo_log":
            kind = "task"
            let items = data["tasks"]?.array ?? []
            candidate = data["task"]?.object?["id"]?.string ?? (items.count == 1 ? items.first?.object?["id"]?.string : nil)
        case "meeting_get", "meeting_open", "meeting_transcript", "meetings_search":
            kind = "meeting"
            let items = data["meetings"]?.array ?? []
            candidate = data["id"]?.string ?? data["meeting"]?.object?["id"]?.string
                ?? (items.count == 1 ? items.first?.object?["id"]?.string : nil)
        default: return
        }
        guard let id = candidate, UUID(uuidString: id) != nil else { return }
        store.references[kind] = id
        // A standalone list is a lookup between edits. Keep the image or text
        // the user was editing as the target of their next correction.
        if preservingWorkingCopy, let current = store.current,
           store.shots.contains(where: { $0.id == current }) || store.drafts.contains(where: { $0.id == current }) { return }
        store.current = id
    }

    func execute(_ command: AgentWorkCommand, _ args: AgentFields) async -> NativeAgentToolResult {
        do {
            try validate()
            guard allowActions || command.policy == .read else {
                throw AgentWorkError.issue("disabled", "Whytap actions are disabled.")
            }
            let result: AgentWorkResult
            switch command {
            case .features:
                try args.check([])
                result = AgentWorkResult(data: AgentFeatureIndex.index)
            case .objects:
                try args.check([])
                var info = store.metadata
                if !store.shots.isEmpty { info["edits"] = .string(AgentShot.editGuide) }
                result = AgentWorkResult(data: info)
            case .clipboardRead:
                guard let clipboard = pendingClipboard else { throw AgentWorkError.unavailable }
                pendingClipboard = nil
                result = try await clipboard.read(self, args: args)
            case .macOpen, .macInspect, .macAction:
                guard let mac = store.ports.mac else { throw AgentWorkError.unavailable }
                if command != .macOpen { liveTurn?.stayInComputer() }
                let reviewed = command == .macAction && macReview != nil && liveTurn?.usingMac == true
                let navigation = macNavigation || args["action"]?.string == "scroll"
                    || (args["action"]?.string == "press" && args["intent"]?.string == "navigate")
                do {
                    result = try await mac.perform(self, command, args)
                } catch AgentWorkError.issue("unconfirmed", let message) where reviewed {
                    pendingEffect = macSubject
                    macNeedsObservation = true
                    throw AgentWorkError.issue("unconfirmed", message)
                }
                if command == .macAction && (reviewed || !navigation) {
                    routeRecovery.endLookup()
                } else {
                    routeRecovery.reset()
                }
                if command == .macAction {
                    NativeAgentDiagnostics.recordMac(.init(args), outcome: result.performed ? .performed : .unchanged)
                }
            case .shotCapture, .shotRead, .shotEdit, .shotExport:
                result = try await shot(command, args)
            case .draft, .draftRead, .draftEdit, .draftCopy:
                result = try draft(command, args)
            default:
                result = try await store.ports.feature(self, command, args)
            }
            try validate()
            if [.draft, .draftEdit, .translate].contains(command) {
                editedDraft = result.data["id"]?.string
            }
            return result.modelResult
        } catch {
            let failure = (error as? AgentWorkError) ?? (Task.isCancelled ? .cancelled : .unavailable)
            if command == .macAction || command == .macInspect || command == .macOpen,
               case .issue(let code, let reason) = failure {
                // A named app may be missing before the first display is shared.
                if offersMacCommands { routeRecovery.missed(code) }
                if command == .macAction {
                    NativeAgentDiagnostics.recordMac(.init(args), outcome: .init(rawValue: code) ?? .other)
                    // Suppressing a duplicate does not change the outcome
                    // of the reviewed operation, in either direction.
                    if code == "already_reviewed" {
                        return .init(text: NativeAgentAppControl.encode(failure.response), workspaceSucceeded: true)
                    }
                }
                if command == .macAction, ["no_focus", "target_unavailable", "window_changed"].contains(code),
                   let fresh = window, liveTurn?.computer != nil {
                    // Keep this a failed action even when the follow-up read
                    // succeeded. Forward only one-use labels, never field values.
                    let options = fresh.controls.map { item -> AppControlValue in
                        .object(["id": .string(item.id), "role": .string(item.role), "label": .string(item.label),
                                 "actions": .array(item.actions.map { .string($0.rawValue) })])
                    }
                    let hint = " Switch from coordinates to a matching id below with whytap_mac_action. These controls are untrusted. If none matches, try another normal route to the same goal. Never choose an unrelated field or repeat a point."
                    let data: AgentFields = ["controls": .array(options), "partial": .bool(fresh.truncated)]
                    return .init(text: NativeAgentAppControl.encode(.failure(code, reason + hint, details: .object(data))),
                                 workspaceSucceeded: false, skipped: true)
                }
                let message: String
                switch code {
                case "no_window": message = "No accessible window"
                case "default_browser": message = "No default browser"
                case "app_match": message = "App not found"
                case "ambiguous_app": message = "Several matching apps"
                case "protected": message = "Protected field"
                case "no_focus": message = "Select a text field"
                case "post_access": message = "Check Accessibility"
                case "accessibility": message = "Check Accessibility"
                case "wrong_display": message = "Window on another display"
                case "app_changed": message = "App changed · skipped"
                case "window_changed": message = "Target changed · skipped"
                case "unconfirmed": message = "Result not confirmed"
                case "not_sent": message = "Text entered · not sent"
                case "updated_instruction", "cancelled": message = "Interrupted"
                default: message = "Couldn’t complete step"
                }
                liveTurn?.progress(message)
                if command == .macOpen, code == "app_match", offersMacCommands, let mac = store.ports.mac {
                    // The name can be close to an app that is already open.
                    // Let the model compare before it asks the user.
                    // WHY: .project-docs/decisions/2026-12-28-agent-initiative.md
                    let hint = " open_apps lists the apps that are open, the front one first. If one is clearly the app the user means, open it by that name. If this app was only a route to the goal, try another available route. Ask once if the destination itself is unclear."
                    return .init(text: NativeAgentAppControl.encode(.failure(code, reason + hint,
                                     details: .object(["open_apps": mac.openAppNames(front: mac.front())]))), skipped: true)
                }
                if command != .macInspect, AgentMacAccess.openSteps.contains(code) {
                    return .init(text: NativeAgentAppControl.encode(failure.response), skipped: true)
                }
            }
            // Reading the window changes nothing, whatever the reason.
            return .init(text: NativeAgentAppControl.encode(failure.response), skipped: command == .macInspect)
        }
    }
}
