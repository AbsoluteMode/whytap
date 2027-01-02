import Combine
import Foundation
import Security
import os.log

/// Wiring shell for the Meeting Notes feature. Owned by `AppDelegate` and
/// exposed via `AppState.meetingsCoordinator` so the rest of the app
/// (status menu, hotkey monitor, etc.) can ask "is a meeting recording
/// right now?" without reaching into module internals.
///
/// Stage 3 contract (on top of Stage 1a/2):
///
/// - `start()` reads `MeetingsConfig.isEnabled`. When off → logged no-op.
///   When on → subscribes the detector AND drains its event stream.
/// - On `.triggered(meetingId)`:
///     1. `buffer.start()` opens the 60s ring for new audio.
///     2. `pill.show(.suggesting(meetingId, deadline))` displays the
///        suggestion pill.
/// - On `.contextEnded`:
///     1. If the suggestion is still unanswered, hide it and gc the buffer.
///     2. Do not engage cooldown; leaving the meeting is not Skip.
/// - On `pill.events` → `.dismiss(reason:)`:
///     1. `buffer.gc()` zeroes the ring (privacy invariant).
///     2. `detector.engageCooldown()` locks new triggers for 30 min.
/// - On `pill.events` → `.accept(meetingId, snapshot)`:
///     1. Emits the snapshot via the coordinator's own `acceptEvents`
///        stream so Stage 4 MeetingRecorder can splice it onto the head
///        of the recording.
///
/// The injected protocol seams (`pill`, `buffer`) are optional so the
/// Stage 1a / 2 coordinator tests can continue to instantiate the
/// coordinator with just `config + detector` and exercise the
/// feature-flag gate. When both pill and buffer are nil, Stage 3 wiring
/// degrades to the Stage 2 "log triggers only" behaviour — this is the
/// path AppDelegate uses while Stage 3 is still being rolled out behind
/// the feature flag.

// MARK: - Stage 7 coordinator event stream

/// Events the coordinator broadcasts to its subscribers (the
/// AppDelegate listens so the menu bar can refresh, and Stage 8b will
/// listen so the sidebar can update).
///
/// Adding cases is non-breaking for `for await … in events` consumers
/// that ignore unknown values; switches that need to be exhaustive
/// must add a `default` clause.
enum MeetingsCoordinatorEvent: Sendable {
    /// Processing finished and the store now contains the meeting.
    case newMeetingAvailable(id: UUID)
    /// Processing finished without a Meeting notes model: the store now
    /// contains the meeting with its transcript only. Not a failure.
    case meetingTranscriptAvailable(id: UUID)
    /// Processing failed. Surfaced as a failed row in the meetings list.
    case meetingFailed(id: UUID, error: String?)
}

@MainActor
final class MeetingsCoordinator {
    /// Distinct subsystem from `com.rootwise.sidekey` so meeting-related
    /// log lines can be filtered in Console.app without dragging in the
    /// rest of Sidekey's noise. Plan: `docs/plans/meetings.md` Stage 1a
    /// Observability section.
    private static let log = OSLog(subsystem: "com.sidekey.meetings", category: "coordinator")

    private let config: MeetingsConfig
    private let detector: MeetingDetectorProtocol
    /// Per-user opt-in gate. Injected as a closure so tests can pass
    /// `{ false }` or `{ true }` without touching the shared singleton.
    /// Production default reads `UserPreferencesCache.shared.currentMeetingsEnabled`
    /// which defaults to `false` (opt-in).
    private let meetingsEnabled: @MainActor () -> Bool

    /// Flips the Meeting Notes capability ON (user opt-in). Injected for
    /// tests; production writes through `UserPreferencesCache`, which posts
    /// the capability notification so AppDelegate reconciles capabilities
    /// and `start()`s this coordinator (detector arms) in the background.
    private let enableMeetingsCapability: @MainActor () -> Void
    private let pill: MeetingPillController?
    private let buffer: MeetingPillBufferAttaching?
    /// Local cache the processors insert into once a note is ready.
    /// Optional because the early-stage tests construct the coordinator
    /// without a store.
    private let meetingsStore: MeetingsStore?
    private let todoStore: (@MainActor () -> PlannerStore)?
    /// Direct BYOK meeting processor. When the user has a full direct stack
    /// (BYOK STT + direct LLM), finalized meeting audio is transcribed and
    /// summarized through the user's own providers.
    private let directProcessor: (any MeetingDirectProcessing)?

    /// Look up the id of the most recently started meeting in the local
    /// store. Used by `AppDelegate` when the user clicks the Dynamic
    /// Island "Notes" tile so the meetings window can auto-select the
    /// freshest note instead of showing an empty detail pane. Returns
    /// `nil` if the store is not wired (test fixtures) or empty.
    func latestMeetingId() async -> UUID? {
        guard let meetingsStore else { return nil }
        do {
            return try await meetingsStore.list().first?.id
        } catch {
            return nil
        }
    }

    /// Convert exact recorded-audio duration into the integer seconds the
    /// meetings list shows. A non-zero partial second is still real recorded
    /// audio, so round it up instead of losing it as 0.
    static func roundedDurationSeconds(_ duration: TimeInterval) -> Int {
        guard duration.isFinite, duration > 0 else { return 0 }
        return Int(ceil(duration))
    }

    /// Shown on a meeting row when a recording finished but no provider is
    /// chosen to process it. The staged audio is kept for retries for up to
    /// `failedRecordingRetention`.
    nonisolated static let processorNotConfiguredMessage =
        "Choose models for Meetings and Meeting notes in Settings > Keys & models to process this meeting."

    /// Shown on a meeting whose note still failed when its audio expired.
    static let recordingExpiredMessage =
        "The recording was deleted after 24 hours without a finished note."

    /// A notes retry was cut short by quitting Whytap.
    static let notesInterruptedMessage =
        "Writing the notes was interrupted. " + MeetingNotesFailure.transcriptKept

    /// The same, when the transcript was already made: only the audio goes.
    static let recordingExpiredTranscriptKeptMessage =
        "The recording was deleted after 24 hours. " + MeetingNotesFailure.transcriptKept

    /// Whytap keeps meeting audio only while it can still become a note: a
    /// recording whose processing still fails this long after its last chunk
    /// is deleted, and nothing retries it.
    /// WHY: .project-docs/decisions/2026-10-22-no-retained-meeting-audio.md
    nonisolated static let failedRecordingRetention: TimeInterval = 24 * 60 * 60

    /// A staged directory without a manifest has no recovery path. It goes
    /// once nothing has written to it for this long; the margin covers a
    /// recording that is still being written or just stopping.
    nonisolated static let unmanagedRecordingGrace: TimeInterval = 60 * 60

    // MARK: - Stage 4 recorder factory + active recorder

    /// Factory closure for the recorder. Injected so tests can stand in
    /// a stub `MeetingRecording` without depending on AVFoundation /
    /// CoreAudio. Production path is wired in `AppDelegate.installMeetingsCoordinator`
    /// to instantiate a real `MeetingRecorder` against the canonical
    /// staging directory under `Application Support/Sidekey/meetings-staging/`.
    typealias RecorderFactory = @MainActor (UUID) -> MeetingRecorder?

    private let recorderFactory: RecorderFactory?
    /// Where the recorder factory stages chunks; launch recovery scans it for
    /// leftover manifests. `nil` when no factory is wired.
    private let stagingRootProvider: (() -> URL)?
    private var activeRecorder: MeetingRecorder?
    private var recorderFinalizedTask: Task<Void, Never>?
    private var recorderAudioLevelTask: Task<Void, Never>?
    private var recorderDurationTask: Task<Void, Never>?

    /// The wall-clock when the active recorder started, captured by
    /// `startRecorder` so the processors get absolute timestamps.
    /// `MeetingRecorder.FinalizedEvent` only carries elapsed duration,
    /// not absolute timestamps; the coordinator owns the absolute time
    /// because it sees both edges of the recording lifecycle.
    private var activeRecorderStartedAt: Date?

    typealias TranscriptReconnectMarker = MeetingReconnectMarker

    private struct PendingReconnect {
        let event: MeetingRecorder.FinalizedEvent
        let startedAt: Date
        let endedAt: Date
        var continuation: MeetingContinuation? = nil
        var meetingId: UUID { continuation?.meetingId ?? event.meetingId }
        var audioDuration: TimeInterval { (continuation?.audioOffsetSeconds ?? 0) + event.totalDurationSeconds }
        var rootStartedAt: Date { continuation?.startedAt ?? startedAt }

        var answerDeadline: Date? = nil
        var eligibleUntil: Date { endedAt.addingTimeInterval(MeetingsConfig.reconnectGracePeriodSeconds) }
        var deadline: Date { max(eligibleUntil, answerDeadline ?? eligibleUntil) }
    }

    private struct ActiveReconnect {
        let recordingId: UUID
        let continuation: MeetingContinuation
        var accumulatedDuration: TimeInterval { continuation.audioOffsetSeconds }
    }

    private var processingTasks: [UUID: Task<Void, Never>] = [:]
    private var processingTails: [UUID: UUID] = [:]
    /// Audio files being decoded into a staging directory that has no manifest
    /// yet; the retention sweep must leave those directories alone.
    private var importingRecordingIds: Set<UUID> = []
    /// Meetings whose notes are being written again from a kept transcript.
    private var notesRetries: Set<UUID> = []

    /// Injectable clock for the reconnect grace/silent-window math so
    /// tests can move time without sleeping. Production: `Date.init`.
    private let now: () -> Date

    /// True while `startRecorder` is suspended in `recorder.start()`.
    /// The MainActor is re-entrant across that await; this flag is what
    /// keeps a concurrent start request (detector trigger, manual ⌥M,
    /// silent reconnect) from slipping past the nil-`activeRecorder`
    /// guard in that window.
    private var recorderStartInFlight = false
    private var preparingToQuit = false
    private struct PendingSave {
        let recorder: MeetingRecorder
        let event: MeetingRecorder.FinalizedEvent
        let startedAt: Date
        let endedAt: Date
        let language: String?
        let continuation: MeetingContinuation?
    }
    private var pendingSaves: [UUID: PendingSave] = [:]
    var onRecordingProblem: (String) -> Void = { _ in }
    /// The recording whose recorder is still starting. Its staging directory
    /// exists before `activeRecorder` is set, while the microphone start may
    /// wait for the user's permission answer.
    private var startingRecorderId: UUID?

    private var pendingReconnect: PendingReconnect?
    private var pendingReconnectExpiryTask: Task<Void, Never>?
    private var activeReconnect: ActiveReconnect?
    private var enablePromptMeetingId: UUID?

    /// Task draining the detector's `events` stream when the detector
    /// exposes one (Stage 2 real detector or any
    /// `MeetingDetectorEventEmitting` conformer). Stored so it can be
    /// cancelled if the coordinator is torn down. Nil for Stage 1a stubs
    /// that do not vend an event stream.
    private var detectorEventConsumer: Task<Void, Never>?

    /// Task draining the pill's `events` stream. Same lifecycle as the
    /// detector consumer above.
    private var pillEventConsumer: Task<Void, Never>?

    /// Whether automatic suggestions are enabled. Event consumers stay alive
    /// across preference changes because cancelling a pending AsyncStream
    /// read closes the producer's stream for good.
    private var started = false

    /// Serializes launch/wake recovery passes so two scans never process the
    /// same staged manifest concurrently.
    private var launchRecoveryTask: Task<Void, Never>?

    // MARK: - Task 5b: pause provenance

    /// Tracks WHO requested the most recent recorder pause so the wake
    /// path (`resumeRecordingIfPaused`) can decide whether to auto-resume.
    ///
    /// - `.user`: the user tapped the Pause button on the pill. Only the
    ///   user's own Resume tap (via `handlePillEvent(.resume)`) should
    ///   unpause — system wake must NOT override user intent.
    /// - `.system`: the coordinator paused the recorder on behalf of
    ///   the OS (sleep / `pauseRecordingIfActive`). Wake auto-resumes.
    ///
    /// Cleared to `nil` when the recorder stops (finalize or user stop)
    /// so a subsequent recording starts with no inherited provenance.
    enum PauseProvenance {
        case user
        case system
    }

    /// Nil when no recording is active or the recorder is not paused.
    private var pauseProvenance: PauseProvenance?

    // MARK: - Accept event stream (consumed by Stage 4 MeetingRecorder)

    /// Event the coordinator emits when the user clicks Yes on the pill.
    /// Stage 4 consumes this to spin up `MeetingRecorder` with the
    /// pre-record snapshot spliced at the head.
    struct AcceptEvent: Sendable, Equatable {
        let meetingId: UUID
        let bufferSnapshot: Data
    }

    let acceptEvents: AsyncStream<AcceptEvent>
    private let acceptEventsContinuation: AsyncStream<AcceptEvent>.Continuation

    // MARK: - Coordinator event stream

    /// Broadcast channel for `MeetingsCoordinatorEvent`. AppDelegate listens
    /// here so the open notes surfaces refresh when a new meeting lands.
    /// `AsyncStream` with default buffering policy is fine: events are rare
    /// (one per finalised meeting) and slow consumers should not drop them
    /// on the floor.
    let events: AsyncStream<MeetingsCoordinatorEvent>
    private let eventsContinuation: AsyncStream<MeetingsCoordinatorEvent>.Continuation

    /// Stateless manifest IO helper. Holding one instance avoids
    /// re-allocating it on every finalize / recovery pass.
    private let manifestStore = MeetingFinalizeManifestStore()

    // MARK: - Stage 8b window controller

    /// Lazy-constructed Meetings window. Built on first access (when the
    /// user clicks a submenu item) so app launch does not pay the
    /// WKWebView allocation cost. Held strongly so the WKWebView is not
    /// rebuilt every time the user reopens the window — the previously
    /// loaded markdown stays cached in BlockNote.
    ///
    /// Nil when `meetingsStore` is missing (the coordinator was
    /// constructed without a store — Stage 1a-6 test paths), because the
    /// window's sidebar and markdown provider both need the store.
    private var _meetingsWindowController: MeetingsWindowController?
    private var _settingsMeetingsContentController: MeetingsContentController?

    /// Bridge that surfaces note edits into `saveNoteEdit`. There are two
    /// notes surfaces (standalone window and Settings > Notes). Keep both
    /// bridges alive so closing a window cannot cancel an outstanding edit.
    private var _editBridges: [MeetingsEditBridge] = []

    var meetingsWindowController: MeetingsWindowController? {
        if let cached = _meetingsWindowController { return cached }
        guard let store = meetingsStore else { return nil }
        let source = MeetingsStoreSidebarSource(store: store)
        let controller = MeetingsWindowController.makeProduction(
            source: source,
            markdownProvider: { id in try await store.markdown(id: id) },
            transcriptProvider: { id in try await store.transcript(id: id) },
            refreshHandler: { [weak self] id in
                await self?.repairLocalTitle(id: id)
            },
            deleteHandler: { [weak self] id in
                await self?.deleteMeeting(id: id) ?? false
            }
        )
        _meetingsWindowController = controller
        controller.contentController.notesRecovery = notesRecovery(store: store)
        controller.contentController.detailPane.todoStore = todoStore?()
        installEditPipeline(for: controller.contentController)
        return controller
    }

    var settingsMeetingsContentController: MeetingsContentController? {
        if let cached = _settingsMeetingsContentController { return cached }
        guard let store = meetingsStore else { return nil }
        let source = MeetingsStoreSidebarSource(store: store)
        let bundleURL = Bundle.main.url(
            forResource: "index",
            withExtension: "html",
            subdirectory: "blocknote"
        )
        let controller = MeetingsContentController(
            source: source,
            markdownProvider: { id in try await store.markdown(id: id) },
            transcriptProvider: { id in try await store.transcript(id: id) },
            bundleURL: bundleURL,
            bundleAccessRoot: bundleURL?.deletingLastPathComponent(),
            refreshHandler: { [weak self] id in
                await self?.repairLocalTitle(id: id)
            },
            deleteHandler: { [weak self] id in
                await self?.deleteMeeting(id: id) ?? false
            }
        )
        controller.notesRecovery = notesRecovery(store: store)
        controller.detailPane.todoStore = todoStore?()
        _settingsMeetingsContentController = controller
        installEditPipeline(for: controller)
        return controller
    }

    /// Wire the edit pipeline: each visible content surface gets its own
    /// bridge that debounces edits into `saveNoteEdit`.
    private func installEditPipeline(for controller: MeetingsContentController) {
        let bridge = MeetingsEditBridge(
            debounceMilliseconds: MeetingsConfig.editDebounceMilliseconds
        )
        controller.attachEditBridge(bridge)
        controller.detailPane.attachTaskSaver { [weak self] id, original, updated in
            guard let self, let store = self.meetingsStore else { return nil }
            // A whole-note save is still debouncing. Let it finish before
            // patching its file so it cannot overwrite the task correction.
            guard !self._editBridges.contains(where: { $0.blocksRefresh(for: id) }) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let saved = try await store.updateTask(id: id, original: original, updated: updated)
            self.refreshOpenWindowIfNeeded()
            return saved
        }
        registerEdits(bridge) { [weak controller] event, result in
            controller?.detailPane.didSaveEdit(event, result: result)
        }
    }

    func registerEdits(_ bridge: MeetingsEditBridge,
                       didSave: @escaping (MeetingsEditBridge.EditEvent, MeetingsEditBridge.SaveResult) -> Void) {
        _editBridges.append(bridge)
        bridge.save = { [weak self] event in
            guard let self else { return .failed("Couldn’t save this note.") }
            return await self.persistEdit(event)
        }
        bridge.didSave = { [weak self] event, result in
            didSave(event, result)
            // A failed draft may have been reselected during its write.
            // Reload it from the bridge even if the file became unreadable.
            self?.refreshOpenWindowIfNeeded()
        }
    }

    /// AppDelegate hook — invoked when a new meeting lands so the sidebar
    /// refreshes without forcing the user to reopen the window. Skips when
    /// the window has never been constructed (we don't want to allocate
    /// WKWebView resources just to drop them straight back).
    func refreshOpenWindowIfNeeded() {
        _meetingsWindowController?.refreshSidebar()
        _settingsMeetingsContentController?.refreshSidebar()
    }

    // MARK: - Init

    init(
        config: MeetingsConfig,
        detector: MeetingDetectorProtocol,
        pill: MeetingPillController? = nil,
        buffer: MeetingPillBufferAttaching? = nil,
        recorderFactory: RecorderFactory? = nil,
        stagingRoot: (() -> URL)? = nil,
        meetingsStore: MeetingsStore? = nil,
        todoStore: (@MainActor () -> PlannerStore)? = nil,
        directProcessor: (any MeetingDirectProcessing)? = nil,
        meetingsEnabled: @escaping @MainActor () -> Bool = { UserPreferencesCache.shared.currentMeetingsEnabled },
        enableMeetingsCapability: @escaping @MainActor () -> Void = { UserPreferencesCache.shared.setMeetingsEnabled(true) },
        now: @escaping () -> Date = Date.init
    ) {
        self.config = config
        self.detector = detector
        self.now = now
        self.meetingsEnabled = meetingsEnabled
        self.enableMeetingsCapability = enableMeetingsCapability
        self.pill = pill
        self.buffer = buffer
        self.recorderFactory = recorderFactory
        self.stagingRootProvider = stagingRoot
        self.meetingsStore = meetingsStore
        self.todoStore = todoStore
        self.directProcessor = directProcessor
        let (acceptStream, acceptContinuation) = AsyncStream<AcceptEvent>.makeStream()
        self.acceptEvents = acceptStream
        self.acceptEventsContinuation = acceptContinuation
        let (eventStream, eventContinuation) = AsyncStream<MeetingsCoordinatorEvent>.makeStream()
        self.events = eventStream
        self.eventsContinuation = eventContinuation
    }

    /// True while a recorder is active. Read by `CarbonHotkeyMonitor` to
    /// guard Option+/ so dictation cannot fight the meeting mic. Stage 4
    /// invariant: only one meeting recorder runs at a time, and the
    /// answer is single-source-of-truth on the coordinator (not the
    /// recorder itself — the recorder may not exist yet).
    var isRecording: Bool { activeRecorder != nil }

    var hasRecordingInProgress: Bool { isRecording || recorderStartInFlight }
    var needsSaveBeforeQuit: Bool {
        hasRecordingInProgress || !pendingSaves.isEmpty || _editBridges.contains { $0.hasOutstandingEdits }
    }

    /// The recorder rotates chunks independently of the coordinator. A crash
    /// between rotations must leave a durable identity for the finished WAVs.
    /// WHY: .project-docs/decisions/2026-12-21-interrupted-meetings.md
    private func checkpointRecording(_ id: UUID, in root: URL) throws {
        let date = now()
        var checkpoint = MeetingFinalizeManifest(
            recorderMeetingId: id, startedAt: activeRecorderStartedAt ?? date,
            endedAt: date, durationSeconds: 0, language: config.preferredLanguage,
            chunkFileNames: [], isFinal: false
        )
        checkpoint.continuation = activeReconnect?.continuation
        try manifestStore.write(checkpoint, to: root.appendingPathComponent(id.uuidString))
    }

    /// Refresh the checkpoint with the latest language before stopping.
    /// A recorder still acquiring the microphone cannot hold up Quit.
    func finishRecordingForQuit() async -> Bool {
        for (id, pending) in pendingSaves {
            let event = await pending.recorder.retryFinalization(pending.event)
            guard !event.writeFailed,
                  persistFinalizeManifest(event: event, startedAt: pending.startedAt, endedAt: pending.endedAt,
                      language: pending.language, reconnectMarkers: [], continuation: pending.continuation,
                      awaitingFirstAttempt: true) else { return false }
            pendingSaves[id] = nil
        }
        for bridge in _editBridges {
            guard await bridge.flushForQuit() else { return false }
        }
        // A stop that finished during an edit write may have added another
        // failed recording, even if there is no longer an active recorder.
        guard pendingSaves.isEmpty, !_editBridges.contains(where: { $0.hasOutstandingEdits }) else { return false }
        let recorder = activeRecorder
        guard let id = recorder?.meetingId ?? startingRecorderId else { return true }
        guard let root = recorderStagingRoot else { return false }
        do {
            try checkpointRecording(id, in: root)
        } catch {
            os_log("cannot checkpoint the meeting before Quit", log: Self.log, type: .error)
            return false
        }

        preparingToQuit = true
        if let recorder {
            _ = await recorder.stop(reason: .user)
            // Stop can return an empty event when an earlier Stop already
            // owns finalization. Either way, wait for the real event handler.
            await recorderFinalizedTask?.value
        }
        if !pendingSaves.isEmpty || _editBridges.contains(where: { $0.hasOutstandingEdits }) {
            preparingToQuit = false
            return false
        }
        return true
    }

    /// Launch-recovery hook. Called once from
    /// `AppDelegate.installMeetingsCoordinator()` at launch and again from
    /// `startReady()` (kept separate from `init` so tests can install the
    /// coordinator without immediately racing a background recovery task
    /// against a freshly-created staging dir).
    ///
    /// Idempotent — running it twice is a no-op once the staging dir is
    /// fully drained. Failures are logged but do not throw to the caller;
    /// pending recordings survive the next launch. Audio that is no longer
    /// needed is released even with Meeting Notes switched off.
    func resumePendingProcessingOnLaunch() {
        let previous = launchRecoveryTask
        launchRecoveryTask = Task { [weak self] in
            await previous?.value
            await self?.recoverFinalizeManifestsOnLaunch()
        }
    }

    deinit {
        // Cancel happens at protocol exit; the AsyncStream continuations
        // can be safely finished off the MainActor.
        acceptEventsContinuation.finish()
        eventsContinuation.finish()
        launchRecoveryTask?.cancel()
        detectorEventConsumer?.cancel()
        pillEventConsumer?.cancel()
        pendingReconnectExpiryTask?.cancel()
        // `MeetingsEditBridge.finish()` is @MainActor — `deinit` is
        // nonisolated. The bridge's own `deinit` already cancels its
        // internal subscription, so dropping the strong reference here
        // is the canonical cleanup; we just nil out the local property.
        _editBridges.removeAll()
    }

    // MARK: - Lifecycle

    /// Arms suggestions and installs one consumer per long-lived event stream.
    func start() {
        guard config.isEnabled, meetingsEnabled(), !started else { return }
        started = true
        detector.setSuggestionsEnabled(true)
        detector.subscribe()

        if detectorEventConsumer == nil, let emitter = detector as? MeetingDetectorEventEmitting {
            let events = emitter.events
            detectorEventConsumer = Task { [weak self] in
                for await event in events {
                    guard let self else { return }
                    if self.started { await self.handleDetectorEvent(event) }
                }
            }
        }
        ensurePillConsumer()
    }

    /// Keep Stop/Pause/Play live for an existing recording. The same consumer
    /// also handles the manual opt-in prompt when automatic suggestions are off.
    private func ensurePillConsumer() {
        guard pillEventConsumer == nil, let pill else { return }
        let pillEvents = pill.events
        pillEventConsumer = Task { [weak self] in
            for await event in pillEvents {
                guard let self else { return }
                await self.handlePillEvent(event)
            }
        }
    }

    /// Disarm new automatic suggestions while preserving control of any
    /// recording that the user already started.
    func stop() {
        guard started else { return }
        started = false
        detector.setSuggestionsEnabled(false)
        enablePromptMeetingId = nil
        clearPendingReconnect()
        guard let pill else { return }
        switch pill.state {
        case .suggesting, .suggestingReconnect:
            pill.hide()
            Task { [weak self] in
                guard let self, !self.started else { return }
                await self.buffer?.gc()
            }
        default:
            break
        }
    }

    // MARK: - Detector events

    /// Stage 3: trigger event flips the buffer + pill on. If either is
    /// absent (Stage 1a/2 deployment) the method falls back to the
    /// Stage 2 log-only behaviour.
    func handleDetectorEvent(_ event: MeetingDetectorEvent) async {
        guard config.isEnabled, meetingsEnabled(), !preparingToQuit else { return }
        switch event {
        case .triggered(let meetingId):
            os_log(
                "coordinator received detector triggered (meetingId: %{public}@)",
                log: Self.log, type: .info,
                meetingId.uuidString
            )
            // A recording is already running (manual ⌥M start, or the
            // detector's own from an earlier trigger) — or one is mid-start
            // (silent reconnect awaiting the audio stack) — suggesting a
            // new meeting on top would clobber the pill's `.recording`
            // state. Swallow the trigger and back the detector off.
            guard activeRecorder == nil, !recorderStartInFlight else {
                os_log(
                    "detector trigger ignored — recording already active",
                    log: Self.log, type: .info
                )
                if let emitter = detector as? MeetingDetectorEventEmitting {
                    emitter.engageCooldown()
                }
                return
            }
            if let buffer {
                await buffer.start()
            }
            guard config.isEnabled, meetingsEnabled(), !preparingToQuit,
                  activeRecorder == nil, !recorderStartInFlight else {
                await buffer?.gc()
                return
            }
            if let pill {
                let deadline = Date().addingTimeInterval(
                    MeetingsConfig.pillDecisionTimeoutSeconds
                )
                if var previous = pendingReconnect, now() <= previous.eligibleUntil {
                    // A prompt offered just before three minutes must retain
                    // its candidate for the full visible decision window.
                    previous.answerDeadline = now().addingTimeInterval(MeetingsConfig.pillDecisionTimeoutSeconds)
                    stagePendingReconnect(previous)
                    let gapSeconds = max(0, now().timeIntervalSince(previous.endedAt))
                    // Resuming into the previous recording is always the
                    // user's call, however fast the re-fire lands: the
                    // detector reports "a meeting is happening", never WHICH
                    // one, so a hop into a different call (Teams → Zoom in
                    // 7s) is indistinguishable from mic turbulence inside
                    // the same one. Guessing glued two meetings into one
                    // transcript; asking cannot.
                    // WHY: docs/decisions/2026-07-29-reconnect-always-asks.md
                    pill.show(.suggestingReconnect(
                        meetingId: meetingId,
                        previousMeetingId: previous.meetingId,
                        gapSeconds: gapSeconds,
                        deadline: deadline
                    ))
                } else {
                    if pendingReconnect != nil {
                        clearPendingReconnect()
                    }
                    pill.show(.suggesting(meetingId: meetingId, deadline: deadline))
                }
            }
        case .contextEnded:
            os_log(
                "coordinator received detector context ended",
                log: Self.log, type: .info
            )
            guard let pill else { return }
            switch pill.state {
            case .suggesting, .suggestingReconnect:
                break
            default:
                return
            }
            pill.hide()
            if let buffer {
                await buffer.gc()
            }
        }
    }

    // MARK: - Pill events

    /// Stage 3: pill emits one of three events. Coordinator routes them:
    /// - `.dismiss` → gc the buffer, engage the detector's cooldown.
    /// - `.accept` → emit AcceptEvent for Stage 4 MeetingRecorder.
    /// - `.stop`   → Stage 4 (placeholder log here so we can observe
    ///   accidental Stage 4-only events in Stage 3 deployment).
    func handlePillEvent(_ event: MeetingPillEvent) async {
        guard !preparingToQuit else { return }
        switch event {
        case .dismiss(let reason):
            guard started || enablePromptMeetingId != nil else { return }
            enablePromptMeetingId = nil
            os_log(
                "coordinator received pill dismiss (reason: %{public}@)",
                log: Self.log, type: .info,
                reason == .user ? "user" : "timeout"
            )
            if let buffer {
                await buffer.gc()
            }
            if let emitter = detector as? MeetingDetectorEventEmitting {
                emitter.engageCooldown()
            }
            if pendingReconnect != nil {
                clearPendingReconnect()
            }

        case .accept(let meetingId, let snapshot):
            guard config.isEnabled,
                  meetingsEnabled() || enablePromptMeetingId == meetingId else { return }
            enablePromptMeetingId = nil
            os_log(
                "coordinator received pill accept (meetingId: %{public}@, snapshot_bytes: %{public}d)",
                log: Self.log, type: .info,
                meetingId.uuidString, snapshot.count
            )
            if pendingReconnect != nil {
                clearPendingReconnect()
            }
            // Accepting a nudge while the capability is OFF is the opt-in
            // itself: the detector never arms with Meeting Notes disabled,
            // so the only way a `.suggesting` pill exists in that state is
            // the manual-toggle enable prompt (⌥M / Record tile). Flip the
            // capability first — the preferences write posts the capability
            // notification, so the rest of the stack (reconcile → start(),
            // detector arm) catches up while this recording starts now.
            if !meetingsEnabled() {
                os_log(
                    "pill accept with capability off → enabling Meeting Notes (opt-in)",
                    log: Self.log, type: .info
                )
                enableMeetingsCapability()
            }
            acceptEventsContinuation.yield(
                AcceptEvent(meetingId: meetingId, bufferSnapshot: snapshot)
            )
            await startRecorder(meetingId: meetingId, prerecordSnapshot: snapshot)

        case .reconnect(let previousMeetingId, let gapSeconds, let snapshot):
            guard meetingsEnabled(), let pending = pendingReconnect,
                  pending.meetingId == previousMeetingId,
                  now() <= pending.deadline else {
                os_log(
                    "reconnect ignored — candidate expired (previousMeetingId: %{public}@)",
                    log: Self.log, type: .info,
                    previousMeetingId.uuidString
                )
                return
            }
            pendingReconnectExpiryTask?.cancel()
            pendingReconnectExpiryTask = nil
            pendingReconnect = nil

            let continuation = MeetingContinuation(
                meetingId: previousMeetingId, precedingRecordingId: pending.event.meetingId,
                startedAt: pending.rootStartedAt, audioOffsetSeconds: pending.audioDuration,
                gapSeconds: max(0, gapSeconds), partNumber: (pending.continuation?.partNumber ?? 1) + 1
            )
            let recordingId = UUID()
            activeReconnect = ActiveReconnect(recordingId: recordingId, continuation: continuation)
            let started = await startRecorder(meetingId: recordingId, prerecordSnapshot: snapshot)
            if !started {
                activeReconnect = nil
                activeRecorderStartedAt = nil
                stagePendingReconnect(pending)
            }

        case .stop(let meetingId):
            os_log(
                "coordinator received pill stop (meetingId: %{public}@)",
                log: Self.log, type: .info,
                meetingId.uuidString
            )
            await handleStop(meetingId: meetingId, reason: .user)

        case .pause(let meetingId):
            guard activeRecorder?.meetingId == meetingId else { return }
            os_log(
                "coordinator received pill pause (meetingId: %{public}@)",
                log: Self.log, type: .info,
                meetingId.uuidString
            )
            // Record that THIS pause originated from the user so the wake
            // path (`resumeRecordingIfPaused`) knows not to auto-resume.
            // Set BEFORE calling pause() so the provenance is in place if
            // any observer checks it synchronously in the same run-loop turn.
            pauseProvenance = .user
            await activeRecorder?.pause()

        case .resume(let meetingId):
            guard activeRecorder?.meetingId == meetingId else { return }
            os_log(
                "coordinator received pill resume (meetingId: %{public}@)",
                log: Self.log, type: .info,
                meetingId.uuidString
            )
            // User explicitly resumed via the pill play button — clear the
            // provenance so the coordinator is back to a clean state.
            pauseProvenance = nil
            do {
                try await activeRecorder?.resume()
            } catch {
                guard let activeRecorder, activeRecorder.meetingId == meetingId, activeRecorder.isRunning else { return }
                pauseProvenance = .user
                pill?.show(.paused(meetingId: meetingId, audioLevel: 0, duration: currentRecorderDuration()))
                onRecordingProblem("Recording is paused. Check the microphone and try resuming.")
                os_log(
                    "recorder resume failed (meetingId: %{public}@): %{public}@",
                    log: Self.log, type: .error,
                    meetingId.uuidString, String(describing: error)
                )
            }
        }
    }

    // MARK: - Stage 4 recorder lifecycle

    /// Spin up the recorder via the injected factory, push pill into
    /// `.recording`, subscribe to the recorder's audio level / duration /
    /// finalized streams so the pill UI reacts in real time and the
    /// coordinator notices auto-end (mic released).
    @discardableResult
    private func startRecorder(meetingId: UUID, prerecordSnapshot: Data) async -> Bool {
        guard activeRecorder == nil, !recorderStartInFlight, !preparingToQuit else {
            os_log(
                "startRecorder skipped — another recorder is already active or starting",
                log: Self.log, type: .info
            )
            return false
        }
        // `recorder.start()` suspends the MainActor below; without this
        // flag a re-entrant caller (second detector trigger, manual ⌥M)
        // would pass the nil-recorder guard during that await and spin up
        // a second recorder that later fights this one over coordinator
        // ownership.
        recorderStartInFlight = true
        startingRecorderId = meetingId
        defer {
            recorderStartInFlight = false
            startingRecorderId = nil
        }
        guard let factory = recorderFactory,
              let recorder = factory(meetingId) else {
            os_log(
                "startRecorder skipped — no recorder factory wired (Stage 1a/2/3 path)",
                log: Self.log, type: .info
            )
            return false
        }

        let root = recorderStagingRoot
        if let root {
            do {
                try checkpointRecording(meetingId, in: root)
            } catch {
                os_log("cannot checkpoint the meeting before capture", log: Self.log, type: .error)
                onRecordingProblem("Recording couldn’t start. Check the available disk space and try again.")
                return false
            }
        }
        do {
            try await recorder.start(prerecordSnapshot: prerecordSnapshot, meetingId: meetingId)
        } catch {
            if !preparingToQuit, !(error is CancellationError) {
                onRecordingProblem("Recording couldn’t start. Check the microphone and Whytap’s microphone access.")
            }
            // A refused microphone or a cancelled start is not a recording.
            if let root {
                manifestStore.delete(in: root.appendingPathComponent(meetingId.uuidString))
            }
            os_log(
                "recorder start failed (meetingId: %{public}@): %{public}@",
                log: Self.log, type: .error,
                meetingId.uuidString, String(describing: error)
            )
            return false
        }

        // Quit may have begun while the microphone permission was pending.
        guard !preparingToQuit else {
            _ = await recorder.stop(reason: .user)
            return false
        }
        self.activeRecorder = recorder
        if self.activeRecorderStartedAt == nil {
            self.activeRecorderStartedAt = Date()
        }
        os_log(
            "recorder active (meetingId: %{public}@)",
            log: Self.log, type: .info,
            meetingId.uuidString
        )

        // Transition pill into recording with initial zero values; the
        // audio level / duration drain tasks below will rebroadcast as
        // the recorder publishes.
        let durationBase = activeReconnect?.accumulatedDuration ?? 0
        pill?.show(.recording(
            meetingId: meetingId,
            audioLevel: 0,
            duration: durationBase
        ))

        // Subscribe to the recorder's audio level stream and forward to
        // the pill so the waveform reacts to real audio.
        let levelStream = recorder.audioLevelStream
        recorderAudioLevelTask = Task { [weak self] in
            for await level in levelStream {
                guard let self else { return }
                await MainActor.run {
                    let duration = self.currentRecorderDuration()
                    self.pill?.updateLiveState(audioLevel: level, duration: duration)
                }
            }
        }

        // Subscribe to the recorder's duration stream and forward to the
        // pill timer.
        let durationStream = recorder.durationStream
        recorderDurationTask = Task { [weak self] in
            for await duration in durationStream {
                guard let self else { return }
                await MainActor.run {
                    let level = self.currentPillAudioLevel()
                    self.pill?.updateLiveState(
                        audioLevel: level,
                        duration: durationBase + duration
                    )
                }
            }
        }

        // Subscribe to the recorder's finalize stream so we can clean up
        // when the auto-end watcher fires (or the user clicks Stop, since
        // the recorder yields on both paths).
        let finalizedStream = recorder.finalizedStream
        recorderFinalizedTask = Task { [weak self] in
            for await event in finalizedStream {
                guard let self else { return }
                await self.handleFinalizedEvent(event)
            }
        }
        return true
    }

    /// Read the recorder's current pill-visible duration without crossing
    /// the actor boundary — used by the audio level forwarder to keep
    /// the duration field in lockstep with the latest audio level emission.
    private func currentRecorderDuration() -> TimeInterval {
        guard let pill else { return 0 }
        switch pill.state {
        case .recording(_, _, let duration): return duration
        case .paused(_, _, let duration): return duration
        default: return 0
        }
    }

    /// Read the pill's current audio level so the duration forwarder
    /// does not overwrite the most recent level with 0.
    private func currentPillAudioLevel() -> Double {
        guard let pill else { return 0 }
        switch pill.state {
        case .recording(_, let level, _): return level
        case .paused(_, let level, _): return level
        default: return 0
        }
    }

    /// User clicked Stop on the pill. Forward to the recorder; the
    /// finalize handler will fire via the subscribed stream and clean
    /// up shared state.
    func handleStop(meetingId: UUID, reason: MeetingRecorderStopReason) async {
        guard let recorder = activeRecorder, recorder.meetingId == meetingId else { return }
        _ = await recorder.stop(reason: reason)
    }

    // MARK: - Manual recording toggle (⌥M / hover tile / Settings)

    /// Toggle a MANUAL meeting recording — the hotkey / hover-tile /
    /// Settings entry point that bypasses the detector nudge (mid-meeting
    /// starts, meetings the detector never recognized).
    ///
    /// A recorder is active (nudge-started or manual) → stop it, the same
    /// path as the pill Stop button; finalize/processing runs as usual. No
    /// recorder → start with an EMPTY pre-record snapshot (a manual start
    /// has no buffered lead-in) and engage the detector cooldown so the
    /// nudge does not fire on top of a recording the user already started.
    func toggleManualRecording() async {
        guard !preparingToQuit else { return }
        if let recorder = activeRecorder {
            os_log("manual record toggle → stop", log: Self.log, type: .info)
            _ = await recorder.stop(reason: .user)
            return
        }
        guard config.isEnabled else {
            // Kill switch — stays silent by design; the capability branch
            // below is the one a real user can hit.
            os_log(
                "manual record toggle ignored (feature disabled)",
                log: Self.log, type: .info
            )
            return
        }
        guard meetingsEnabled() else {
            // Explicit user gesture on a disabled capability: a silent
            // no-op reads as "the hotkey is dead". Show the standard nudge
            // instead — accepting it IS the opt-in (see the capability flip
            // in `handlePillEvent(.accept)`). The detector never arms while
            // the capability is off (`start()` is gated), so a `.suggesting`
            // pill in that state is unambiguously this enable prompt.
            os_log(
                "manual record toggle: capability off → showing enable nudge",
                log: Self.log, type: .info
            )
            if let pill {
                // The coordinator is not start()ed while the capability is
                // off, so nothing is draining pill.events yet — spin the
                // consumer up or Accept/Skip on this prompt would go nowhere.
                ensurePillConsumer()
                let deadline = Date().addingTimeInterval(
                    MeetingsConfig.pillDecisionTimeoutSeconds
                )
                let meetingId = UUID()
                enablePromptMeetingId = meetingId
                pill.show(.suggesting(meetingId: meetingId, deadline: deadline))
            }
            return
        }
        if recorderStartInFlight {
            // A recorder start (e.g. silent reconnect) is awaiting the
            // audio stack — treating this tap as a fresh start would race
            // it. The window is a few hundred ms; a deliberate stop can
            // simply be pressed again once the pill shows .recording.
            os_log(
                "manual record toggle ignored — recorder start in flight",
                log: Self.log, type: .info
            )
            return
        }
        clearPendingReconnect()
        let meetingId = UUID()
        os_log(
            "manual record toggle → start (meetingId: %{public}@)",
            log: Self.log, type: .info,
            meetingId.uuidString
        )
        // A nudge may be on screen right now (its pre-record buffer running);
        // the manual start supersedes it — drop the buffered lead-in and let
        // `startRecorder` flip the pill straight into `.recording`.
        if let buffer {
            await buffer.gc()
        }
        if let emitter = detector as? MeetingDetectorEventEmitting {
            emitter.engageCooldown()
        }
        await startRecorder(meetingId: meetingId, prerecordSnapshot: Data())
    }

    /// Single point where finalize cleanup lives plus the processing entry.
    /// Tears down the active recorder reference, cancels subscription tasks,
    /// hides the pill, releases the pre-record buffer, then hands the
    /// finalized chunks to the local / BYOK processor.
    ///
    /// Processing failures are logged but do NOT propagate to the caller:
    /// the recorder's finalize stream is best-effort and the user has
    /// already moved on. A permanent error leaves the meeting marked
    /// `.failed` in the local store for the notes list to surface.
    func handleFinalizedEvent(_ event: MeetingRecorder.FinalizedEvent) async {
        os_log(
            "coordinator received recorder finalized (meetingId: %{public}@, chunks: %{public}d, reason: %{public}@, interruptedBySleep: %{public}@)",
            log: Self.log, type: .info,
            event.meetingId.uuidString, event.chunkURLs.count,
            Self.reasonLabel(event.reason),
            event.interruptedBySleep ? "true" : "false"
        )

        if let current = activeRecorder?.meetingId, current != event.meetingId { return }
        let startedAt = self.activeRecorderStartedAt ?? Date(
            timeIntervalSinceNow: -event.totalDurationSeconds
        )
        let continuation = activeReconnect?.continuation
        let recorder = activeRecorder
        let endedAt = now()
        let language = config.preferredLanguage

        // Cleanup runs first so isRecording flips false before the
        // processing pipeline (which can throw) gets a chance to fail.
        self.activeRecorder = nil
        self.activeRecorderStartedAt = nil
        self.activeReconnect = nil
        // Clear pause provenance: the recording is over, so there is no
        // current pause state to track. The next recording starts fresh.
        self.pauseProvenance = nil
        recorderAudioLevelTask?.cancel()
        recorderAudioLevelTask = nil
        recorderDurationTask?.cancel()
        recorderDurationTask = nil
        // CRITICAL: do NOT cancel `recorderFinalizedTask` here. This method
        // runs *inside* that task's `for await` loop — cancelling it would
        // mark the current Task as cancelled, and every subsequent `await`
        // in the processors would throw `CancellationError`.
        // The task's loop will iterate to the next event normally; if the
        // recorder finalizes for good its `finalizedStream` completes and
        // the loop exits on its own. No leak — the recorder owns the
        // stream lifecycle.
        pill?.hide()

        // A zero-frame part has no WAV and can never earn a processing
        // receipt. Never make the next recording depend on such a part.
        // A silent WAV has samples and remains a valid predecessor.
        if event.reason == .autoEnd, !event.chunkURLs.isEmpty, !event.writeFailed, config.isEnabled {
            stagePendingReconnect(PendingReconnect(event: event, startedAt: startedAt, endedAt: endedAt,
                                                   continuation: continuation))
        }
        if let root = recorderStagingRoot, !event.writeFailed && (event.chunkURLs.isEmpty || !config.isEnabled) {
            manifestStore.delete(in: root.appendingPathComponent(event.meetingId.uuidString))
        }
        if config.isEnabled && (preparingToQuit || event.writeFailed) {
            let saved = persistFinalizeManifest(event: event, startedAt: startedAt, endedAt: endedAt,
                language: language, reconnectMarkers: [], continuation: continuation, awaitingFirstAttempt: true)
            if let recorder, !saved || event.writeFailed {
                pendingSaves[event.meetingId] = PendingSave(recorder: recorder, event: event,
                    startedAt: startedAt, endedAt: endedAt, language: language, continuation: continuation)
                if !preparingToQuit {
                    onRecordingProblem("The recording couldn’t be saved completely. Check disk space and quit Whytap to retry.")
                }
            }
        } else if config.isEnabled && !event.chunkURLs.isEmpty {
            _ = enqueueFinalizedRecording(event: event, startedAt: startedAt, endedAt: endedAt,
                reconnectMarkers: [], language: language, continuation: continuation)
        }
        // Publish the completed part and reconnect candidate before yielding.
        // Cleanup may suspend while the detector already reports a new call;
        // it must never hide that call's newer suggestion afterward.
        if let buffer { await buffer.gc() }
    }

    private func stagePendingReconnect(_ pending: PendingReconnect) {
        pendingReconnectExpiryTask?.cancel()
        pendingReconnect = pending
        let delay = max(0, pending.deadline.timeIntervalSince(now()))
        pendingReconnectExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled,
                  self?.pendingReconnect?.event.meetingId == pending.event.meetingId else { return }
            self?.clearPendingReconnect()
        }
    }

    /// The three-minute candidate is only a UI choice; processing already
    /// started when this part ended. Skip/expiry never dispatch it twice.
    private func clearPendingReconnect() {
        pendingReconnect = nil
        pendingReconnectExpiryTask?.cancel()
        pendingReconnectExpiryTask = nil
    }

    // MARK: - FinalizedEvent -> processing pipeline

    /// Route a finalized recording to the BYOK processor (user's own STT +
    /// LLM providers). Pulled out of `handleFinalizedEvent` so the cleanup
    /// path stays readable.
    ///
    /// Durability: a `manifest.json` is written into the recorder's staging
    /// dir (alongside the WAV chunks) BEFORE processing starts. If the app
    /// quits mid-processing, the manifest + chunks survive on disk and the
    /// next launch's `recoverFinalizeManifestsOnLaunch` re-runs the whole
    /// sequence. On success the manifest is deleted with the staging dir.
    ///
    /// `internal` (not `private`) so tests can await it directly and assert
    /// on the manifest lifecycle without racing the detached task
    /// `handleFinalizedEvent` wraps it in.
    func dispatchFinalizedForProcessing(
        event: MeetingRecorder.FinalizedEvent,
        startedAt: Date,
        endedAt: Date? = nil,
        reconnectMarkers: [TranscriptReconnectMarker] = [],
        continuation: MeetingContinuation? = nil
    ) async {
        await dispatchFinalizedForProcessing(
            event: event,
            startedAt: startedAt,
            endedAt: endedAt,
            reconnectMarkers: reconnectMarkers,
            language: config.preferredLanguage, continuation: continuation
        )
    }

    /// Core of `dispatchFinalizedForProcessing` with the protocol language
    /// pinned explicitly: a fresh Stop passes the current preference, manifest
    /// recovery passes the language captured at Stop time so a toggle between
    /// the failed Stop and the relaunch does not change the recovered meeting.
    func dispatchFinalizedForProcessing(
        event: MeetingRecorder.FinalizedEvent,
        startedAt: Date, endedAt: Date?, reconnectMarkers: [TranscriptReconnectMarker],
        language: String?, continuation: MeetingContinuation? = nil
    ) async {
        guard config.isEnabled else { return }
        await enqueueFinalizedRecording(event: event, startedAt: startedAt, endedAt: endedAt ?? now(),
            reconnectMarkers: reconnectMarkers, language: language, continuation: continuation).value
    }

    /// Register the part before returning from Stop. Arrival order cannot be
    /// reversed by scheduling two detached tasks, and every queued part has its
    /// own durable manifest while earlier parts finish.
    private func enqueueFinalizedRecording(
        event: MeetingRecorder.FinalizedEvent,
        startedAt: Date, endedAt: Date, reconnectMarkers: [TranscriptReconnectMarker],
        language: String?, continuation: MeetingContinuation?
    ) -> Task<Void, Never> {
        if let existing = processingTasks[event.meetingId] { return existing }
        let meetingId = continuation?.meetingId ?? event.meetingId
        persistFinalizeManifest(event: event, startedAt: startedAt, endedAt: endedAt,
            language: language, reconnectMarkers: reconnectMarkers, continuation: continuation)
        let previous = processingTails[meetingId].flatMap { processingTasks[$0] }
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await self.processFinalizedRecording(event: event, startedAt: startedAt, endedAt: endedAt,
                reconnectMarkers: reconnectMarkers, language: language, continuation: continuation)
            self.processingTasks[event.meetingId] = nil
            if self.processingTails[meetingId] == event.meetingId { self.processingTails[meetingId] = nil }
        }
        processingTasks[event.meetingId] = task
        processingTails[meetingId] = event.meetingId
        return task
    }

    private func processFinalizedRecording(
        event: MeetingRecorder.FinalizedEvent,
        startedAt: Date, endedAt: Date, reconnectMarkers: [TranscriptReconnectMarker],
        language: String?, continuation: MeetingContinuation?
    ) async {
        guard config.isEnabled else {
            os_log(
                "handleFinalizedEvent processing no-op (feature disabled)",
                log: Self.log, type: .info
            )
            return
        }
        let targetMeetingId = continuation?.meetingId ?? event.meetingId
        if (try? await meetingsStore?.hasProcessedRecording(event.meetingId)) == true {
            // A late duplicate must not reset the edited note's metadata or
            // version before the processor checks its idempotency receipt.
            _ = try? await meetingsStore?.updateProgress(id: targetMeetingId, status: .ready)
            if let directory = event.chunkURLs.first?.deletingLastPathComponent() {
                try? FileManager.default.removeItem(at: directory)
            }
            eventsContinuation.yield(.newMeetingAvailable(id: targetMeetingId))
            refreshOpenWindowIfNeeded()
            return
        }
        let progressBeforeAttempt = try? await meetingsStore?.progressState(id: targetMeetingId)

        if let meetingsStore, continuation == nil {
            let meta = Self.progressMeta(
                id: targetMeetingId,
                startedAt: startedAt,
                endedAt: endedAt,
                durationSeconds: Self.roundedDurationSeconds(event.totalDurationSeconds),
                status: .transcribing,
                title: event.sourceTitle
            )
            try? await meetingsStore.upsertProgress(meta: meta, status: .transcribing)
            refreshOpenWindowIfNeeded()
        }

        if continuation != nil {
            try? await meetingsStore?.beginContinuationUpdate(id: targetMeetingId)
            refreshOpenWindowIfNeeded()
        }

        if let directProcessor, directProcessor.shouldProcessDirectly() {
            do {
                let meetingId = try await directProcessor.process(
                    event: event,
                    startedAt: startedAt,
                    language: language,
                    meetingsStore: meetingsStore, continuation: continuation, endedAt: endedAt
                )
                try await persistReconnectMarkersIfNeeded(
                    reconnectMarkers,
                    meetingId: meetingId
                )
                try? await meetingsStore?.updateProgress(id: meetingId, status: .ready)
                let transcriptOnly = ((try? await meetingsStore?.markdown(id: meetingId)) ?? nil)
                    == MeetingBYOKProcessor.transcriptOnlyMarkdown
                eventsContinuation.yield(transcriptOnly ? .meetingTranscriptAvailable(id: meetingId)
                    : .newMeetingAvailable(id: meetingId))
                refreshOpenWindowIfNeeded()
            } catch KeychainError.unhandledError(errSecInDarkWake) {
                // macOS cannot show a Keychain prompt in a dark wake or while
                // the lid closes, so this says nothing about the meeting. Keep
                // it staged without a failure event and put back the failure
                // the attempt replaced; startReady() after a full wake retries.
                // WHY: .project-docs/decisions/2026-10-18-meeting-recovery-dark-wake.md
                os_log(
                    "handleFinalizedEvent BYOK processing deferred until full wake (meetingId: %{public}@)",
                    log: Self.log,
                    type: .default,
                    event.meetingId.uuidString
                )
                if let prior = progressBeforeAttempt,
                   prior.status == .failed || (continuation != nil && prior.status == .ready) {
                    _ = try? await meetingsStore?.updateProgress(
                        id: targetMeetingId, status: prior.status, failureReason: prior.failureReason
                    )
                }
                refreshOpenWindowIfNeeded()
            } catch {
                os_log(
                    "handleFinalizedEvent BYOK processing failed (meetingId: %{public}@, error: %{public}@)",
                    log: Self.log,
                    type: .error,
                    event.meetingId.uuidString,
                    String(describing: error)
                )
                eventsContinuation.yield(.meetingFailed(id: targetMeetingId, error: String(describing: error)))
                try? await meetingsStore?.updateProgress(
                    id: targetMeetingId,
                    status: .failed,
                    failureReason: String(describing: error)
                )
                refreshOpenWindowIfNeeded()
            }
            return
        }

        // No provider is configured: the recording stays staged (manifest +
        // chunks) and is retried on the next launch once the user has set up
        // BYOK keys in Settings -> Keys & models, for at most
        // `failedRecordingRetention`.
        os_log(
            "handleFinalizedEvent no processor configured (meetingId: %{public}@) — recording kept for later",
            log: Self.log, type: .error,
            event.meetingId.uuidString
        )
        eventsContinuation.yield(.meetingFailed(id: targetMeetingId, error: Self.processorNotConfiguredMessage))
        try? await meetingsStore?.updateProgress(
            id: targetMeetingId,
            status: .failed,
            failureReason: Self.processorNotConfiguredMessage
        )
        refreshOpenWindowIfNeeded()
    }

    /// Write the recovery manifest next to the chunks. A manifest we could
    /// not persist is not fatal — processing still runs — but it means this
    /// meeting is NOT crash-safe, so log it loudly.
    @discardableResult
    private func persistFinalizeManifest(
        event: MeetingRecorder.FinalizedEvent,
        startedAt: Date,
        endedAt: Date,
        language: String?,
        reconnectMarkers: [TranscriptReconnectMarker],
        continuation: MeetingContinuation? = nil,
        awaitingFirstAttempt: Bool = false
    ) -> Bool {
        guard let firstChunkURL = event.chunkURLs.first else { return !event.writeFailed }
        let recorderDir = firstChunkURL.deletingLastPathComponent()
        var manifest = MeetingFinalizeManifest(
            recorderMeetingId: event.meetingId,
            startedAt: startedAt,
            endedAt: endedAt,
            durationSeconds: Self.roundedDurationSeconds(event.totalDurationSeconds),
            language: language,
            chunkFileNames: event.chunkURLs.map(\.lastPathComponent),
            isFinal: true
        )
        manifest.awaitingFirstAttempt = awaitingFirstAttempt
        manifest.reconnectMarkers = reconnectMarkers
        manifest.continuation = continuation
        manifest.sourceTitle = event.sourceTitle
        manifest.transcriptOnly = event.transcriptOnly ? true : nil
        do {
            try manifestStore.write(manifest, to: recorderDir)
            return true
        } catch {
            os_log(
                "manifest write failed (recorderId: %{public}@, error: %{public}@) — meeting not crash-safe",
                log: Self.log, type: .error,
                event.meetingId.uuidString, String(describing: error)
            )
            return false
        }
    }

    // MARK: - A meeting from an audio file

    /// What became of an audio file handed to `importAudioFile`.
    enum AudioImportOutcome: Equatable, Sendable {
        /// The meeting is stored (notes, transcript only, or "No speech detected").
        case ready(UUID)
        /// The meeting is listed as failed with its reason; its staged audio
        /// is retried like a failed recording's.
        case failed(UUID)
        /// Nothing was made from the file.
        case refused(MeetingAudioImportError)
    }

    /// Makes a meeting from an audio file. The file is decoded into a staging
    /// directory in the recorder's format and then goes the way of a recording
    /// the user stopped: manifest, the Meetings provider, kept transcript,
    /// notes, events, retries. Returns when that run is over. The file itself
    /// is only read. Works during a recording (no microphone is involved) and
    /// with the detector switched off: dropping a file is the user's request.
    // WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
    func importAudioFile(
        at url: URL,
        mode: MeetingFileImportMode = .notes,
        convert: @escaping @Sendable (URL, URL) async throws -> MeetingAudioFileImporter.Converted = {
            try await MeetingAudioFileImporter().convert($0, into: $1)
        }
    ) async -> AudioImportOutcome {
        switch await stageAudioFile(at: url, mode: mode, convert: convert) {
        case .success(let recordingId): return await processStagedAudioFile(recordingId)
        case .failure(let reason): return .refused(reason)
        }
    }

    /// A file that is decoded and has its manifest on disk, waiting for its
    /// turn at the provider.
    private struct StagedAudioFile {
        let event: MeetingRecorder.FinalizedEvent
        let startedAt: Date
        let endedAt: Date
        let language: String?
    }
    private var stagedAudioFiles: [UUID: StagedAudioFile] = [:]

    /// Whether a dropped file can be taken at all (the kill switch, the store,
    /// the staging folder). The drop area is not shown otherwise.
    var canImportAudioFiles: Bool {
        config.isEnabled && meetingsStore != nil && recorderStagingRoot != nil
    }

    /// Why this file will not become a meeting, found without decoding it
    /// (its type, its tracks, its length), or `nil`. The drop area asks
    /// before it says "Added".
    func audioFileRefusal(at url: URL) async -> MeetingAudioImportError? {
        guard MeetingAudioFileImporter.isRecordingFile(url) else { return .notAudio }
        guard canImportAudioFiles else { return .unavailable }
        return await MeetingAudioFileImporter.refusal(for: url)
    }

    /// For a whole drop: `nil` when at least one file can be taken, else the
    /// first file's reason.
    func audioFilesRefusal(_ urls: [URL]) async -> MeetingAudioImportError? {
        var first: MeetingAudioImportError?
        for url in urls {
            guard let reason = await audioFileRefusal(at: url) else { return nil }
            first = first ?? reason
        }
        return first ?? .notAudio
    }

    /// First half of an import: decodes the file into the staging folder and
    /// writes the recording's manifest. From here the file is as safe as a
    /// stopped recording: quitting, a crash or a restart for an update leave
    /// it to launch recovery. Files are staged as soon as they are dropped,
    /// before the ones ahead of them finish at the provider, so a queue is
    /// never only in memory for longer than its decoding takes.
    // WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
    func stageAudioFile(
        at url: URL,
        mode: MeetingFileImportMode = .notes,
        convert: @escaping @Sendable (URL, URL) async throws -> MeetingAudioFileImporter.Converted = {
            try await MeetingAudioFileImporter().convert($0, into: $1)
        }
    ) async -> Result<UUID, MeetingAudioImportError> {
        guard MeetingAudioFileImporter.isRecordingFile(url) else { return .failure(.notAudio) }
        guard canImportAudioFiles, let stagingRoot = recorderStagingRoot else {
            return .failure(.unavailable)
        }
        let droppedAt = now()
        let recordingId = UUID()
        let dir = stagingRoot.appendingPathComponent(recordingId.uuidString, isDirectory: true)
        importingRecordingIds.insert(recordingId)

        let converted: MeetingAudioFileImporter.Converted
        do {
            converted = try await Task.detached(priority: .userInitiated) {
                try await convert(url, dir)
            }.value
        } catch {
            importingRecordingIds.remove(recordingId)
            try? FileManager.default.removeItem(at: dir)
            os_log(
                "audio file import refused (recordingId: %{public}@, reason: %{public}@)",
                log: Self.log, type: .info,
                recordingId.uuidString,
                String(describing: (error as? MeetingAudioImportError) ?? .unreadable)
            )
            return .failure((error as? MeetingAudioImportError) ?? .unreadable)
        }

        // Dated by the drop, not by the file: the list is sorted and grouped
        // by this date, and a meeting the user just made belongs at its top.
        // A file's own dates are often its download time anyway.
        let startedAt = droppedAt
        let event = MeetingRecorder.FinalizedEvent(
            meetingId: recordingId,
            chunkURLs: converted.chunkURLs,
            totalDurationSeconds: converted.durationSeconds,
            reason: .user,
            sourceTitle: MeetingAudioFileImporter.title(of: url),
            transcriptOnly: mode == .transcript
        )
        let staged = StagedAudioFile(
            event: event, startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(converted.durationSeconds),
            language: config.preferredLanguage
        )
        persistFinalizeManifest(event: event, startedAt: staged.startedAt, endedAt: staged.endedAt,
            language: staged.language, reconnectMarkers: [], continuation: nil)
        stagedAudioFiles[recordingId] = staged
        os_log(
            "audio file staged as a recording (recordingId: %{public}@, chunks: %{public}d, duration_s: %{public}d)",
            log: Self.log, type: .info,
            recordingId.uuidString, converted.chunkURLs.count,
            Self.roundedDurationSeconds(converted.durationSeconds)
        )
        return .success(recordingId)
    }

    /// Second half: the staged file goes through the recorded meeting's
    /// pipeline; returns when its meeting is ready or failed.
    func processStagedAudioFile(_ recordingId: UUID) async -> AudioImportOutcome {
        defer { importingRecordingIds.remove(recordingId) }
        guard let staged = stagedAudioFiles.removeValue(forKey: recordingId) else {
            return .refused(.unavailable)
        }
        await enqueueFinalizedRecording(
            event: staged.event, startedAt: staged.startedAt, endedAt: staged.endedAt,
            reconnectMarkers: [], language: staged.language, continuation: nil
        ).value
        let status = try? await meetingsStore?.progressStatus(id: recordingId)
        return status == .ready ? .ready(recordingId) : .failed(recordingId)
    }

    // MARK: - Launch recovery from staged manifests

    /// Recover meetings whose processing never finished before a crash /
    /// quit: staging dirs with a `manifest.json` still present. For each,
    /// rebuild the finalized event from the manifest and re-run the
    /// processing pipeline so the fully recorded meeting reaches the UI.
    ///
    /// `internal` so the durability tests can await it directly. Wired
    /// into the launch flow by `resumePendingProcessingOnLaunch`.
    func recoverFinalizeManifestsOnLaunch() async {
        guard !preparingToQuit, let stagingRoot = recorderStagingRoot else { return }
        let overdueFirstAttempts = await releaseUnneededStagedRecordings(in: stagingRoot)
        await failInterruptedNotesRetries(stagingRoot: stagingRoot)
        guard config.isEnabled else { return }
        let entries = manifestStore.scan(stagingRoot: stagingRoot)
        guard !entries.isEmpty else { return }

        os_log(
            "manifest recovery scan found candidates (count: %{public}d)",
            log: Self.log, type: .info,
            entries.count
        )

        for scannedEntry in entries.sorted(by: { $0.manifest.startedAt < $1.manifest.startedAt }) {
            guard !preparingToQuit else { return }
            let dir = scannedEntry.dir
            // A wake can race capture, a suspended start or an existing job.
            let id = scannedEntry.manifest.recorderMeetingId
            guard !isStagedRecordingInUse(id) else { continue }
            // Earlier work can suspend this pass while Stop replaces a partial
            // manifest. Preserve the final chunk list, language and end time.
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(MeetingFinalizeManifest.fileName)),
                  let latest = try? JSONDecoder().decode(MeetingFinalizeManifest.self, from: data),
                  latest.recorderMeetingId == id else { continue }
            let overdue = overdueFirstAttempts.contains(id)
            let entry = MeetingFinalizeManifestStore.Entry(dir: dir, manifest: latest)
            // A meeting that already reached the store (note on disk) needs no
            // re-processing, and its staged recording is the leftover of a run
            // that stopped after the insert: release it and move on.
            let committed = (try? await meetingsStore?.hasProcessedRecording(entry.manifest.recorderMeetingId)) == true
            if committed {
                let target = entry.manifest.continuation?.meetingId ?? entry.manifest.recorderMeetingId
                _ = try? await meetingsStore?.updateProgress(id: target, status: .ready)
                try? FileManager.default.removeItem(at: dir)
                continue
            }
            if entry.manifest.continuation == nil,
               await restoreReadyLocalMeetingIfPresent(meetingId: entry.manifest.recorderMeetingId) {
                releaseStagedRecording(in: dir)
                continue
            }
            // Recovered recordings never re-nudge for reconnect: they are
            // processed as-is (the grace window ended with the previous run).
            let interrupted = !latest.isFinal || latest.awaitingFirstAttempt == true || overdue
            let recovered = await Task.detached(priority: .utility) {
                Self.finalizedEvent(from: latest, in: dir, validateChunks: interrupted)
            }.value
            guard !isStagedRecordingInUse(id), manifestStore.manifestExists(in: dir) else { continue }
            guard let event = recovered else {
                if overdue { _ = await expireStagedRecording(entry) }
                os_log(
                    "manifest recovery skipped — no chunks on disk (dir: %{public}@)",
                    log: Self.log, type: .error,
                    dir.lastPathComponent
                )
                continue
            }
            guard !preparingToQuit else { return }
            if interrupted && !meetingsEnabled() {
                if overdue { _ = await expireStagedRecording(entry) }
                continue
            }
            os_log(
                "manifest recovered (dir: %{public}@)",
                log: Self.log, type: .info,
                dir.lastPathComponent
            )
            await dispatchFinalizedForProcessing(
                event: event,
                startedAt: entry.manifest.startedAt,
                endedAt: entry.manifest.isFinal ? entry.manifest.endedAt
                    : entry.manifest.startedAt.addingTimeInterval(event.totalDurationSeconds),
                reconnectMarkers: entry.manifest.reconnectMarkers ?? [],
                language: entry.manifest.language, continuation: entry.manifest.continuation
            )
            // A first attempt after the retry window gets no new day of
            // storage. On success the processor already removed the files.
            if overdue, manifestStore.manifestExists(in: dir), await expireStagedRecording(entry) {
                refreshOpenWindowIfNeeded()
            }
        }
    }

    /// Root the recorder factory stages chunks under, resolved from the
    /// injected `recorderStagingRoot` closure. `nil` when no factory is wired
    /// (early-stage tests).
    private var recorderStagingRoot: URL? { stagingRootProvider?() }

    /// Rebuild a `FinalizedEvent` from a persisted manifest. Chunks the
    /// manifest names but that no longer exist on disk are dropped; when no
    /// mixed chunk survives the recording is unrecoverable.
    nonisolated static func finalizedEvent(
        from manifest: MeetingFinalizeManifest,
        in dir: URL,
        validateChunks: Bool = false
    ) -> MeetingRecorder.FinalizedEvent? {
        let fm = FileManager.default
        let names: [String]
        if manifest.isFinal {
            names = manifest.chunkFileNames
        } else {
            names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter {
                $0.range(of: #"^chunk-[0-9]+(-prerecord)?\.wav$"#, options: .regularExpression) != nil
            }.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
        }
        var pcmBytes = 0
        let chunkURLs = names.compactMap { name -> URL? in
            guard name == (name as NSString).lastPathComponent, name.hasSuffix(".wav") else { return nil }
            let url = dir.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path) else { return nil }
            if !manifest.isFinal || validateChunks {
                // A torn final chunk must not invalidate earlier, complete
                // chunks when the provider assembles its request.
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      let pcm = try? MeetingAudioUpload.pcmBody(url), !pcm.isEmpty else { return nil }
                pcmBytes += pcm.count
            }
            return url
        }
        guard !chunkURLs.isEmpty else { return nil }
        return MeetingRecorder.FinalizedEvent(
            meetingId: manifest.recorderMeetingId,
            chunkURLs: chunkURLs,
            totalDurationSeconds: manifest.isFinal ? TimeInterval(manifest.durationSeconds)
                : Double(pcmBytes) / Double(MeetingAudioUpload.bytesPerSecond),
            reason: .user,
            interruptedBySleep: false,
            sourceTitle: manifest.sourceTitle,
            transcriptOnly: manifest.transcriptOnly ?? false
        )
    }

    // MARK: - Stage 9 sleep / wake lifecycle hooks

    /// Called from `AppDelegate`'s `PowerStateCoordinator.onPause`
    /// (i.e. `NSWorkspace.willSleepNotification`) when system sleep is
    /// about to begin. If a meeting recording is active, flush the
    /// in-flight chunk to disk, release audio inputs, and
    /// transition the pill into `.paused` so the user sees the dimmed
    /// waveform + Paused affordance instead of a frozen recording
    /// indicator while the Mac is asleep.
    ///
    /// No-op when no recorder is active — concurrent state-transition
    /// guard for the case where sleep fires while the pill is still
    /// in `.suggesting` or `.hidden`.
    ///
    /// Wired pattern (Stage 9 plan §AppDelegate):
    /// ```
    /// PowerStateCoordinator(
    ///   onPause: { [weak self] in
    ///     self?.pauseRuntimeForSleep()
    ///     Task { @MainActor [weak self] in
    ///       await self?.meetingsCoordinator?.pauseRecordingIfActive()
    ///     }
    ///   },
    ///   ...
    /// )
    /// ```
    func pauseRecordingIfActive() async {
        guard let recorder = activeRecorder else {
            os_log(
                "sleep observed but no recording active — pause no-op",
                log: Self.log, type: .info
            )
            return
        }
        guard let meetingId = recorder.meetingId else { return }
        os_log(
            "sleep observed during recording (meetingId: %{public}@)",
            log: Self.log, type: .info,
            meetingId.uuidString
        )

        // Provenance guard: if the user already paused the recording
        // before sleep arrived, do NOT overwrite the user provenance with
        // `.system`. Doing so would let the subsequent wake call
        // auto-resume a recording the user deliberately paused — a
        // privacy violation. When the recording is already paused the
        // recorder.pause() call is also a no-op at the writer level
        // (MeetingRecorder's gate), so we can skip it safely.
        if recorder.isPaused && pauseProvenance == .user {
            os_log(
                "sleep observed but recording already user-paused — provenance unchanged",
                log: Self.log, type: .info
            )
            return
        }

        // Mark as system-paused BEFORE calling pause() so the provenance
        // is consistent with the recorder's state the instant pause() returns.
        pauseProvenance = .system
        await recorder.pause()
        guard activeRecorder === recorder, recorder.isRunning, recorder.isPaused else { return }
        // Transition the pill directly via `show(.paused(...))` so the
        // pill does NOT emit a `.pause` event (those are reserved for
        // the user-initiated path through the Pause button — calling
        // `controller.pause()` here would loop back into the coordinator
        // via `handlePillEvent`).
        let duration = currentRecorderDuration()
        pill?.show(.paused(
            meetingId: meetingId,
            audioLevel: 0,
            duration: duration
        ))
    }

    /// Called from `AppDelegate`'s `PowerStateCoordinator.onRearm` on
    /// both `.full` (paired sleep + wake) and `.soft` (wake without a
    /// preceding will-sleep). If `pauseProvenance == .system` (the
    /// coordinator paused on behalf of OS sleep), try to resume the recorder:
    ///
    /// - **Success** → pill flips back to `.recording`.
    /// - **Failure** (audio cannot be reattached post-sleep — Apple
    ///   known issue) → finalize the recording via
    ///   `recorder.stop(.systemError, interruptedBySleep: true)` so
    ///   the partial recording still reaches the processor with the
    ///   sleep marker set.
    ///
    /// `.soft` and `.full` take the same code path: per
    /// `PowerStateCoordinator` doc, `.soft` indicates the wake fired
    /// without a paired pause so the kernel may have silently invalidated
    /// audio output anyway — defensive reinstall + resume is the
    /// safest action in both cases.
    ///
    /// No-op when there is no active recorder, or when the pause was
    /// user-initiated (`pauseProvenance == .user`). User-paused
    /// recordings are only resumed by the user's own tap on the pill's
    /// play button (via `handlePillEvent(.resume)`), never by the wake
    /// path — that would silently override deliberate user intent (privacy
    /// bug: the user paused because they didn't want audio captured right
    /// now, and a wake-induced resume would restart capture without consent).
    ///
    /// Returns the forced `FinalizedEvent` when resume fails and the
    /// coordinator falls back to `recorder.stop(.systemError, ...)`.
    /// Returns `nil` on the success path and on no-op. Production
    /// callers (`AppDelegate`'s onRearm closure) discard the return —
    /// the event is also delivered through the recorder's finalize
    /// stream so the coordinator's existing drain task picks it up
    /// for upload. The return is here so unit tests can observe the
    /// `interruptedBySleep` flag without racing the stream consumer.
    @discardableResult
    func resumeRecordingIfPaused(
        reason: PowerStateCoordinator.WakeReason
    ) async -> MeetingRecorder.FinalizedEvent? {
        guard let recorder = activeRecorder, let meetingId = recorder.meetingId else {
            return nil
        }
        // Only auto-resume recordings that were paused by the SYSTEM (sleep).
        // A user-paused recording stays paused through sleep/wake cycles until
        // the user explicitly taps the play button. Checking provenance rather
        // than pill state avoids the ambiguity: both sleep-pause and user-pause
        // land the pill in `.paused`, so pill state alone cannot distinguish them.
        guard pauseProvenance == .system else {
            if pauseProvenance == .user {
                os_log(
                    "wake observed but pause was user-initiated — skipping auto-resume (meetingId: %{public}@)",
                    log: Self.log, type: .info,
                    meetingId.uuidString
                )
            }
            return nil
        }
        os_log(
            "wake observed (reason: %{public}@, meetingId: %{public}@)",
            log: Self.log, type: .info,
            reason == .full ? "full" : "soft",
            meetingId.uuidString
        )
        do {
            try await recorder.resume()
            guard activeRecorder === recorder, recorder.isRunning, !recorder.isPaused else { return nil }
            // Resume succeeded: the recorder is active again, no current
            // pause. Clear provenance so the coordinator is back to a
            // clean running state.
            pauseProvenance = nil
            let duration = currentRecorderDuration()
            pill?.show(.recording(
                meetingId: meetingId,
                audioLevel: 0,
                duration: duration
            ))
            os_log(
                "recording resumed (meetingId: %{public}@)",
                log: Self.log, type: .info,
                meetingId.uuidString
            )
            return nil
        } catch {
            os_log(
                "audio reattach failed (meetingId: %{public}@, error: %{public}@) — finalizing partial recording",
                log: Self.log, type: .error,
                meetingId.uuidString, String(describing: error)
            )
            // The pause is over either way — clear provenance here, at the
            // decision point. (`handleFinalizedEvent` also clears it via the
            // finalize stream, but this branch should not depend on that.)
            pauseProvenance = nil
            // Force-finalize: drop into the existing finalize stream
            // path with the sleep-interruption marker so the processing
            // pipeline can flag the partial transcript.
            let event = await recorder.stop(reason: .systemError, interruptedBySleep: true)
            os_log(
                "recording finalized due to reattach failure (meetingId: %{public}@)",
                log: Self.log, type: .info,
                meetingId.uuidString
            )
            return event
        }
    }

    /// Map a stop reason to its observability label. Centralised so the
    /// `os_log` formatter in `handleFinalizedEvent` does not have to
    /// drift from the recorder's own `reasonLabel` if a new case lands.
    private static func reasonLabel(_ reason: MeetingRecorderStopReason) -> String {
        switch reason {
        case .user: return "user"
        case .autoEnd: return "auto_end"
        case .forced: return "forced"
        case .systemError: return "system_error"
        }
    }

    /// Returns true when a locally durable note makes recovery unnecessary.
    /// The markdown file is the source of truth: a row may say `.failed`,
    /// but the complete note still exists. Repair that stale status to
    /// `.ready` in place.
    private func restoreReadyLocalMeetingIfPresent(meetingId: UUID) async -> Bool {
        guard let store = meetingsStore else { return false }
        let status = try? await store.progressStatus(id: meetingId)
        let hasLocalNote = (try? await store.markdown(id: meetingId)) != nil
        guard status == .ready || hasLocalNote else { return false }

        if status != .ready, hasLocalNote {
            _ = try? await store.updateProgress(id: meetingId, status: .ready)
            refreshOpenWindowIfNeeded()
            os_log(
                "repaired stale progress status from durable local note (meetingId: %{public}@)",
                log: Self.log, type: .info,
                meetingId.uuidString
            )
        }
        return true
    }

    /// Frees the staged recording of a meeting that is already stored. The
    /// processors remove it right after the insert, so what is still here
    /// belongs to a run that stopped in between. A ready row without a note
    /// loses it too: no audio is kept once processing is over.
    /// WHY: .project-docs/decisions/2026-10-18-delete-meeting-and-staged-audio.md,
    /// .project-docs/decisions/2026-10-22-no-retained-meeting-audio.md
    private func releaseStagedRecording(in dir: URL) {
        do {
            try FileManager.default.removeItem(at: dir)
            os_log(
                "released staged recording of a stored meeting (dir: %{public}@)",
                log: Self.log, type: .info,
                dir.lastPathComponent
            )
        } catch {
            os_log(
                "could not release staged recording (dir: %{public}@, error: %{public}@)",
                log: Self.log, type: .error,
                dir.lastPathComponent, String(describing: error)
            )
            manifestStore.delete(in: dir)
        }
    }

    // MARK: - Staged audio retention

    /// Meeting audio stays on disk only while it can still become a note.
    /// A directory without a decodable manifest has no recovery path and goes
    /// once nothing wrote to it for `unmanagedRecordingGrace`
    /// (`failedRecordingRetention` when an unreadable manifest is present).
    /// A recording whose note still failed `failedRecordingRetention` after
    /// its last chunk is deleted, and its meeting keeps a failure saying so.
    /// The active recording, a live Reconnect part, recordings being processed
    /// and directories not named by a recording id are never touched.
    /// Returns overdue recordings reserved for their first attempt in this
    /// same recovery pass, in the normal chronological order.
    /// WHY: .project-docs/decisions/2026-10-22-no-retained-meeting-audio.md
    /// .project-docs/decisions/2026-12-21-interrupted-meetings.md
    private func releaseUnneededStagedRecordings(in stagingRoot: URL) async -> Set<UUID> {
        let current = now()
        let manifests = manifestStore
        // Listing, dating and removal stay off the main thread; what a
        // recording uses is checked here, again after every suspension.
        let found = await Task.detached(priority: .utility) {
            Self.releasableStagedRecordings(in: stagingRoot, at: current, manifestStore: manifests)
        }.value

        let unmanaged = found.unmanaged.filter { dir in
            UUID(uuidString: dir.lastPathComponent).map { !isStagedRecordingInUse($0) } ?? false
        }
        if !unmanaged.isEmpty {
            let removed = await Self.removeDirectories(unmanaged)
            os_log(
                "released staged recordings without a manifest (removed: %{public}d, candidates: %{public}d)",
                log: Self.log, type: .info,
                removed, unmanaged.count
            )
        }

        var changedRows = false
        var firstAttempts = Set<UUID>()
        for entry in found.expired {
            let id = entry.manifest.recorderMeetingId
            guard !isStagedRecordingInUse(id) else { continue }
            if await shouldAttemptBeforeExpiry(entry) {
                firstAttempts.insert(id)
            } else if await expireStagedRecording(entry) {
                changedRows = true
            }
        }
        if changedRows { refreshOpenWindowIfNeeded() }
        return firstAttempts
    }

    /// Older Quit manifests did not flag deferred work. For a first part the
    /// store creates its progress row before calling the processor. A parent
    /// row alone cannot tell us whether a legacy continuation was attempted.
    private func shouldAttemptBeforeExpiry(_ entry: MeetingFinalizeManifestStore.Entry) async -> Bool {
        let manifest = entry.manifest
        guard config.isEnabled, meetingsEnabled(), manifest.sourceTitle == nil,
              UUID(uuidString: entry.dir.lastPathComponent) == manifest.recorderMeetingId else { return false }
        if !manifest.isFinal { return true }
        if let pending = manifest.awaitingFirstAttempt { return pending }
        guard manifest.continuation == nil, let meetingsStore else { return false }
        do {
            return try await meetingsStore.progressState(id: manifest.recorderMeetingId) == nil
        } catch {
            return false
        }
    }

    /// Deletes one recording whose retry window is over and settles its
    /// meeting: a committed recording or a Reconnect part of a meeting that
    /// keeps its note leaves that meeting ready; anything else stays failed
    /// with `recordingExpiredMessage`. Returns whether a row changed.
    private func expireStagedRecording(_ entry: MeetingFinalizeManifestStore.Entry) async -> Bool {
        let recordingId = entry.manifest.recorderMeetingId
        guard !isStagedRecordingInUse(recordingId) else { return false }
        let target = entry.manifest.continuation?.meetingId ?? recordingId
        let committed = (try? await meetingsStore?.hasProcessedRecording(recordingId)) == true
        guard !isStagedRecordingInUse(recordingId), !notesRetries.contains(target),
              await Self.removeDirectories([entry.dir]) == 1 else { return false }
        os_log(
            "expired staged recording removed (dir: %{public}@, committed: %{public}d)",
            log: Self.log, type: .info,
            entry.dir.lastPathComponent, committed ? 1 : 0
        )
        var keepsNote = false
        if !committed, entry.manifest.continuation != nil {
            keepsNote = ((try? await meetingsStore?.markdown(id: target)) ?? nil) != nil
                && !hasContinuationWork(for: target)
        }
        let ready = committed || keepsNote
        // A transcript made before the note failed outlives the audio.
        var keptTranscript = false
        if entry.manifest.continuation != nil {
            // A continued call's part that never got its notes: its meeting
            // keeps the earlier note, and nothing can show or retry this
            // transcript once the audio is gone.
            try? await meetingsStore?.removePendingTranscript(recordingId: recordingId)
        } else if !ready {
            let kept = (try? await meetingsStore?.pendingTranscript(recordingId: recordingId)) ?? nil
            keptTranscript = kept?.isEmpty == false
        }
        // The store never moves `.ready` back, so a stored note stays ready.
        let updated = try? await meetingsStore?.updateProgress(
            id: target,
            status: ready ? .ready : .failed,
            failureReason: ready ? nil
                : keptTranscript ? Self.recordingExpiredTranscriptKeptMessage : Self.recordingExpiredMessage
        )
        return updated == true
    }

    /// Whether another part of `meetingId` is recording, queued, processing or
    /// still staged, so its status belongs to that part.
    private func hasContinuationWork(for meetingId: UUID) -> Bool {
        if activeReconnect?.continuation.meetingId == meetingId || processingTails[meetingId] != nil {
            return true
        }
        guard let stagingRoot = recorderStagingRoot else { return false }
        return manifestStore.scan(stagingRoot: stagingRoot)
            .contains { $0.manifest.continuation?.meetingId == meetingId }
    }

    private func isStagedRecordingInUse(_ id: UUID) -> Bool {
        id == activeRecorder?.meetingId || id == startingRecorderId
            || id == activeReconnect?.recordingId || processingTasks[id] != nil
            || pendingSaves[id] != nil || importingRecordingIds.contains(id)
    }

    /// UUID-named directories nothing can process any more (no decodable
    /// manifest, quiet for `unmanagedRecordingGrace`, or for
    /// `failedRecordingRetention` with an undecodable one) and recordings
    /// whose newest chunk is older than `failedRecordingRetention`.
    nonisolated static func releasableStagedRecordings(
        in stagingRoot: URL,
        at current: Date,
        manifestStore: MeetingFinalizeManifestStore
    ) -> (unmanaged: [URL], expired: [MeetingFinalizeManifestStore.Entry]) {
        let dirs = (try? FileManager.default.contentsOfDirectory(
            at: stagingRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        guard !dirs.isEmpty else { return ([], []) }
        var managed: [String: MeetingFinalizeManifestStore.Entry] = [:]
        for entry in manifestStore.scan(stagingRoot: stagingRoot) {
            managed[entry.dir.lastPathComponent] = entry
        }
        var unmanaged: [URL] = []
        var expired: [MeetingFinalizeManifestStore.Entry] = []
        for dir in dirs {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  UUID(uuidString: dir.lastPathComponent) != nil else { continue }
            if let entry = managed[dir.lastPathComponent] {
                if let written = lastRecordedWrite(in: dir),
                   current.timeIntervalSince(written) >= failedRecordingRetention {
                    expired.append(entry)
                }
            } else {
                let window = manifestStore.manifestExists(in: dir)
                    ? failedRecordingRetention : unmanagedRecordingGrace
                if let written = lastWrite(in: dir), current.timeIntervalSince(written) >= window {
                    unmanaged.append(dir)
                }
            }
        }
        return (unmanaged, expired)
    }

    /// Removes the directories off the main thread; returns how many went.
    private nonisolated static func removeDirectories(_ dirs: [URL]) async -> Int {
        await Task.detached(priority: .utility) {
            dirs.filter { (try? FileManager.default.removeItem(at: $0)) != nil }.count
        }.value
    }

    /// When the recording's audio was last written: its newest chunk, which
    /// retries never rewrite (they rewrite the manifest and the Soniox
    /// checkpoint). Without chunks, the newest entry of the directory.
    nonisolated static func lastRecordedWrite(in dir: URL) -> Date? {
        guard let dates = modificationDates(in: dir) else { return nil }
        let chunks = dates.filter {
            $0.key.hasPrefix("chunk-") && $0.key.hasSuffix(".wav")
        }
        return chunks.values.max() ?? lastWrite(in: dir)
    }

    /// The newest modification of the directory itself or any direct entry;
    /// `nil` when the directory cannot be read, which keeps it.
    nonisolated static func lastWrite(in dir: URL) -> Date? {
        guard let own = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate else { return nil }
        guard let dates = modificationDates(in: dir) else { return nil }
        return max(own, dates.values.max() ?? own)
    }

    private nonisolated static func modificationDates(in dir: URL) -> [String: Date]? {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return nil }
        var dates: [String: Date] = [:]
        for url in urls {
            // An incomplete view of the directory cannot prove that its
            // newest recording is old enough to delete.
            guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else {
                return nil
            }
            dates[url.lastPathComponent] = date
        }
        return dates
    }

    // MARK: - Edit persistence

    /// Persist a note edit. Called by `MeetingsEditBridge` once a 500 ms
    /// debounce window expires. Writes the new markdown into the local store
    /// with a bumped version so the sidebar / viewer stay in step. A save that
    /// lands after Delete finds no meeting and is dropped quietly: nothing is
    /// written and no alert is shown.
    @discardableResult
    func saveNoteEdit(id: UUID, markdown: String, clientVersion: Int) async -> Bool {
        let result = await persistEdit(.init(meetingId: id, markdown: markdown, clientVersion: clientVersion))
        if case .saved = result { return true }
        return false
    }

    private func persistEdit(_ event: MeetingsEditBridge.EditEvent) async -> MeetingsEditBridge.SaveResult {
        let failure = MeetingsEditBridge.SaveResult.failed(
            "Couldn’t save the note. Check disk space, then choose Edit and Done to retry or Cancel to discard.")
        guard let store = meetingsStore, event.clientVersion >= 0, event.clientVersion < Int.max else {
            return failure
        }
        do {
            if let version = try await store.saveEdit(id: event.meetingId, markdown: event.markdown,
                                                      version: event.clientVersion + 1) {
                return .saved(version)
            }
            if try await store.progressStatus(id: event.meetingId) == nil { return .deleted }
            return .failed("The note changed elsewhere. Copy your changes, then choose Edit and Cancel to reload.")
        } catch {
            os_log("could not persist meeting edit", log: Self.log, type: .error)
            return failure
        }
    }

    // MARK: - Delete

    /// Deletes one meeting for good: its staged recording, row, note and
    /// transcript. `false` when the meeting is unknown, still being
    /// processed, or something could not be removed; the meeting then stays in
    /// the list so the user can retry. The staged recording goes first: while
    /// its manifest exists, launch recovery would bring the meeting back.
    /// WHY: .project-docs/decisions/2026-10-18-delete-meeting-and-staged-audio.md
    func recoverableAudio(_ id: UUID) -> MeetingAudioRecovery? {
        guard let root = recorderStagingRoot,
              let entry = manifestStore.scan(stagingRoot: root).first(where: {
                  $0.manifest.recorderMeetingId == id && $0.manifest.continuation == nil
              }),
              let written = Self.lastRecordedWrite(in: entry.dir),
              let event = Self.finalizedEvent(from: entry.manifest, in: entry.dir),
              !entry.manifest.isFinal || event.chunkURLs.count == entry.manifest.chunkFileNames.count,
              event.chunkURLs.allSatisfy({ url in
                  (try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]))
                      .map { $0.isRegularFile == true && $0.isSymbolicLink == false } == true
              }) else { return nil }
        return MeetingAudioRecovery(chunks: event.chunkURLs,
            expires: written.addingTimeInterval(Self.failedRecordingRetention))
    }

    private func notesRecovery(store: MeetingsStore) -> MeetingNotesRecovery {
        MeetingNotesRecovery(
            keptTranscript: { id in try await store.transcriptAwaitingNote(meetingId: id) },
            retryNotes: { [weak self] id in _ = await self?.retryNotes(meetingId: id) },
            audio: { [weak self] id in self?.recoverableAudio(id) }
        )
    }

    /// Retry notes in the note pane: writes the note of a failed meeting from
    /// its kept transcript. The recording is not needed and the speech
    /// provider is not called. `false` when nothing was written.
    // WHY: .project-docs/decisions/2026-11-19-meeting-transcript-kept.md
    @discardableResult
    func retryNotes(meetingId: UUID) async -> Bool {
        guard let store = meetingsStore, let directProcessor,
              activeReconnect?.continuation.meetingId != meetingId, processingTails[meetingId] == nil,
              !notesRetries.contains(meetingId)
        else {
            // The pane is showing "Writing the notes…": put its real state back.
            refreshOpenWindowIfNeeded()
            return false
        }
        // Claimed before the first suspension: a second click (or several
        // windows) arriving while the row is being read must find the retry
        // taken, or each would pay the notes model for the same note.
        notesRetries.insert(meetingId)
        defer {
            notesRetries.remove(meetingId)
            refreshOpenWindowIfNeeded()
        }
        guard let meta = (try? await store.list())?.first(where: { $0.id == meetingId }) else { return false }
        if meta.progressStatus == .ready {
            return await makeNotesForTranscriptOnlyMeeting(meetingId, store: store, processor: directProcessor)
        }
        guard meta.progressStatus == .failed else { return false }
        // While the recording is still staged, the retry is the ordinary
        // queued run: it keeps the language and reconnect markers captured at
        // Stop, cannot overlap launch recovery, and reuses the kept
        // transcript, so the speech provider is still not called.
        if let stagingRoot = recorderStagingRoot,
           let entry = manifestStore.scan(stagingRoot: stagingRoot).first(where: {
               $0.manifest.recorderMeetingId == meetingId && $0.manifest.continuation == nil
           }),
           let event = Self.finalizedEvent(from: entry.manifest, in: entry.dir) {
            await dispatchFinalizedForProcessing(
                event: event,
                startedAt: entry.manifest.startedAt,
                endedAt: entry.manifest.isFinal ? entry.manifest.endedAt
                    : entry.manifest.startedAt.addingTimeInterval(event.totalDurationSeconds),
                reconnectMarkers: entry.manifest.reconnectMarkers ?? [],
                language: entry.manifest.language, continuation: nil
            )
            return ((try? await store.progressState(id: meetingId)) ?? nil)?.status == .ready
        }
        let retry = MeetingNotesRetry(
            meetingId: meetingId, startedAt: meta.startedAt,
            endedAt: meta.endedAt ?? meta.startedAt.addingTimeInterval(TimeInterval(meta.durationSeconds)),
            durationSeconds: TimeInterval(meta.durationSeconds)
        )
        do {
            // The recording is gone, and with it the language captured at
            // Stop: the current preference is the best hint left.
            guard try await directProcessor.writeNotesFromKeptTranscript(
                retry, language: config.preferredLanguage, meetingsStore: store
            ) else { return false }
            eventsContinuation.yield(.newMeetingAvailable(id: meetingId))
            return true
        } catch KeychainError.unhandledError(errSecInDarkWake) {
            return false
        } catch {
            os_log(
                "retryNotes failed (meetingId: %{public}@, error: %{public}@)",
                log: Self.log, type: .error,
                meetingId.uuidString, String(describing: type(of: error))
            )
            let reason = (error as? MeetingNotesFailure)?.description
                ?? MeetingNotesFailure(error).description
            eventsContinuation.yield(.meetingFailed(id: meetingId, error: reason))
            _ = try? await store.updateProgress(id: meetingId, status: .failed, failureReason: reason)
            return false
        }
    }

    /// Make notes for a meeting stored with its transcript only. It stays a
    /// ready meeting either way: a failure is kept as the row's reason, which
    /// the note pane shows next to Make notes, and the list shows no failure.
    // WHY: .project-docs/decisions/2026-11-28-meeting-transcript-without-notes-model.md
    private func makeNotesForTranscriptOnlyMeeting(
        _ meetingId: UUID, store: MeetingsStore, processor: any MeetingDirectProcessing
    ) async -> Bool {
        do {
            guard try await processor.makeNotesForTranscriptOnlyMeeting(
                meetingId, language: config.preferredLanguage, meetingsStore: store
            ) else { return false }
            _ = try? await store.updateProgress(id: meetingId, status: .ready, failureReason: nil)
            eventsContinuation.yield(.newMeetingAvailable(id: meetingId))
            return true
        } catch KeychainError.unhandledError(errSecInDarkWake) {
            return false
        } catch {
            os_log(
                "make notes failed (meetingId: %{public}@, error: %{public}@)",
                log: Self.log, type: .error,
                meetingId.uuidString, String(describing: type(of: error))
            )
            let reason = (error as? MeetingNotesFailure)?.reason ?? MeetingNotesFailure(error).reason
            _ = try? await store.updateProgress(id: meetingId, status: .ready, failureReason: reason)
            return false
        }
    }

    /// A notes retry that the app quit in the middle of leaves its meeting
    /// "preparing the note" with no recording to recover it from. Such a
    /// meeting goes back to failed, with its transcript and Retry notes.
    private func failInterruptedNotesRetries(stagingRoot: URL) async {
        guard let store = meetingsStore, let metas = try? await store.list() else { return }
        let staged = Set(manifestStore.scan(stagingRoot: stagingRoot).map {
            $0.manifest.continuation?.meetingId ?? $0.manifest.recorderMeetingId
        })
        for meta in metas where meta.progressStatus == .generatingProtocol
            && !staged.contains(meta.id) && processingTails[meta.id] == nil
            && !notesRetries.contains(meta.id) && activeRecorder?.meetingId != meta.id {
            guard let kept = (try? await store.pendingTranscript(recordingId: meta.id)) ?? nil,
                  !kept.isEmpty else { continue }
            _ = try? await store.updateProgress(
                id: meta.id, status: .failed, failureReason: Self.notesInterruptedMessage
            )
        }
    }

    func deleteMeeting(id: UUID) async -> Bool {
        guard let store = meetingsStore else { return false }
        guard activeReconnect?.continuation.meetingId != id, processingTails[id] == nil,
              !notesRetries.contains(id) else { return false }
        guard let status = (try? await store.progressStatus(id: id)) ?? nil else {
            os_log(
                "deleteMeeting refused: unknown meeting (meetingId: %{public}@)",
                log: Self.log, type: .info,
                id.uuidString
            )
            return false
        }
        guard status.canBeDeleted else {
            os_log(
                "deleteMeeting refused: still processing (meetingId: %{public}@, status: %{public}@)",
                log: Self.log, type: .info,
                id.uuidString, status.rawValue
            )
            return false
        }
        // The store lookup above suspends the MainActor; a Reconnect or a
        // processing job may have begun while that lookup was in flight.
        guard activeReconnect?.continuation.meetingId != id, processingTails[id] == nil,
              !notesRetries.contains(id) else { return false }
        if let stagedDir = stagingRootProvider?().appendingPathComponent(id.uuidString),
           FileManager.default.fileExists(atPath: stagedDir.path) {
            do {
                try FileManager.default.removeItem(at: stagedDir)
            } catch {
                os_log(
                    "deleteMeeting failed to remove the staged recording (meetingId: %{public}@, error: %{public}@)",
                    log: Self.log, type: .error,
                    id.uuidString, String(describing: error)
                )
                return false
            }
        }
        if pendingReconnect?.meetingId == id { clearPendingReconnect() }
        if let stagingRoot = recorderStagingRoot {
            for entry in manifestStore.scan(stagingRoot: stagingRoot)
                where entry.manifest.continuation?.meetingId == id {
                do { try FileManager.default.removeItem(at: entry.dir) }
                catch { return false }
            }
        }
        do {
            try await store.delete(id: id)
        } catch {
            os_log(
                "deleteMeeting failed to delete the stored meeting (meetingId: %{public}@, error: %{public}@)",
                log: Self.log, type: .error,
                id.uuidString, String(describing: error)
            )
            return false
        }
        pendingSaves = pendingSaves.filter { _, pending in
            (pending.continuation?.meetingId ?? pending.event.meetingId) != id
        }
        for bridge in _editBridges { bridge.discardEdit(for: id) }
        os_log(
            "meeting deleted (meetingId: %{public}@)",
            log: Self.log, type: .info,
            id.uuidString
        )
        refreshOpenWindowIfNeeded()
        return true
    }

    // MARK: - Title repair (list shown, meeting selected)

    /// Re-derive the sidebar title from the stored note and refresh the open
    /// notes surfaces. The notes UI calls it for every meeting when the list
    /// is shown (`MeetingsContentController.refreshAllOnShow`) and for one
    /// meeting when it is selected (`sidebarDidSelectMeeting`); safe to call
    /// from any context.
    func repairLocalTitle(id: UUID) async {
        guard let store = meetingsStore else {
            os_log(
                "repairLocalTitle no-op (meetingsStore nil, meetingId: %{public}@)",
                log: Self.log, type: .info,
                id.uuidString
            )
            return
        }
        await backfillLocalTitle(id: id, store: store)
        refreshOpenWindowIfNeeded()
        _meetingsWindowController?.reloadMeeting(id: id)
    }

    /// Repair a meeting's stored title from its LOCAL note markdown's H1 — no
    /// network. Fixes notes synced before the extractor skipped the protocol
    /// marker. Idempotent: a no-op when the title already matches.
    private func backfillLocalTitle(id: UUID, store: MeetingsStore) async {
        guard let markdown = (try? await store.markdown(id: id)) ?? nil else { return }
        // The fixed "transcript only" text is not a note: its heading must not
        // replace the title, which for a file put in "Transcribe" is the
        // file's name (build 1859 lost that name as soon as the list was shown).
        // WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
        guard markdown != MeetingBYOKProcessor.transcriptOnlyMarkdown else { return }
        guard let extracted = Self.extractH1Title(from: markdown) else { return }
        let current = (try? await store.list())?.first(where: { $0.id == id })?.title
        if extracted != current {
            try? await store.updateTitle(id: id, title: extracted)
            refreshOpenWindowIfNeeded()
        }
    }

    private static func progressMeta(
        id: UUID,
        startedAt: Date,
        endedAt: Date,
        durationSeconds: Int,
        status: MeetingProgressStatus,
        title: String? = nil
    ) -> MeetingMetaWithLocalState {
        MeetingMetaWithLocalState(
            id: id,
            startedAt: startedAt,
            endedAt: endedAt,
            durationSeconds: durationSeconds,
            title: title,
            syncStatus: .new,
            serverVersion: 1,
            createdAt: endedAt,
            progressStatus: status,
            statusUpdatedAt: Date()
        )
    }

    static func insertingReconnectMarkers(
        _ markers: [TranscriptReconnectMarker],
        into transcript: [TranscriptSegment]
    ) -> [TranscriptSegment] {
        guard !markers.isEmpty else { return transcript }
        let synthetic = markers.map { marker in
            let seconds = max(0, Int(marker.gapSeconds.rounded()))
            let minutes = seconds / 60
            let remainder = seconds % 60
            let gap = minutes > 0 ? "\(minutes)m \(remainder)s" : "\(remainder)s"
            return TranscriptSegment(
                speaker: "Whytap",
                start: marker.afterAudioSeconds,
                end: marker.afterAudioSeconds,
                text: "Reconnected after \(gap)"
            )
        }
        return (transcript + synthetic).sorted {
            if $0.start == $1.start { return $0.end < $1.end }
            return $0.start < $1.start
        }
    }

    private func persistReconnectMarkersIfNeeded(
        _ markers: [TranscriptReconnectMarker],
        meetingId: UUID
    ) async throws {
        guard !markers.isEmpty, let meetingsStore,
              let transcript = try await meetingsStore.transcript(id: meetingId) else {
            return
        }
        try await meetingsStore.updateTranscript(
            id: meetingId,
            transcript: Self.insertingReconnectMarkers(markers, into: transcript)
        )
    }

    /// Pulls the first H1 heading out of `markdown` to use as the
    /// sidebar title. Tolerant of leading blank lines / BOM / extra
    /// whitespace; returns nil if no H1 sits at the top of the doc so
    /// the sidebar falls back to "Untitled". The prompt contract is
    /// that the markdown ALWAYS starts with `# <title>` — this helper
    /// just defends against weird LLM outputs without crashing.
    nonisolated static func extractH1Title(from markdown: String) -> String? {
        for rawLine in markdown.split(separator: "\n", maxSplits: 16, omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            // Skip a leading HTML-comment marker (the structured-protocol
            // `<!-- protocol:v1 -->` tag) so the H1 right below it is found.
            if line.hasPrefix("<!--") { continue }
            guard line.hasPrefix("# ") else { return nil }
            let title = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? nil : title
        }
        return nil
    }
}

// WHY: .project-docs/decisions/2026-12-26-agent-objects.md
extension MeetingsCoordinator {
    func agentNoteIsBusy(_ id: UUID) -> Bool {
        let views = [_meetingsWindowController?.contentController, _settingsMeetingsContentController].compactMap { $0 }
        return views.contains { $0.currentMeetingId == id && $0.isEditingNote }
            || _editBridges.contains { $0.hasPendingSave(for: id) }
    }

    func refreshAgentNote(_ id: UUID) {
        refreshOpenWindowIfNeeded()
        _meetingsWindowController?.reloadMeeting(id: id)
        _settingsMeetingsContentController?.reloadMeeting(id: id)
    }
}
