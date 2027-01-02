import AppKit
import AVFoundation
import Combine
import Foundation
import os.log
import WhytapCaseKit

/// How the drop streaming session failed to start. No chosen provider or a
/// missing BYOK key is the user's configuration — surfaced, never fatal.
/// Lives at file scope so the classification is unit-testable without
/// standing up the AppDelegate.
enum StreamingSessionSetupError: Error {
    case byokMisconfigured(FeatureRouteError)
}

/// Outcome of `AppDelegate.dropFlowRoute(phase:mode:hasStreamingSession:)`.
/// One enum case per code-path the AppKit hotkey hook may take so the
/// switch in the drop hotkey handlers stays a thin dispatcher and the routing rules
/// can be unit-tested in isolation.
enum DropFlowRoute: Equatable {
    case startStreamingSession
    case startRecording
    case stopStreamingSession
    case stopRecordingAndTranscribe
    /// A stop (hold-release or stop-tap) arrived while the streaming session
    /// is still being built (`phase == .transcribing`, no session yet). The
    /// stop is remembered and applied as soon as the session reaches
    /// `.recording`, so a start-then-immediately-stop goes through the normal
    /// finalize path instead of being dropped (which left the mic recording
    /// indefinitely). See Task 7(c).
    case recordPendingStop
    /// A Drop press landed while a prior turn is parked in the terminal
    /// `.deliveryFailed` state (total-offline). The failed take is abandoned
    /// (its retained retry audio discarded) and a FRESH recording starts — so
    /// `.deliveryFailed` is never a roach-motel: pressing Drop again always
    /// moves on instead of being a no-op. The manual Retry pill stays the way
    /// to RECOVER the prior take; this route is the way to DROP it. See Task 7.
    case discardFailedTakeAndStart
    case noop
}

/// Routing decision for an Escape-cancel during a hold-Space Drop recording.
/// Distinct from `DropFlowRoute` because cancel **discards** the in-flight
/// take — no transcript, no paste — rather than finalizing it.
enum DropCancelRoute: Equatable {
    /// A WS streaming session is in flight — tear it down (mirrors
    /// `cancelStreamingSessionIfNeeded`).
    case cancelStreamingSession
    /// A recorder-backed capture is in flight — drop its audio.
    case cancelRecording
    /// Nothing to discard (not in `.recording`).
    case noop
}

// No @main here: the library is entered from the thin executable in
// Sources/SidekeyApp via `SidekeyAppMain.run()` → `AppDelegate.main()`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var translationWindowController: TranslationWindowController?
    private var screenshotCoordinator: ScreenshotCoordinator?
    private var screenshotShortcut = ScreenshotShortcutGesture()
    private let recorder = AudioRecorder()
    /// Batch transcriber for the Drop recorder fallback, the resilient-delivery
    /// batch rung and Retry: the provider, model and key of the route the take
    /// started with (`DropTake`), read on every call. Without that key it is
    /// unavailable and the audio goes nowhere; it never falls back to another
    /// provider.
    /// WHY: .project-docs/decisions/2026-10-18-provider-batch-transcription.md
    private var dropBatchTranscriber: any BatchTranscribing { ProviderBatchTranscriber.forDrop() }
    /// The last batch attempt of the current take failed, and why when a
    /// provider said so. Applied when the take ends undelivered.
    private var dropBatchFailed = false
    private var pendingDropProviderFailure: ProviderFailure?
    private var pendingDropFailure: ModelFailure?
    /// Batch transcriber for the agent's voice path: the Agent voice route.
    private let agentBatchTranscriber: any BatchTranscribing = ProviderBatchTranscriber.forFeature(.agentVoice)
    /// In-flight streaming session for the Drop flow. Both `.fast` and
    /// `.smart` open one — they share the live realtime pipeline; `.smart`
    /// differs only after the stop, when the transcript runs through the
    /// cleanup LLM. Non-nil between hotkey-down (start) and the resolved
    /// session outcome; nil outside an active drop (or on a recorder
    /// fallback run). The second-tap `onHotkey` reads this to decide
    /// between stopping streaming vs the recorder.
    private var streamingSession: (any StreamingSessionRunning)?
    /// Set when the user has explicitly asked the in-flight stream to finish.
    /// A transport failure before this point is a setup failure, so the Drop
    /// UX can fall back to the recorder instead of blinking away. A failure
    /// after this point is a finalization failure and must not start a new
    /// recording behind the user's back.
    private var streamingStopRequested = false
    /// Last realtime snapshot for paths that can salvage a partial, such as a
    /// successful empty batch or missing audio. Reset at turn start.
    /// Length only is ever logged (privacy #3).
    private var lastDropPartial: String = ""
    private var liveEdit: DropEditLive?
    private let liveEditEscape = EscapeCloseEventMonitor()
    /// The live take for allowed dictation clients (`drop_live`).
    // WHY: .project-docs/decisions/2026-11-24-drop-live-for-dictation-clients.md
    private let dropLiveFeed = DropLiveFeed()
    /// The running take's id in `dropLiveFeed`; its session's partials carry it.
    private var dropLiveTake = ""
    /// True between the synchronous `phase = .transcribing` at the top of
    /// `startStreamingSession()` and the moment the session is assigned (or
    /// setup fails). Distinguishes the streaming-setup window from the
    /// post-stop / batch transcribing states, so a stop arriving during setup
    /// can be remembered (`streamingPendingStop`) instead of dropped. See
    /// Task 7(c).
    private var streamingSetupInProgress = false
    /// Set when a stop (hold-release or stop-tap) arrived during streaming
    /// setup. Consumed the instant the session reaches `.recording`, routing
    /// through the normal `stopStreamingSession()` finalize path so a
    /// start-then-immediately-stop never leaves the mic recording forever.
    private var streamingPendingStop = false
    /// Covers setup, recorder fallback, batch recovery and every form of Retry.
    private var streamingSetupGeneration: UInt64 { DropTake.shared.generation }
    /// Drop "stop automatically": true from the press that starts such a take
    /// until the next take begins. The take has no second press to wait for:
    /// `dropAutoStopRule` ends it.
    /// WHY: .project-docs/decisions/2026-11-11-drop-auto-stop.md
    private var dropAutoStopTakeActive = false
    /// Set only across the dispatcher call that starts an auto-stop take, so
    /// `startDropTurnTelemetry` decides the mode for every take synchronously.
    private var dropAutoStopStartPending = false
    private let dropAutoStopWatch = DropAutoStopWatch()
    private var dropAutoStopTask: Task<Void, Never>?
    private let autoPasteEngine = AutoPasteEngine(isRealtimeDrop: {
        DropTake.shared.route.map { $0.account != .thisMac } ?? false
    })
    private var hotkey: HotkeyShortcutMonitor?
    private var helpHotkey: CarbonHotkeyMonitor?
    /// Independent monitors for the user's tool bindings, regardless of layout.
    private var toolHotkeys: [HotkeyShortcutMonitor] = []
    private var openEdgeHotkey: AnyCancellable?
    /// Manual Meeting-record toggle (default ⌥M) — tap starts a recording
    /// bypassing the detector nudge, tap again stops it.
    private var meetingRecordHotkey: HotkeyShortcutMonitor?
    private var hotkeyPreferenceCancellables: Set<AnyCancellable> = []
    /// Monotonic token for `AppState.programmaticHoverPanelRequest` so two
    /// consecutive ⌥N presses opening the same inline panel are distinct
    /// `@Published` events the island's `onChange` can both observe.
    private var hoverPanelRequestToken = 0
    /// A `whytap://` link that arrived before launch finished (cold start).
    private var pendingLinkRequest: WhytapLinkRequest?
    private var acceptsLinkRequests = false
    /// One link confirmation at a time; links arriving meanwhile are dropped.
    private var isConfirmingLinkChange = false
    private var panel: FloatingDotPanel?
    private var keybindingsHintPanel: KeybindingsHintPanel?
    /// Round 3: separate overlay panel above orb+helper hosting the
    /// rounded-rect frame + 3-row actions cluster. Lifecycle tied to
    /// `panel` — created lazily once the orb panel exists so the
    /// overlay can read its frame.
    private var postProcessor: PostProcessor?
    private let dropEdit = DropEditSession()
    private var agentController: AgentController?
    /// Retained alongside `agentController`; handles the R-Option Google
    /// gesture (text tap / hold voice). Created in `startAgentIfEnabled`.
    private var googleSearchController: GoogleSearchController?
    private var historyStore: SQLiteHistoryStore?
    private var chatStackStore: ChatStackStore?
    private var dropHistoryRecorder: DropHistoryRecorder?
    /// Kept on the delegate so multiple "Settings…" and "Memory…"
    /// opens reuse the same tabbed window and the user's in-flight
    /// memory edits survive a brief window close.
    private var settingsWindowController: SettingsWindowController?
    private var quitConfirmationController: SidekeyQuitConfirmationController?
    /// Monotonic guard for background Drop Mode saves fired from the
    /// Dynamic Island. If the user toggles Smart/Fast repeatedly, only
    /// the newest save is allowed to re-hydrate the local cache.
    private var islandDropModeSaveGeneration = 0
    private var workspaceNotificationObservers: [NSObjectProtocol] = []
    private var powerStateCoordinator: PowerStateCoordinator?
    /// Stage 1a skeleton: feature-flag gated wiring shell for Meeting
    /// Notes. Held strongly so the `weak` ref in `AppState` survives.
    private var meetingsCoordinator: MeetingsCoordinator?
    /// Stage 3: pill controller + panel + buffer. Held strongly so the
    /// NSPanel does not deallocate while the coordinator's draining
    /// task still expects it on the next detector trigger.
    private var meetingPillController: MeetingPillController?
    private var meetingPillPanel: MeetingPillPanel?
    private var meetingFileImportController: MeetingFileImportController?
    private var meetingFileDropZone: MeetingFileDropZone?
    private var meetingPrerecordBuffer: PrerecordBuffer?
    /// Stage 7: local cache for transcribed meetings. Held strongly so
    /// the actor's SQLite handle survives the lifetime of the app.
    private var meetingsStore: MeetingsStore?
    /// Background task that drains the coordinator's event stream. Held
    /// so it cancels cleanly on teardown.
    private var meetingsEventConsumer: Task<Void, Never>?

    /// Case broker socket for the bundled `whytap` helper; running app only.
    private var caseBrokerServer: CaseBrokerServer?
    private var appControlController: AppControlController?
    private(set) var harnessAccessStore: HarnessAccessStore?
    /// Case Approve prompts in the island (Y / N / A keys) and their panel.
    private var caseApprovalController: CaseApprovalController?
    private var caseApprovalPanel: CaseApprovalPanel?
    private var layoutSwitchPanel: SwitchExceptionPanel?
    /// Adaptive Dictation's chip beside Edge.
    private var adaptivePanel: AdaptiveDictationPanel?
    private var adaptiveIslandCancellable: AnyCancellable?
    private var caseApprovalCancellable: AnyCancellable?
    private var caseCardCancellable: AnyCancellable?

    /// Volume ducking: smoothly lowers the system output volume while the user
    /// records voice (Drop / agent-voice) and restores it after — only if WE
    /// lowered it. Held strongly for the app lifetime; driven from `$phase` /
    /// `$agentPhase` via `volumeDuckCancellables`. Toggle-gated live through
    /// `VolumeDuckConfig` (no relaunch). Volume is moved via CoreAudio's device
    /// scalar (the same slider the user moves) — no audio capture, no TCC grant.
    private var volumeDuckController: VolumeDuckController?
    private var volumeFader: VolumeFader?
    private var systemOutputVolume: SystemOutputVolume?
    private var volumeDuckCancellables: Set<AnyCancellable> = []

    /// DEBUG-only: preview the update UX (download spinner → "Updated" pill)
    /// end-to-end without a real Sparkle download. Never passed in production.
    private static let demoUpdateArgument = "--demo-update"

    /// Combine subscriptions owned by the delegate. Currently holds the
    /// sink that observes `DisplayPreferences.hideHelpers` so the
    /// `KeybindingsHintPanel` opens / closes in real time as the user
    /// flips the "Hide Helpers" preference.
    private var cancellables: Set<AnyCancellable> = []

    // MARK: - History
    private var historyInteraction: HistoryInteractionState?
    private var historyStripFeed: HistoryStripFeed?
    private var copiedToastController: CopiedToastController?
    private var copiedToastPanel: CopiedToastPanel?
    private var clipboardWatcher: ClipboardWatcher?
    private var assetsDirectory: URL?
    private var permissionRepairWindowController: PermissionRepairWindowController?
    private var onboardingWindowController: OnboardingJourneyWindowController?
    private var didCompleteReadyStartup = false
    private var runtimeAccessibilityGranted = false
    private var runtimePermissionsObserver: NSObjectProtocol?
    private var openHotkeySettingsObserver: NSObjectProtocol?
    private var permissionCaptureEndObserver: AnyCancellable?
    private var permissionRecoveryTimer: Timer?
    /// Hourly end of the shelved Drop learning calibration journal.
    private var shelvedDropLearningTimer: Timer?
    private var permissionRecoverySession: UUID?
    private var permissionRecoveryBudget = DropHotkeyRecoveryPollBudget()
    private var dropRegistrationFailure: DropHotkeyStatus?
    private var dropMonitorGeneration = UUID()
    private var permissionMonitorRebuildPending = false

    /// Sparkle update flow (ROO-186). Owns `SPUUpdater` + `IslandUpdateUserDriver`
    /// via `UpdateController`, which translates driver stage emits into
    /// `AppState.updateAvailable` for the Dynamic Island pill.
    /// Held strongly here because `SPUUpdater` weakly references its delegate,
    /// so the UpdateController must outlive every scheduled check —
    /// i.e. the whole app lifetime.
    ///
    /// Stored `let` (not `lazy var`) so initialisation happens at
    /// `AppDelegate.init` time and does not depend on a hostage call from
    /// `applicationDidFinishLaunching` to fire the lazy. `AppState.shared`
    /// is a dependency-free singleton (`private init() {}`), so reading it
    /// during `AppDelegate.init` is safe.
    private let updateController: UpdateController = {
        let controller = UpdateController(
            appState: AppState.shared,
            updatesEnabled: BuildConfig.allowsPackagedUpdates
        )
        AppState.shared.updateController = controller
        return controller
    }()

    /// Dynamic Island idle-hide engine. Installed once, after the panel is
    /// shown, by `installIslandIdleControllerIfNeeded()`. Nil until then so it
    /// is never created before the panel is available.
    private var islandIdleController: IslandIdleController?

    /// User's on/off switch for idle auto-hide (Settings → Other). The
    /// controller reads it live through its `isEnabled` closure; Settings writes
    /// it and posts `didChangeNotification`, which we observe to poke the
    /// controller. One instance so reads/writes share the same store.
    private let islandIdlePreferences = IslandIdlePreferences()

    /// Combine subscriptions for the idle controller bridges (blocker mirror +
    /// visibility mirror). Held separately so a re-install is a clean rewire.
    private var islandIdleCancellables: Set<AnyCancellable> = []
    private var capabilityFlagsObservation: AnyCancellable?

    /// Subsystem-scoped logger. We never log raw transcript text, only
    /// metadata (counts, latency, status) so user content never enters
    /// the system console.
    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "pipeline")

    /// Hotkey-scoped logger for `registerHotkey` failures. The hot-key path
    /// itself (Carbon `RegisterEventHotKey`) also emits to this subsystem /
    /// category from `CarbonHotkeyMonitor`.
    private static let hotkeyLog = OSLog(subsystem: "com.rootwise.sidekey", category: "hotkey")


    /// Lifecycle-scoped logger for activation-policy diagnostics and other
    /// boot-time invariants. Visible to users via `Console.app` filtered by
    /// subsystem `com.rootwise.sidekey` + category `lifecycle` so we can
    /// debug Dock-icon retention reports from teammates remotely.
    private static let lifecycleLog = OSLog(subsystem: "com.rootwise.sidekey", category: "lifecycle")

    static func main() {
        setlinebuf(stdout)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // First attempt — pre-`run()`. Defence-in-depth: the canonical place
        // is `applicationWillFinishLaunching(_:)` below, but we also set it
        // here so a delegate-method failure still leaves us with a best-effort
        // accessory policy.
        let mainAccepted = app.setActivationPolicy(.accessory)
        os_log(
            "lifecycle_activation_policy stage=main accepted=%{public}@ policy=%d",
            log: Self.lifecycleLog, type: .info,
            mainAccepted ? "true" : "false",
            app.activationPolicy().rawValue
        )
        app.run()
    }

    /// Canonical AppKit hook for hiding a menu-bar app from the Dock. Runs
    /// AFTER LaunchServices registration but BEFORE AppKit shows the Dock
    /// icon, which is the documented insertion point that consistently
    /// wins over the bundle's default `.regular` policy on first launch.
    /// We saw Dock-icon retention on teammates' fresh installs because the
    /// `static func main()` call alone was racing AppKit's Dock paint on
    /// some macOS versions (Tahoe 26 included).
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before anything is granted in this process: 27.3 grants made later need a restart.
        PermissionsHelper.recordLaunchGrants()
        let accepted = NSApp.setActivationPolicy(.accessory)
        os_log(
            "lifecycle_activation_policy stage=will_finish accepted=%{public}@ policy=%d",
            log: Self.lifecycleLog, type: .info,
            accepted ? "true" : "false",
            NSApp.activationPolicy().rawValue
        )
        // Before launch finishes, so a link that launched the app is delivered.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ModelRecoveryCenter.shared.settings = { [weak self] feature in
            self?.openSettingsWindow(tab: feature == .agent ? .agentMode : .apiAndModels, feature: feature)
        }
        AppState.shared.$phase.removeDuplicates().sink { phase in
            ModelRecoveryCenter.shared.pause(phase != .idle && phase != .deliveryFailed)
        }.store(in: &cancellables)
        // Runs after this method returns, once the island and its actions exist.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.acceptsLinkRequests = true
            if let request = self.pendingLinkRequest {
                self.pendingLinkRequest = nil
                self.handle(request)
            }
        }
        // The offer is accepted only while the input language is still
        // Auto: a card clicked later from history never replaces a choice.
        LocalNotificationHub.shared.setInputLanguage = { code in
            guard PrivacyPreferences.shared.selectedLanguage == nil,
                  let language = AppLanguage.all.first(where: { $0.code == code }) else { return }
            PrivacyPreferences.shared.selectedLanguage = language
        }
        LocalNotificationHub.shared.openDropHistory = { [weak self] id in
            guard let self else { return }
            self.registerIslandHotkeyActivity()
            self.hoverPanelRequestToken += 1
            AppState.shared.programmaticHoverExpansion = true
            AppState.shared.programmaticHoverPanelRequest = HoverPanelRequest(
                panel: .history, token: self.hoverPanelRequestToken, dropHistoryID: id
            )
        }
        LocalNotificationHub.shared.openMeeting = { [weak self] id in
            guard let self else { return }
            self.openSettingsWindow(tab: .notes)
            self.ensureSettingsWindowController().selectNoteMeeting(id: id)
        }
        NotifyScriptSupervisor.shared.start()
        // WHY: .project-docs/decisions/2026-11-23-drop-learning-shelved.md
        ShelvedDropLearningData().expireCalibration()
        shelvedDropLearningTimer = Timer.scheduledTimer(withTimeInterval: 3_600, repeats: true) { _ in
            ShelvedDropLearningData().expireCalibration()
        }
        // Final-rubber-stamp diagnostic + last-resort retry. If we reach
        // `applicationDidFinishLaunching` with a non-`.accessory` policy
        // both earlier attempts lost the race to AppKit's Dock paint, so
        // try once more and surface the outcome.
        os_log(
            "lifecycle_activation_policy stage=did_finish_enter policy=%d",
            log: Self.lifecycleLog, type: .info,
            NSApp.activationPolicy().rawValue
        )
        if NSApp.activationPolicy() != .accessory {
            let accepted = NSApp.setActivationPolicy(.accessory)
            os_log(
                "lifecycle_activation_policy stage=did_finish_retry accepted=%{public}@ policy=%d",
                log: Self.lifecycleLog, type: .info,
                accepted ? "true" : "false",
                NSApp.activationPolicy().rawValue
            )
        }

        // Move legacy plaintext `.token` files into the keychain before the
        // first credential read (CAN-001). Idempotent, cheap.
        CredentialMigration().run()

        // Carry the old Models-tab provider and model choices into per-feature
        // routes, once. After the key migration so the keys are in the
        // keychain; synchronous, reads only, no network.
        AIRoutingMigration.live().run()

        // Free the retired on-device models' disk space once
        // (Application Support/Sidekey/Local*Models, up to a few GB); off the
        // main thread so launch never waits on the removal.
        // WHY: .project-docs/decisions/2026-10-18-legacy-model-cleanup.md
        DispatchQueue.global(qos: .utility).async {
            LegacyLocalModelCleanup().run()
            RetiredMeetingCaptureCleanup.run()
        }

        // Restore standard text-editing shortcuts (⌘V/⌘C/⌘X/⌘A) for the app's
        // text fields. Accessory apps have no menu bar, so without this the
        // Settings → Keys & models API-key field (and any other field) can't paste.
        AppMainMenu.installIfNeeded()

        // Load the model on this Mac now if a feature runs on it, so the
        // first take does not wait for Core ML.
        // WHY: .project-docs/decisions/2026-11-28-on-device-model-preparation.md
        OnDeviceSpeechWarmup.shared.start()

        // Avoid a cold PDF decode in the Dynamic Island's first drop-recording
        // ticker for each transcription provider mark.
        ProviderBrandIconAsset.prewarmTranscriptionProviderAssets()

        self.postProcessor = PostProcessor()
        // Local history persistence. Failure to open the file just disables
        // history; the app must keep working without it.
        do {
                let store = try SQLiteHistoryStore.shared()
                self.historyStore = store
                self.dropHistoryRecorder = DropHistoryRecorder(store: store)
            // Same on-disk DB as the History menu — chat stack writes land
            // in `agent_entries` so `latestAgentEntries(limit:)` (read by
            // the History window) keeps surfacing new turns post-migration.
                self.chatStackStore = ChatStackStore(store: store)

            // History uses the same store for its feed and clipboard image sidecars.
                let assets = try HistoryStoreLocation.prepareAssetsDirectory()
                self.assetsDirectory = assets
            // Clipboard history belongs to the local workspace and survives
            // restarts. The watcher retains the newest 50 entries and removes
            // evicted image sidecars; starting it must not erase saved copies.
            // WHY: .project-docs/decisions/2026-10-18-clipboard-retention.md
                let watcher = ClipboardWatcher(
                    store: store,
                    assetsDirectory: assets
                )
                watcher.start()
                self.clipboardWatcher = watcher
                os_log(
                    "history_strip_init store=ok assets=%{public}@ watcher=started",
                    log: Self.log,
                    type: .info,
                    assets.path
                )
            // Once per database file, VACUUM away what deletes made before
            // secure_delete left in free pages. Off the main thread; keeps
            // every row; a skipped or failed pass retries on the next launch.
            // WHY: .project-docs/decisions/2026-10-22-history-free-page-scrub.md
                let scrubLog = Self.log
                store.scrubFreePagesInBackground { result in
                    switch result {
                    case .success(let outcome):
                        os_log(
                            "history_free_page_scrub %{public}@",
                            log: scrubLog, type: .info,
                            outcome.logDescription
                        )
                    case .failure(let error):
                        // SQLite's error text ("database or disk is full"),
                        // never row content.
                        os_log(
                            "history_free_page_scrub failed: %{public}@",
                            log: scrubLog, type: .error,
                            String(describing: error)
                        )
                    }
                }

                self.historyInteraction = HistoryInteractionState()
                let feed = HistoryStripFeed(store: store)
                self.historyStripFeed = feed

            // Shared "Copied" toast for History rows in the island and Toolbox.
                let toast = CopiedToastController()
                self.copiedToastController = toast
        } catch {
            os_log(
                "history store unavailable: %{public}@",
                log: Self.log, type: .error,
                String(describing: type(of: error))
            )
        }

        printBanner()
        reportPermissions()

        // `updateController` is a stored `let` — initialised at
        // `AppDelegate.init` time, BEFORE this method runs. By the time we
        // reach `applicationDidFinishLaunching`, Sparkle's scheduled
        // gentle-reminder checks are already configured, the updater is
        // started, and `AppState.updateController` is wired for Stage 2's
        // pill UI. The explicit read below is kept as defensive
        // documentation — its removal would not change behaviour, but its
        // presence makes the init-order contract obvious to readers.
        _ = updateController

        installMeetingsCoordinator()
        installVolumeDuck()
        installCaseBroker()
        installDisplayPreferenceObserver()
        installWorkspacePowerObservers()

        startReady()
        ArtifactBackupEngine.shared.register(meetings: meetingsStore, usage: AIUsageStore.shared)
        BackupViewModel.shared.start()
        SettingsSyncService.shared.start()

        // The first launch on a Mac opens the onboarding instead of Settings ->
        // Permissions; a Mac that ran Whytap before never sees it.
        // WHY: .project-docs/decisions/2026-11-21-first-launch-onboarding.md
        let opensOnboarding = OnboardingLaunch.consume(in: .standard)
        if opensOnboarding {
            presentOnboarding()
        } else {
            PendingOnboardingSpeech.resumeAfterFinish(in: .standard)
        }
        // After an update: what changed for the person, once per version.
        // WHY: .project-docs/decisions/2026-11-24-whats-new-window.md
        WhatsNewPresenter.shared.openSettings = { [weak self] tab in
            self?.openSettingsWindow(tab: tab)
        }
        WhatsNewPresenter.shared.presentAfterLaunch(isFirstLaunch: opensOnboarding, defaults: .standard)
        // Shot's recognizer after the speech model: dictation matters more.
        // WHY: .project-docs/decisions/2026-11-28-on-device-model-preparation.md
        LaunchModelPreparation.start(speech: OnDeviceSpeechWarmup.shared.launchPreparation) {
            await ScreenshotTextDetector.warmUp().value
            await OnDeviceSpeechModelController.upgradeAfterLaunch()
        }
    }

    /// Both windows can be open at once. Minimizing a window or switching
    /// apps leaves it open, so isVisible cannot determine Dock membership.
    struct AppSwitcherWindows {
        var onboarding = false
        var settings = false

        var activationPolicy: NSApplication.ActivationPolicy {
            onboarding || settings ? .regular : .accessory
        }
    }

    private var appSwitcherWindows = AppSwitcherWindows() {
        didSet {
            guard appSwitcherWindows.activationPolicy != oldValue.activationPolicy else { return }
            if appSwitcherWindows.activationPolicy == .regular {
                NSApp.setActivationPolicy(.regular)
            } else {
                // Let AppKit finish the close and Settings hand back focus.
                DispatchQueue.main.async { [weak self] in
                    guard self?.appSwitcherWindows.activationPolicy == .accessory else { return }
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }

    private func presentOnboarding() {
        if let existing = onboardingWindowController {
            existing.show()
            return
        }
        let model = OnboardingJourneyModel(resumeDefaults: .standard)
        model.openSettings = { [weak self] tab, feature in
            self?.openSettingsWindow(tab: tab, feature: feature)
        }
        let controller = OnboardingJourneyWindowController(model: model, inAppSwitcher: { [weak self] shown in
            self?.appSwitcherWindows.onboarding = shown
        }) { [weak self] in
            // A quit (System Settings' Quit & Reopen after a privacy switch)
            // is not the end of the onboarding: the relaunch continues it.
            // WHY: .project-docs/decisions/2026-11-23-keyboard-control-protection-override.md
            if self?.isTerminating != true { OnboardingLaunch.finish(in: .standard) }
            // Released after AppKit finishes closing the window.
            DispatchQueue.main.async { self?.onboardingWindowController = nil }
        }
        onboardingWindowController = controller
        controller.show()
    }

    /// The onboarding on screen, if any: Drop's setup problems are shown in it
    /// instead of opening a second window over it.
    private var visibleOnboarding: OnboardingJourneyWindowController? {
        onboardingWindowController.flatMap { $0.isVisible ? $0 : nil }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // A key Settings sheet can itself be an NSPanel. Leave ordinary
        // activation to AppKit while Settings is open.
        if !appSwitcherWindows.settings {
            visibleOnboarding?.bringForwardOnActivation(keyWindow: NSApp.keyWindow)
        }
        refreshRuntimePermissions()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if appSwitcherWindows.settings, let settingsWindowController {
            if sender.isHidden { sender.unhide(nil) }
            if !sender.isActive { sender.activate() }
            settingsWindowController.bringForward()
            return false
        }
        showRuntimeSurfaceAfterReopen()
        visibleOnboarding?.bringForward()
        return true
    }

    private func showRuntimeSurfaceAfterReopen() {
        refreshRuntimePermissions()
        IslandPanel.shared.show()
        IslandNotificationPanel.shared.show()
        registerIslandHotkeyActivity()
    }

    /// Set once the app agreed to quit, before AppKit takes its windows down.
    private(set) var isTerminating = false
    private var finishingMeetingForQuit = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if finishingMeetingForQuit { return .terminateLater }
        if let meetingsCoordinator, meetingsCoordinator.needsSaveBeforeQuit {
            finishingMeetingForQuit = true
            Task {
                let ready = await meetingsCoordinator.finishRecordingForQuit()
                finishingMeetingForQuit = false
                isTerminating = ready
                sender.reply(toApplicationShouldTerminate: ready)
                if !ready {
                    let alert = NSAlert()
                    alert.messageText = "Whytap Couldn’t Save the Meeting"
                    alert.informativeText = "Whytap is still open. Check your meeting edits and available disk space, then try quitting again."
                    ConfirmationPanel(alert, symbol: "waveform").run()
                }
            }
            return .terminateLater
        }
        isTerminating = true
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        isTerminating = true
        retireLiveEdit()
        dropEdit.reset()
        // A Drop paste may still be waiting for its target to read the
        // dictation: give the user's clipboard back before quitting.
        autoPasteEngine.flushPendingRestore()
        screenshotCoordinator?.cancel(restoreFocus: false)
        translationWindowController?.cancel()
        BackupViewModel.shared.stop()
        SettingsSyncService.shared.stop()
        // Give the display its own transfer table back; Extra never changes the backlight.
        ScreenBrightnessController.shared.shutdown()
        BrightnessKeys.shared.stop()
        LayoutSwitchController.shared.stop()
        NotifyScriptSupervisor.shared.stop()
        stopPermissionRecoveryPolling()
        permissionCaptureEndObserver?.cancel()
        permissionCaptureEndObserver = nil
        if let runtimePermissionsObserver { NotificationCenter.default.removeObserver(runtimePermissionsObserver) }
        if let openHotkeySettingsObserver { NotificationCenter.default.removeObserver(openHotkeySettingsObserver) }
        removeWorkspacePowerObservers()
        recorder.cancel()
        // Cancel any in-flight streaming session so the WS task doesn't
        // hang the process tear-down. Both Drop modes stream, so this
        // fires whenever a drop is mid-flight; no-op when no session is
        // open (idle, or a recorder-fallback run).
        cancelStreamingSessionIfNeeded()
        hotkey?.stop()
        agentController?.stop()
        clipboardWatcher?.stop()
        // Waiting Approve prompts are denied (and the key tap removed) before the socket closes.
        caseApprovalController?.cancelAll()
        caseBrokerServer?.stop()
        caseBrokerServer = nil
        AdaptiveDictation.shared.stop()
        IslandPanel.shared.hide()
        IslandNotificationPanel.shared.hide()
        meetingsEventConsumer?.cancel()
        meetingsEventConsumer = nil
        historyStore?.waitForPendingDropWrites()
    }

    // MARK: - Permission repair

    private func observeRuntimePermissionsIfNeeded() {
        guard runtimePermissionsObserver == nil else { return }
        runtimePermissionsObserver = NotificationCenter.default.addObserver(
            forName: .sidekeyRuntimePermissionsRefresh, object: nil, queue: .main
        ) { [weak self] note in
            let retry = note.userInfo?["retry"] as? Bool ?? false
            let resumePolling = note.userInfo?["resumePolling"] as? Bool ?? true
            Task { @MainActor [weak self] in
                self?.refreshRuntimePermissions(forceRebuild: retry, resumePolling: resumePolling)
            }
        }
        openHotkeySettingsObserver = NotificationCenter.default.addObserver(
            forName: .sidekeyOpenHotkeySettings, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.ensureSettingsWindowController().show(tab: .hotkeys) }
        }
        permissionCaptureEndObserver = Self.observeDropCaptureEnd(
            AppState.shared.$phase.eraseToAnyPublisher(),
            captureIsActive: { [weak self] in
                AppState.shared.phase == .recording || self?.streamingSetupInProgress == true
            },
            hasPendingRebuild: { [weak self] in self?.permissionMonitorRebuildPending == true },
            onCaptureEnded: { [weak self] in
                // A long take may outlive the bounded repair poll. Service its
                // deferred rebuild directly, without restarting that poll.
                self?.refreshRuntimePermissions(resumePolling: false)
            }
        )
    }

    /// Published sends in willSet; queue delivery reads the completed phase
    /// assignment and also rejects stale queued transitions of a new take.
    /// Kept injectable so the long-capture/expired-poll path needs no real input.
    static func observeDropCaptureEnd(
        _ phases: AnyPublisher<AppPhase, Never>,
        captureIsActive: @escaping () -> Bool,
        hasPendingRebuild: @escaping () -> Bool,
        onCaptureEnded: @escaping () -> Void
    ) -> AnyCancellable {
        phases.dropFirst().receive(on: DispatchQueue.main).sink { _ in
            guard hasPendingRebuild(), !captureIsActive() else { return }
            onCaptureEnded()
        }
    }

    /// Never requests a grant. Reconciles actual installation as well as AX,
    /// including a tap that failed while AX itself remained granted.
    private func refreshRuntimePermissions(forceRebuild: Bool = false, resumePolling: Bool = true) {
        guard didCompleteReadyStartup else { return }
        let snapshot = PermissionsHelper.snapshot()
        let accessibilityChanged = snapshot.accessibilityGranted != runtimeAccessibilityGranted
        runtimeAccessibilityGranted = snapshot.accessibilityGranted
        let captureActive = AppState.shared.phase == .recording || streamingSetupInProgress
        switch DropHotkeyRecovery.reconcileDecision(
            installed: hotkey != nil,
            accessibilityChanged: accessibilityChanged,
            forceRebuild: forceRebuild,
            rebuildPending: permissionMonitorRebuildPending,
            captureActive: captureActive
        ) {
        case .deferRebuild:
            // Keep the current stop/release hook until the active take ends.
            permissionMonitorRebuildPending = true
        case .rebuild:
            permissionMonitorRebuildPending = false
            teardownHotkeyMonitorsForRebuild()
            registerHotkey()
            agentController?.start(googleCallbacks: makeGoogleCallbacks())
        case .install:
            registerHotkey()
        case .none:
            break
        }
        publishDropHotkeyStatus(snapshot: snapshot)
        if AppState.shared.dropHotkeyStatus == .ready && !permissionMonitorRebuildPending {
            stopPermissionRecoveryPolling()
        } else if resumePolling {
            startPermissionRecoveryPollingIfNeeded()
        }
    }

    private func publishDropHotkeyStatus(snapshot: PermissionsHelper.Snapshot? = nil) {
        let status = DropHotkeyRecovery.status(
            snapshot: snapshot ?? PermissionsHelper.snapshot(),
            installed: hotkey != nil,
            failure: dropRegistrationFailure
        )
        if AppState.shared.dropHotkeyStatus != status { AppState.shared.dropHotkeyStatus = status }
        AppState.shared.hotkeyRegistrationFailed = dropRegistrationFailure != nil
    }

    private func startPermissionRecoveryPollingIfNeeded() {
        guard permissionRecoveryTimer == nil else { return }
        permissionRecoveryBudget = DropHotkeyRecoveryPollBudget()
        let session = UUID()
        permissionRecoverySession = session
        permissionRecoveryTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.permissionRecoverySession == session else { return }
                guard self.permissionRecoveryBudget.consume() else {
                    self.stopPermissionRecoveryPolling()
                    return
                }
                self.refreshRuntimePermissions(resumePolling: false)
            }
        }
    }

    private func stopPermissionRecoveryPolling() {
        permissionRecoveryTimer?.invalidate()
        permissionRecoveryTimer = nil
        permissionRecoverySession = nil
    }

    /// Only a user invocation shows this window. A background loss or transient
    /// tap failure updates status and retries quietly instead of interrupting.
    private func explainMissingDropPermission() {
        publishDropHotkeyStatus()
        startPermissionRecoveryPollingIfNeeded()
        if let onboarding = visibleOnboarding {
            onboarding.model.showPermissions()
            onboarding.show()
            return
        }
        presentPermissionRepair { [weak self] in self?.refreshRuntimePermissions(forceRebuild: true) }
    }

    private func presentPermissionRepair(onComplete: @escaping () -> Void) {
        if permissionRepairWindowController == nil {
            permissionRepairWindowController = PermissionRepairWindowController(onComplete: { [weak self] in
                self?.permissionRepairWindowController?.close()
                self?.permissionRepairWindowController = nil
                onComplete()
            })
        }
        permissionRepairWindowController?.show()
    }

    private func startReady() {
        didCompleteReadyStartup = true
        runtimeAccessibilityGranted = PermissionsHelper.accessibilityGranted(prompt: false)
        prepareCopiedToastIfNeeded()
        // The island and Settings are available immediately. Permissions and
        // provider configuration gate the corresponding action, never launch.
        IslandPanel.shared.actions = makeIslandActions()
        IslandPanel.shared.historyFocus = { [weak self] in self?.historyInteraction?.target?.returnedField }
        configureSettingsDeps(from: IslandPanel.shared.actions)
        IslandPanel.shared.show()
        IslandNotificationPanel.shared.show()
        installIslandIdleControllerIfNeeded()
        // Post-relaunch "Updated" indicator (variant A): if the previous
        // session installed an update and this is the new binary, surface a
        // transient "Updated vX.Y" pill in the island. No-op on a normal launch.
        // Runs after the panel is on screen + the idle controller is installed
        // so the indicator both renders and holds the island awake.
        updateController.showJustInstalledIndicatorIfNeeded()
        #if DEBUG
        // DEBUG-only preview: `--demo-update` drives the real update views
        // (download spinner → "Updated" pill) without a Sparkle download.
        // Gated strictly on the launch argument — no production launch passes
        // it, and this whole branch is compiled out of release builds.
        if ProcessInfo.processInfo.arguments.contains(Self.demoUpdateArgument) {
            updateController.runDemoUpdatePreview()
        }
        #endif
        observeHotkeyPreferences()
        observeRuntimePermissionsIfNeeded()
        registerHotkey()
        if AppState.shared.dropHotkeyStatus != .ready { startPermissionRecoveryPollingIfNeeded() }
        // Reactive reconcile: re-evaluate arm/disarm + meetings start/stop
        // whenever any capability flag flips (posted by UserPreferencesCache E1).
        // startReady runs again on each full wake. Keep one app-lifetime observer.
        if capabilityFlagsObservation == nil {
            capabilityFlagsObservation = NotificationCenter.default.publisher(for: .sidekeyCapabilityFlagsChanged)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.reconcileCapabilities() }
        }
        startAgentIfEnabled()
        // Invoke the Meeting Notes coordinator's gated `start()`.
        // `MeetingsConfig` defaults to on for rollout, while an explicit
        // stored `false` remains a logged kill-switch no-op.
        Task { @MainActor in
            AppState.shared.meetingsCoordinator?.start()
            // Recovery is idempotent: a recording finalized while the app was
            // quitting is processed on the next launch.
            AppState.shared.meetingsCoordinator?.resumePendingProcessingOnLaunch()
        }
        print("Ready. Press \(HotkeyPreferences.shared.dropVoiceShortcut.title) to start/stop recording.")
    }

    /// Thread the island's action closures into the Settings shell (Toolbox
    /// deps + Other-tab capability toggles).
    private func configureSettingsDeps(from actions: IslandActions) {
        ensureSettingsWindowController().configure(toolboxDeps: ToolboxDeps(
            toggleDropMode: { actions.toggleDropMode(.settings) },
            currentDropMode: actions.currentDropMode,
            historyCards: actions.historyCards,
            copyHistoryCards: actions.copyHistoryCards,
            toggleMeetingRecord: actions.toggleMeetingRecord,
            openScreenshot: actions.openScreenshot,
            openHoverPanel: { [weak self] panel in self?.show(.hoverPanel(panel)) },
            quitApplication: actions.quitApplication,
            translationController: { [weak self] in self?.ensureTranslationController() },
            endToolSessions: { [weak self] in _ = self?.translationWindowController?.endEmbedding() },
            vocabulary: actions.vocabulary,
            currentLanguage: actions.currentLanguage,
            currentTargetLanguage: actions.currentTargetLanguage,
            setLanguage: actions.setLanguage,
            setTargetLanguage: actions.setTargetLanguage
        ))
        ensureSettingsWindowController().configureOtherDeps(
            onAgentToggle: { isOn in
                UserPreferencesCache.shared.setAgentEnabled(isOn)
            },
            onMeetingsToggle: { isOn in
                UserPreferencesCache.shared.setMeetingsEnabled(isOn)
            },
            onGoogleToggle: { isOn in
                UserPreferencesCache.shared.setGoogleEnabled(isOn)
            }
        )
    }

    // MARK: - Sleep / wake lifecycle

    /// Subscribes to workspace power notifications and wires them through
    /// `PowerStateCoordinator`. We listen to both `didWakeNotification`
    /// (system sleep) and `screensDidWakeNotification` (display sleep)
    /// because some macOS sleep modes fire only one of them — and either
    /// can leave Carbon `RegisterEventHotKey` registrations and
    /// `NSEvent.addGlobalMonitorForEvents` handles in a broken state
    /// where Sidekey appears frozen for ~30s until the kernel re-routes
    /// events on its own.
    ///
    /// `willSleep` is observed but not strictly required for the wake
    /// path to work — the coordinator's `.soft` re-arm path covers the
    /// case where macOS skipped the will-sleep entirely (display-only
    /// sleep, dark sleep, lid-close on docked external displays).
    private func installWorkspacePowerObservers() {
        let coordinator = PowerStateCoordinator(
            onPause: { [weak self] in
                Task { @MainActor in
                    self?.pauseRuntimeForSleep()
                    // Stage 9: if a meeting recording is active, flush
                    // the current chunk + release inputs + flip pill to
                    // `.paused`. No-op when no recorder is running.
                    await AppState.shared.meetingsCoordinator?.pauseRecordingIfActive()
                }
            },
            onRearm: { [weak self] reason in
                Task { @MainActor in
                    self?.rearmRuntimeAfterWake(reason: reason)
                    // Stage 9: if the pill is in `.paused` because we
                    // paused on sleep, try to resume the recorder.
                    // On reinstall failure the coordinator finalizes
                    // the partial recording with interruptedBySleep=true.
                    await AppState.shared.meetingsCoordinator?
                        .resumeRecordingIfPaused(reason: reason)
                }
            }
        )
        self.powerStateCoordinator = coordinator

        let center = NSWorkspace.shared.notificationCenter
        workspaceNotificationObservers.append(
            center.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    coordinator.handleWillSleep()
                }
            }
        )
        workspaceNotificationObservers.append(
            center.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    coordinator.handleDidWake()
                }
            }
        )
        // Some sleep modes (display-only sleep, dark sleep) fire only
        // `screensDidWakeNotification`. Subscribing to both ensures we
        // always get a wake signal regardless of which path macOS took.
        // `PowerStateCoordinator` debounces back-to-back notifications
        // so we won't double-rearm when both fire.
        workspaceNotificationObservers.append(
            center.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    coordinator.handleDidWake()
                }
            }
        )
    }

    private func removeWorkspacePowerObservers() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceNotificationObservers.forEach { center.removeObserver($0) }
        workspaceNotificationObservers.removeAll()
    }

    /// Called by `PowerStateCoordinator` on `willSleepNotification`. Stops
    /// runtime subsystems so the kernel can suspend the process cleanly
    /// without leaving in-flight resources (recorder, capture stream)
    /// half-alive.
    ///
    /// Also orders the orb panel OUT before sleep. The hosted SwiftUI
    /// tree drives a `TimelineView(.animation)` at 60Hz; if the panel
    /// stays on screen across a sleep, on wake the cross-sleep `Date()`
    /// jump (hours) combined with parent `.animation(_:value:)`
    /// modifiers can throw `BlobShape.animatableData` into a
    /// never-converging `DefaultCombiningAnimation` interpolation that
    /// pins the main thread. Ordering the panel out tears the
    /// TimelineView down so no animation state survives the sleep
    /// window. This is belt-and-suspenders with the animation-side
    /// fix in `VoiceOrbView` (`@State` time anchor + `.transaction
    /// { animation = nil }`); either fix alone would close most of
    /// the hang surface, both together close the corner cases.
    private func pauseRuntimeForSleep() {
        screenshotCoordinator?.cancel(restoreFocus: false)
        os_log("power_will_sleep pausing runtime", log: Self.log, type: .info)
        AdaptiveDictation.shared.stop()
        stopPermissionRecoveryPolling()
        translationWindowController?.cancel()

        recorder.cancel()
        // Same reasoning as `applicationWillTerminate` — sleep should not
        // leave a half-open WS task spinning the URLSession.
        let phase = AppState.shared.phase
        let paused = DropTake.shared.pauseForSleep(phase: phase)
        if paused != .deliveryFailed { dropEdit.reset() }
        cancelStreamingSessionIfNeeded()
        if phase != .idle { autoPasteEngine.flushPendingRestore() }
        failDropTurnTelemetry(reason: "sleep")
        AppState.shared.phase = paused
        AppState.shared.agentPhase = .idle

        // Full-wake path reboots via `startReady() → registerHotkey()`, whose
        // registrars early-return on a live ref. Clear the WHOLE monitor set
        // (incl. ⌥M / ⌥1..⌥5) here so they actually rebuild on wake, not just
        // Drop / Help.
        teardownHotkeyMonitorsForRebuild()

        agentController?.stop()
        agentController = nil
        googleSearchController = nil
        clipboardWatcher?.stop()

        // Order the orb panel OUT so its SwiftUI TimelineView stops
        // ticking before the system suspends the process. On wake,
        // `rearmRuntimeAfterWake(reason: .full)` calls `startReady()`
        // to show the island again. The panel instance is retained (orderOut does
        // not destroy it) so the panel-level subscriptions and
        // luminance window-ID bookkeeping survive the sleep.
        panel?.orderOut(nil)
        IslandPanel.shared.hide()
        IslandNotificationPanel.shared.hide()

        Task { @MainActor in
            await BackgroundLuminanceObserver.shared.stop()
        }
    }

    /// Called by `PowerStateCoordinator` on `didWakeNotification` or
    /// `screensDidWakeNotification`.
    ///
    /// * `.full` (we observed the matching will-sleep): everything was
    ///   torn down in `pauseRuntimeForSleep` — wait for macOS services
    ///   to settle, then run the full `startReady()` boot.
    /// * `.soft` (wake without paired pause): subsystems are still alive
    ///   but the kernel may have invalidated Carbon hot-key registrations
    ///   and the global NSEvent monitor under us. Reinstall the event
    ///   monitors defensively, but skip heavyweight work (luminance reseed)
    ///   that would only thrash a healthy app.
    private func rearmRuntimeAfterWake(reason: PowerStateCoordinator.WakeReason) {
        os_log(
            "power_did_wake reason=%{public}@ rearming runtime",
            log: Self.log, type: .info,
            reason == .full ? "full" : "soft"
        )

        clipboardWatcher?.start()
        // The file drop zone outlives both types of wake, unlike the island's
        // pointer routing which hide()/show() already rebuild on full wake.
        meetingFileDropZone?.rearmAfterWake()

        switch reason {
        case .full:
            Task { @MainActor in
                // Brief settle delay — TCC and input services come back
                // ~hundreds of ms after the wake notification fires.
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard self.didCompleteReadyStartup else {
                    return
                }
                self.startReady()
            }
        case .soft:
            // Soft path: no teardown happened, so we only need to make
            // sure the event monitors are healthy. `forceReregister...`
            // calls `stop()` before re-installing, so the operation is
            // idempotent — safe even when the existing handle was still
            // good.
            guard didCompleteReadyStartup else { return }
            IslandPanel.shared.rearmMouseRoutingAfterWake()
            forceReregisterEventMonitors()
        }
    }

    /// Tears down and re-registers all event monitors that the kernel
    /// power-management layer can silently invalidate during sleep:
    /// Carbon `RegisterEventHotKey` (drop / help hotkeys) and
    /// the Right-Cmd `NSEvent.addGlobalMonitorForEvents` inside
    /// `AgentController`.
    ///
    /// Idempotent: each underlying `start()` calls `stop()` first, so
    /// invoking this on a healthy app is safe and cheap (no observable
    /// flicker, just a re-handshake with the WindowServer).
    private func forceReregisterEventMonitors() {
        teardownHotkeyMonitorsForRebuild()

        registerHotkey()
        if AppState.shared.dropHotkeyStatus != .ready { startPermissionRecoveryPollingIfNeeded() }

        // `AgentController.start()` re-installs `gestureMonitor.start()`
        // which itself calls `stop()` first. Calling it on the live
        // controller therefore reinstalls the NSEvent monitor without
        // tearing down chat state, response panel, or in-flight SSE.
        agentController?.start(googleCallbacks: makeGoogleCallbacks())
    }

    /// Stop AND clear every Carbon / CGEventTap hotkey monitor that must be
    /// rebuilt before `registerHotkey()` can re-create it. `registerHotkey()`
    /// and its per-monitor registrars all early-return on a non-nil / non-empty
    /// handle (`guard hotkey == nil`, `guard meetingRecordHotkey == nil`,
    /// `guard toolHotkeys.isEmpty`), so any rebuild path that leaves a
    /// stale ref behind silently no-ops that monitor. Every rebuild site (soft
    /// wake, full-wake teardown, Accessibility re-grant) funnels through here so
    /// the whole set is torn down symmetrically — a Carbon hotkey added later is
    /// covered by all three paths at once instead of drifting (the ⌥M / ⌥1..⌥5
    /// dead-hotkey-after-wake bug was exactly this drift). `stop()` is
    /// idempotent and `start()` self-stops, so a redundant call is cheap.
    private func teardownHotkeyMonitorsForRebuild() {
        Self.teardownHotkeyMonitorsForRebuild(
            [hotkey, helpHotkey, meetingRecordHotkey] + toolHotkeys
        )
        hotkey = nil
        dropMonitorGeneration = UUID()
        helpHotkey = nil
        openEdgeHotkey?.cancel()
        openEdgeHotkey = nil
        meetingRecordHotkey = nil
        toolHotkeys = []
        // The setting stays; registerHotkey installs the tap again.
        BrightnessKeys.shared.stop()
        LayoutSwitchController.shared.stop()
    }

    /// Test seam for the rebuild teardown: stops each supplied monitor,
    /// skipping `nil` handles. Kept pure over the handles so a test can assert
    /// the Meeting-record / Hover-slot monitors are torn down without
    /// constructing an `AppDelegate` (whose real `start()` would touch Carbon).
    static func teardownHotkeyMonitorsForRebuild(_ monitors: [HotkeyShortcutMonitoring?]) {
        for monitor in monitors {
            monitor?.stop()
        }
    }

    private func prepareCopiedToastIfNeeded() {
        guard copiedToastPanel == nil, let copiedToastController else { return }
        copiedToastPanel = CopiedToastPanel(controller: copiedToastController)
    }

    /// Builds the `IslandActions` struct fed into `IslandPanel.shared`
    /// before `show()`. Each closure routes the toolbar click through
    /// the same code path the corresponding hotkey already uses, so
    /// telemetry, AppState transitions, and side effects (target
    /// capture, snapshot, etc.) match the keyboard-driven flow.
    ///
    /// **Useful Links** is intentionally a no-op: the `⌥↓` hotkey is
    /// only registered when an `AgentResponsePanel` is on screen with
    /// a `usefulLinks` block, and there's no standalone "Useful Links
    /// picker" surface today. Flagged in the toolbar PR's concerns.
    private func makeIslandActions() -> IslandActions {
        IslandActions(
            startDictate: { [weak self] in
                self?.onDropHotkeyPressed()
            },
            startVoiceAgent: { [weak self] in
                self?.agentController?.triggerVoiceAgent()
            },
            stopVoiceAgent: { [weak self] in
                self?.agentController?.triggerVoiceAgentEnd()
            },
            openTextAgent: { [weak self] in
                self?.agentController?.triggerTextAgent()
            },
            openHistory: { [weak self] in
                self?.openHistoryFromIsland() ?? .clipboard
            },
            historyCards: { [weak self] mode in
                // The closure is main-actor isolated, so read the feed
                // reference here, then hand the synchronous SQLite read to a
                // detached task so the panel's body never blocks the main
                // thread on disk I/O.
                guard let feed = self?.historyStripFeed else { return [] }
                return await IslandHistoryCards.load(mode: mode) { feed.cards(for: $0) }
            },
            savedDropCards: { [weak self] id in
                guard let feed = self?.historyStripFeed else { return [] }
                return await IslandHistoryCards.load(mode: .drop) { _ in feed.dropCards(startingWith: id) }
            },
            selectHistoryMode: { [weak self] mode in
                self?.historyInteraction?.rememberFilter(mode)
            },
            copyHistoryCards: { [weak self] cards in
                self?.copyHistoryCardsFromIsland(cards)
            },
            historyAssetsDirectory: { [weak self] in
                self?.assetsDirectory
            },
            pasteHistoryCards: { [weak self] cards in
                self?.pasteHistoryCardsFromIsland(cards)
            },
            historyPasteTargetName: { [weak self] in
                self?.historyInteraction?.targetAppName
            },
            openUsefulLinks: {
                // No global Useful Links entry point — the hotkey only
                // exists while a response panel with a usefulLinks block
                // is on screen. Logged no-op so a future global picker
                // (if added) only needs to swap this closure body.
                os_log(
                    "Island toolbar Useful Links click — no global picker; ignored",
                    log: Self.log, type: .info
                )
            },
            openMeetings: { [weak self] in
                self?.openMeetingsWindowFromIsland()
            },
            openMonitor: { [weak self] in
                guard let self else { return }
                self.registerIslandHotkeyActivity()
                AppState.shared.programmaticHoverExpansion = true
                self.hoverPanelRequestToken += 1
                AppState.shared.programmaticHoverPanelRequest = HoverPanelRequest(
                    panel: .monitor, token: self.hoverPanelRequestToken
                )
            },
            openCalendar: { [weak self] in
                // Closed Calendar ("Soon"): nothing opens.
                guard let self, CalendarAvailability.isOpen else { return }
                self.registerIslandHotkeyActivity()
                AppState.shared.programmaticHoverExpansion = true
                self.hoverPanelRequestToken += 1
                AppState.shared.programmaticHoverPanelRequest = HoverPanelRequest(
                    panel: .calendar, token: self.hoverPanelRequestToken
                )
            },
            openTranslate: { [weak self] in self?.openTranslation(.text) },
            openSubtitles: { [weak self] in self?.openTranslation(.subtitles) },
            openScreenshot: { [weak self] in self?.openScreenshot() },
            openHelpCenter: { NSWorkspace.shared.open(BuildConfig.helpCenterURL) },
            openSettings: { [weak self] in
                self?.openSettingsWindow(tab: .features)
            },
            openHotkeys: { [weak self] in
                self?.openHotkeysWindowFromIsland()
            },
            quitApplication: { [weak self] in
                self?.quitApplicationFromIsland()
            },
            stopMeetingRecording: { [weak self] in
                self?.meetingPillController?.stopRecording()
            },
            toggleMeetingRecord: {
                Task { @MainActor in
                    await AppState.shared.meetingsCoordinator?.toggleManualRecording()
                }
            },
            openImportedMeeting: { [weak self] id in
                self?.meetingFileImportController?.dismissResult()
                if let id { LocalNotificationHub.shared.openMeeting?(id) }
            },
            importedMeetingShown: { [weak self] in
                self?.meetingFileImportController?.resultShown()
            },
            retryDelivery: { [weak self] in
                self?.retryPendingDelivery()
            },
            dismissDeliveryFailure: { [weak self] in
                self?.dismissPendingDelivery()
            },
            currentLanguage: {
                PrivacyPreferences.shared.selectedLanguage
            },
            setLanguage: { [weak self] language in
                self?.setLanguageFromIsland(language)
            },
            currentTargetLanguage: {
                PrivacyPreferences.shared.targetLanguage
            },
            setTargetLanguage: { [weak self] language in
                self?.setTargetLanguageFromIsland(language)
            },
            currentDropMode: {
                UserPreferencesCache.shared.currentMode
            },
            toggleDropMode: { [weak self] source in
                self?.toggleDropMode(from: source)
                    ?? UserPreferencesCache.shared.currentMode
            },
            vocabulary: { .shared }
        )
    }

    /// A release during setup already counts as Stop. A provider can also end
    /// the stream before the phase leaves recording, so check the capture itself.
    private func toggleDropMode(from source: DropModeSource) -> TranscriptionMode {
        let recording = AppState.shared.phase == .recording
            && (streamingSession != nil || recorder.startedAt != nil)
        let capturing = recording || (streamingSetupInProgress && !streamingPendingStop)
        return Self.toggleDropMode(from: source, preferences: .shared, recording: capturing ? .shared : nil)
    }

    // WHY: docs/decisions/2026-12-23-drop-mode-during-recording.md
    static func toggleDropMode(
        from source: DropModeSource, preferences: UserPreferencesCache, recording: DropTake?
    ) -> TranscriptionMode {
        let nextMode = IslandDropModeControl.nextMode(after: preferences.currentMode)
        recording?.outputMode = nextMode
        preferences.setMode(nextMode, source: source)
        return nextMode
    }

    private func setLanguageFromIsland(_ language: AppLanguage?) {
        PrivacyPreferences.shared.selectedLanguage = language
    }

    private func setTargetLanguageFromIsland(_ language: AppLanguage?) {
        PrivacyPreferences.shared.targetLanguage = language
    }

    /// The output-language code handed to the cleanup LLM, or nil. Translation
    /// is Smart-only and only when a target language is set and differs from
    /// the input language.
    private func outputLanguageCodeForDrop(mode: TranscriptionMode) -> String? {
        guard mode == .smart else { return nil }
        let prefs = PrivacyPreferences.shared
        guard let target = prefs.targetLanguage?.code else { return nil }
        return target == prefs.selectedLanguage?.code ? nil : target
    }

    /// Bring up Settings > Notes from the Dynamic Island toolbar.
    /// The user clicked the generic "Notes" tile, so we open the Settings
    /// tab on the **meeting list** — the home screen — and let the user
    /// pick which meeting to read. (Previously this auto-opened the most
    /// recent meeting, which fought the list-first navigation: clicking
    /// "Notes" jumped straight into a note instead of showing the list.)
    private func openMeetingsWindowFromIsland() {
        guard meetingsCoordinator != nil else {
            os_log(
                "Island toolbar notes click — coordinator unavailable",
                log: Self.log, type: .info
            )
            return
        }
        openSettingsWindow(tab: .notes)
    }

    private func openHotkeysWindowFromIsland() {
        openHotkeysWindow()
    }

    private func quitApplicationFromIsland() {
        showQuitConfirmation()
    }

    private func showQuitConfirmation() {
        if quitConfirmationController == nil {
            quitConfirmationController = SidekeyQuitConfirmationController(
                onConfirmQuit: {
                    NSApp.terminate(nil)
                }
            )
        }
        quitConfirmationController?.show()
    }

    private func openHotkeysWindow() {
        openSettingsWindow(tab: .hotkeys)
    }

    private func openSettingsWindow(tab: SettingsWindowTab = .features, feature: AIFeature? = nil) {
        ensureSettingsWindowController().show(tab: tab, feature: feature)
    }

    @discardableResult
    private func ensureSettingsWindowController() -> SettingsWindowController {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(
                inAppSwitcher: { [weak self] shown in
                    self?.appSwitcherWindows.settings = shown
                },
                screenshotProtectionChanged: { enabled in
                    IslandPanel.setScreenshotProtectionEnabled(enabled)
                    IslandNotificationPanel.setScreenshotProtectionEnabled(enabled)
                    SecureInputHolderPanel.setScreenshotProtectionEnabled(enabled)
                },
                notesControllerProvider: { [weak self] in
                    self?.meetingsCoordinator?.settingsMeetingsContentController
                }
            )
        }
        return settingsWindowController!
    }

    private func showKeybindingsHintIfNeeded() {
        guard !DisplayPreferences.shared.hideHelpers else { return }
        if keybindingsHintPanel == nil {
            let hint = KeybindingsHintPanel()
            hint.showOnTop()
            self.keybindingsHintPanel = hint
        } else {
            keybindingsHintPanel?.showOnTop()
        }
    }

    private func editTarget(for text: String, formatting: SmartFormattingProfile,
                            recipient: AutoPasteEngine.RememberedTarget?,
                            allowRecheck: Bool = true) -> DropEditPreflight? {
        guard DropEditPreferences.shared.isEnabled else { return nil }
        let trace = DropEditDiagnostics(turnID: dropTurnTrace?.turnId)
        guard !autoPasteEngine.hasLocalDropTarget else { trace.missedCapture(.local); return nil }
        guard AIRoutingStore.shared.route(for: .dropEdit) != nil else { trace.missedCapture(.noRoute); return nil }
        guard let recipient else { trace.missedCapture(.noRecipient); return nil }
        let plain = formatting.usesRichPaste ? SmartRichTextPaste.make(text)?.plainText ?? text : text
        let edit = DropEditPreflight(recipient: recipient, text: plain,
                                     continuation: dropEdit.continuation, trace: trace)
        var unavailable: ((DropEditPreflight.Anchor?) -> Void)?
        if allowRecheck { unavailable = { edit.prepare($0) } }
        let field = DropEditTarget.Field.focusedField(pid: recipient.pid, diagnostics: trace, onUnavailable: unavailable)
        edit.capture(field)
        return edit
    }

    private func offerDropEdit(_ target: DropEditTarget, turnID: String = "unavailable") {
        guard let postProcessor else { return }
        let probe = DropEditDiagnostics.PasteProbe()
        dropEdit.offer(target, probe: probe, verification: { status in
            if status == .unconfirmed {
                probe.logFailure(turnID: turnID, log: Self.log)
                return
            }
            os_log("drop edit verification turn_id=%{public}@ status=%{public}@",
                   log: Self.log, type: .default, turnID, status.rawValue)
        }) { await postProcessor.repeatRoute() }
    }

    private func deliverDropTranscript(
        _ text: String, formatting: SmartFormattingProfile = .plain,
        beforePaste: @escaping (AutoPasteEngine.RememberedTarget) -> Void
    ) async -> AutoPasteEngine.PasteOutcome {
        await autoPasteEngine.pasteWithOutcome(text, formatting: formatting, to: autoPasteEngine.dropRecipient,
                                               beforePaste: beforePaste)
    }

    private func finishDropDelivery(
        text: String,
        rawTranscript: String,
        targetApp: String?,
        formatting: SmartFormattingProfile = .plain,
        learning: AdaptiveTake? = nil
    ) async {
        let generation = streamingSetupGeneration
        let cleaned = text
        AppState.shared.phase = .inserting
        if DropTake.shared.retryInFlight, DropPasteRetry.verifiedRecipient(
            original: autoPasteEngine.dropRecipient, current: autoPasteEngine.retryRecipient()
        ) == nil {
            let pending = DropPasteRetry(text: cleaned, rawTranscript: rawTranscript, formatting: formatting,
                                         target: autoPasteEngine.dropRecipient)
            AdaptiveDictation.shared.notDelivered()
            failDropTurnTelemetry(reason: "paste_refused")
            parkRefusedPaste(pending, refusal: .fieldChanged, targetApp: autoPasteEngine.dropRecipient?.name)
            return
        }
        let edit = editTarget(for: cleaned, formatting: formatting, recipient: autoPasteEngine.dropRecipient)
        // Whytap's own editors are never read. The field is fixed before the
        // paste and read after it only if it still has the focus.
        let watched = learning != nil && !autoPasteEngine.hasLocalDropTarget
            ? AdaptiveDictation.shared.capture(pid: autoPasteEngine.dropRecipient?.pid) : nil
        let outcome = await deliverDropTranscript(cleaned, formatting: formatting)
        { [weak self] recipient in
            guard let edit, edit.needsRecheck, let self, generation == self.streamingSetupGeneration,
                  self.autoPasteEngine.dropRecipient == recipient, DropEditPreferences.shared.isEnabled,
                  AIRoutingStore.shared.route(for: .dropEdit) != nil else { return }
            edit.beforePaste(to: recipient)
        }
        guard generation == streamingSetupGeneration, !Task.isCancelled else { return }
        let pasted = outcome.pasted
        if pasted, let learning { AdaptiveDictation.shared.delivered(learning, handle: watched) }
        else { AdaptiveDictation.shared.notDelivered() }
        discardPendingRetry()
        if outcome.partialUnicode {
            let historyID = dropHistoryRecorder?.recordID(
                rawTranscript: rawTranscript, formattedText: cleaned, targetApp: targetApp
            )
            reportPartialPaste(historyID: historyID)
            failDropTurnTelemetry(reason: "partial_unicode_paste")
        } else if !pasted && autoPasteEngine.hasLocalDropTarget {
            _ = saveUndeliveredLocalDrop(raw: rawTranscript, formatted: cleaned, targetApp: targetApp)
            failDropTurnTelemetry(reason: "local_editor_unavailable")
        } else if let refused = DropPasteRetry.make(
            from: outcome, text: cleaned, rawTranscript: rawTranscript, formatting: formatting
        ) {
            // The target was not in front, or the clipboard changed under the
            // paste: nothing was pasted elsewhere. Keep the text for Retry.
            // WHY: .project-docs/decisions/2026-11-27-drop-paste-restore-on-read.md
            failDropTurnTelemetry(reason: "paste_refused")
            parkRefusedPaste(refused.retry, refusal: refused.refusal, targetApp: targetApp)
            return
        } else {
            if !pasted {
                os_log("autopaste_external_delivery_failed", log: Self.log, type: .info)
            }
            // The editor can acknowledge a write and still leave a blank field.
            // Retain only the turn ID for the asynchronous Edit check.
            let turnID = dropTurnTrace?.turnId ?? "unavailable"
            completeDropTurnTelemetry()
            dropHistoryRecorder?.recordDelivery(pasted: pasted, rawTranscript: rawTranscript,
                                                formattedText: cleaned, targetApp: targetApp)
            // The provider's own text: Smart can translate the pasted one.
            if pasted {
                noteDeliveredDropForLanguageOffer(rawTranscript)
                if let edit = edit?.target {
                    offerDropEdit(edit, turnID: turnID)
                    // A second Toggle press can arrive as soon as the text
                    // appears. Don't swallow it during the insert animation.
                    AppState.shared.phase = .idle
                    return
                }
                if DropEditPreferences.shared.isEnabled {
                    os_log("drop edit verification turn_id=%{public}@ status=noTarget",
                           log: Self.log, type: .default, turnID)
                }
            }
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard generation == streamingSetupGeneration else { return }
        AppState.shared.phase = .idle
    }

    private func reportPartialPaste(historyID: Int64?) {
        let notice = LocalNotificationEvent(
            id: UUID().uuidString, source: "builtin.drop", sourceName: "Drop",
            title: "Dictation partially pasted",
            body: historyID != nil ? "Find the full text in History → Drop." : "Couldn’t save the full text to History.",
            link: nil, timestamp: Date(), dropHistoryID: historyID
        )
        Task { await LocalNotificationHub.shared.receive(notice) }
    }

    private func parkRefusedPaste(_ retry: DropPasteRetry, refusal: AutoPasteEngine.PasteRefusal, targetApp: String?) {
        var pending = retry
        pending.recordHistoryIfNeeded(using: dropHistoryRecorder, targetApp: targetApp)
        DropTake.shared.pendingRetry = .paste(pending)
        AppState.shared.dropDeliveryFailureMessage = DropPasteRetry.message(for: refusal)
        if DropTake.shared.retryInFlight || pending.historyID == nil {
            let take = DropTake.shared
            let item = ModelRecovery(.dropFast, failure: .init(.insertion), original: pending.text)
            item.caption = "Focus the destination field and retry the paste, or copy the text."
            item.action = "Retry paste"
            let id = item.id
            take.recoveryID = id
            item.onDiscard = { [weak self] in
                if take.recoveryID == id { self?.dismissPendingDelivery() }
            }
            item.operation = { [weak self] item in
                guard let self else { throw CancellationError() }
                guard take.recoveryID == id else { return item.original }
                guard !take.retryInFlight, AppState.shared.phase == .deliveryFailed else { throw CancellationError() }
                take.recoveryID = nil
                self.retryPendingDelivery()
                return nil
            }
            ModelRecoveryCenter.shared.offer(item)
        }
        AppState.shared.phase = .deliveryFailed
    }

    /// Only a take whose text reached the user counts towards the input
    /// language offer: the normal delivery and the pasted raw partial.
    // WHY: .project-docs/decisions/2026-11-20-input-language-suggestion.md
    private func noteDeliveredDropForLanguageOffer(_ transcript: String) {
        let selected = PrivacyPreferences.shared.selectedLanguage
        Task {
            await InputLanguageSuggestion().offer(transcript: transcript, selectedLanguage: selected) {
                await LocalNotificationHub.shared.receive($0)
            }
        }
    }

    private func saveUndeliveredLocalDrop(raw: String, formatted: String, targetApp: String?) -> Bool {
        let historyID = dropHistoryRecorder?.recordID(rawTranscript: raw, formattedText: formatted, targetApp: targetApp)
        // Only the status appears outside the original field. The transcript
        // stays in Drop history under the same rules as an ordinary take.
        let notice = LocalNotificationEvent(
            id: UUID().uuidString, source: "builtin.drop", sourceName: "Drop",
            title: "Couldn’t insert dictation",
            body: historyID != nil ? "Find your text in History → Drop." : "The text field is unavailable.",
            link: nil, timestamp: Date(), dropHistoryID: historyID
        )
        Task { await LocalNotificationHub.shared.receive(notice) }
        return historyID != nil
    }

    /// The chip that asks, and when it may: only beside a quiet Edge, and it
    /// steps back as soon as a take, the Agent or another question needs it.
    // WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
    private func startAdaptiveDictation() {
        guard adaptivePanel == nil else { return }
        let feature = AdaptiveDictation.shared, state = AppState.shared
        adaptivePanel = AdaptiveDictationPanel(feature: feature)
        feature.canAsk = {
            state.phase == .idle && state.agentPhase == .idle && !IslandPanel.shared.agentFlow.isActive
                && !IslandPanel.shared.spaceBelowIslandBusy
        }
        feature.mustYield = {
            state.phase != .idle || state.agentPhase != .idle || state.agentApprovalActive || state.caseApprovalActive
                || state.caseCardAttached || state.meetingSuggestionActive || state.layoutSwitchCardAttached
        }
        feature.openVocabulary = { [weak self] in self?.show(.hoverPanel(.vocabularyEditor)) }
        adaptiveIslandCancellable = Publishers.MergeMany(
            state.$phase.map { _ in () }.eraseToAnyPublisher(),
            state.$agentPhase.map { _ in () }.eraseToAnyPublisher(),
            state.$agentApprovalActive.map { _ in () }.eraseToAnyPublisher(),
            state.$caseApprovalActive.map { _ in () }.eraseToAnyPublisher(),
            state.$caseCardAttached.map { _ in () }.eraseToAnyPublisher(),
            state.$meetingSuggestionActive.map { _ in () }.eraseToAnyPublisher(),
            state.$layoutSwitchCardAttached.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: DispatchQueue.main)
        .sink { feature.islandChanged() }
    }

    /// What Adaptive Dictation compares the field with after a paste.
    private func adaptiveTake(pasted: String, raw: String, mode: TranscriptionMode, formatting: SmartFormattingProfile,
                              fired: DropWords.Fired) -> AdaptiveTake {
        AdaptiveTake(pasted: formatting.usesRichPaste ? SmartRichTextPaste.make(pasted)?.plainText ?? pasted : pasted,
                     raw: raw, mode: mode, translated: outputLanguageCodeForDrop(mode: mode) != nil,
                     firedReplacements: fired.replacements, firedFillers: fired.fillers,
                     speechAccount: DropTake.shared.route?.account)
    }

    /// - Parameters:
    ///   - dropShortcut / dropGesture: the Drop binding to register. Defaults
    ///     read `HotkeyPreferences.shared` for the launch path, but the runtime
    ///     re-registration sink passes the just-published value explicitly:
    ///     `@Published` fires in `willSet`, so re-reading `shared` here would
    ///     observe the PRIOR value and build the wrong monitor (ROO-234 race).
    private func registerHotkey(
        dropShortcut: HotkeyShortcut? = nil,
        dropGesture: HotkeyGesture? = nil
    ) {
        registerHelpHotkey()
        registerToolHotkeys()
        registerMeetingRecordHotkey()
        if openEdgeHotkey == nil {
            openEdgeHotkey = Self.observeOpenEdgeShortcut(.shared, state: .shared) { [weak self] shortcut in
                HotkeyShortcutMonitor(
                    shortcut: shortcut,
                    hotKeyIDValue: CarbonHotkeyMonitor.openEdgeHotKeyID,
                    onHotkey: {
                        guard let self, !AppState.shared.hotkeyRecordingActive else { return }
                        self.registerIslandHotkeyActivity()
                        IslandPanel.shared.openEdgeFromShortcut()
                    }
                )
            }
        }
        // Points at the app holding Secure Input when a shortcut cannot arrive.
        SecureInputGuard.shared.start()
        // Points at an app whose own event tap swallows a modifier shortcut.
        HotkeyInterceptionGuard.shared.start()
        // Brightness keys install their tap only when switched on in Settings -> Toolbox.
        BrightnessKeys.shared.start(showStrip: { [weak self] in self?.showBrightnessGlance() })
        // Switch installs its tap only when switched on in Settings -> Features.
        // WHY: .project-docs/decisions/2026-11-29-layout-switch.md
        LayoutSwitchController.shared.start(showStatus: { AppState.shared.layoutSwitchStatus = $0 })
        if layoutSwitchPanel == nil { layoutSwitchPanel = SwitchExceptionPanel(controller: .shared) }
        startAdaptiveDictation()
        guard hotkey == nil else { return }
        // Keep Drop working during meetings. Meeting mic capture and the
        // Drop voice route can coexist, so configurable drop shortcuts
        // register without the old meeting suppression gate.
        let dropVoiceHotkey = dropShortcut ?? HotkeyPreferences.shared.dropVoiceShortcut
        let dropVoiceGesture = HotkeyConfiguration.normalizedDropGesture(
            shortcut: dropVoiceHotkey,
            gesture: dropGesture ?? HotkeyPreferences.shared.dropVoiceGesture
        )
        let dropHoldSwallow = HotkeyShortcutMonitor.isDropHoldTap(
            shortcut: dropVoiceHotkey,
            gesture: dropVoiceGesture
        )
        guard DropHotkeyRecovery.canRegister(
            shortcut: dropVoiceHotkey,
            gesture: dropVoiceGesture,
            accessibilityGranted: PermissionsHelper.accessibilityGranted(prompt: false)
        ) else {
            dropRegistrationFailure = nil
            publishDropHotkeyStatus()
            return
        }
        let monitorGeneration = UUID()
        dropMonitorGeneration = monitorGeneration
        let hotkey = HotkeyShortcutMonitor(
            shortcut: dropVoiceHotkey,
            hotKeyIDValue: CarbonHotkeyMonitor.dropHotKeyID,
            onHotkey: { [weak self] in self?.onDropHotkeyPressed() },
            onHotkeyReleased: dropVoiceGesture == .hold ? { [weak self] in
                self?.onDropHotkeyReleased()
            } : nil,
            // Escape cancels Hold-Drop. Joining a modifier-only hold
            // with another key cancels that gesture too.
            onCancel: { [weak self] in self?.onDropHotkeyCancelled() },
            // Route a hold-combo Drop through the swallowing CGEventTap instead
            // of Carbon (so the bound character never prints); `.holdSpace`
            // already taps and ignores this flag.
            dropHoldSwallow: dropHoldSwallow,
            // A disabled tap may be a transient failure, not a revoked grant.
            // Recover quietly; permission UI is shown only on user invocation.
            onAccessibilityLost: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.dropMonitorGeneration == monitorGeneration else { return }
                    self.hotkey?.stopDeliveringPendingEnd()
                    if AppState.shared.phase == .recording || self.streamingSetupInProgress {
                        // The lost hold tap can no longer receive keyUp. Finish
                        // the captured audio instead of leaving the mic open.
                        self.handleDropHotkeyRoute(Self.dropHotkeyReleasedRoute(
                            gesture: dropVoiceGesture,
                            phase: AppState.shared.phase,
                            hasStreamingSession: self.streamingSession != nil,
                            isStreamingSetupInProgress: self.streamingSetupInProgress
                        ))
                    }
                    self.hotkey = nil
                    self.refreshRuntimePermissions(forceRebuild: true)
                }
            },
            allowPermissionRequests: false
        )
        do {
            try hotkey.start()
            self.hotkey = hotkey
            dropRegistrationFailure = nil
            publishDropHotkeyStatus()
        } catch {
            // Failed starts remain uninstalled. Settings shows a useful
            // distinction between a permission issue and a shortcut collision.
            os_log(
                "registerHotkey failed: %{public}@",
                log: Self.hotkeyLog, type: .error,
                String(describing: error)
            )
            dropRegistrationFailure = DropHotkeyRecovery.failure(
                for: error,
                inputMonitoringGranted: PermissionsHelper.inputMonitoringGranted(prompt: false)
            )
            publishDropHotkeyStatus()
        }
    }

    private func registerHelpHotkey() {
        guard helpHotkey == nil else { return }
        let monitor = CarbonHotkeyMonitor(
            keyCode: CarbonHotkeyMonitor.hKeyCode,
            modifiers: CarbonHotkeyMonitor.optionModifier,
            hotKeyIDValue: CarbonHotkeyMonitor.helpHotKeyID
        ) { [weak self] in
            self?.registerIslandHotkeyActivity()
            IslandPanel.shared.actions.openHelpCenter()
        }
        do {
            try monitor.start()
            self.helpHotkey = monitor
        } catch {
            os_log(
                "registerHelpHotkey failed: %{public}@",
                log: Self.hotkeyLog, type: .error,
                String(describing: error)
            )
        }
    }

    private func observeHotkeyPreferences() {
        guard hotkeyPreferenceCancellables.isEmpty else { return }

        AppDelegate.observeDropShortcut(HotkeyPreferences.shared) { [weak self] shortcut in
            self?.reregisterDropHotkey(shortcut: shortcut)
        }
        .store(in: &hotkeyPreferenceCancellables)
        AppDelegate.observeDropGesture(HotkeyPreferences.shared) { [weak self] gesture in
            self?.reregisterDropHotkey(gesture: gesture)
        }
        .store(in: &hotkeyPreferenceCancellables)

        Self.observeToolShortcuts(HotkeyPreferences.shared) { [weak self] shortcuts in
            self?.reregisterToolHotkeys(shortcuts: shortcuts)
        }.store(in: &hotkeyPreferenceCancellables)

        // Re-register the Meeting-record monitor on rebind. Same willSet
        // hazard as Drop / Hover slots: the published value is threaded
        // straight through instead of re-reading the stored property.
        HotkeyPreferences.shared.$meetingRecordShortcut
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] shortcut in
                self?.reregisterMeetingRecordHotkey(shortcut: shortcut)
            }
            .store(in: &hotkeyPreferenceCancellables)
    }

    /// Release the global binding during shortcut recording so
    /// the Settings recorder receives the key before Carbon takes it.
    /// Moving between edges needs no new monitor.
    static func observeOpenEdgeShortcut(
        _ preferences: HotkeyPreferences, state: AppState,
        makeMonitor: @escaping (HotkeyShortcut) -> HotkeyShortcutMonitoring
    ) -> AnyCancellable {
        var monitor: HotkeyShortcutMonitoring?
        let observation = preferences.$openEdgeShortcut
            .combineLatest(state.$hotkeyRecordingActive)
            .map { shortcut, recording in
                recording || shortcut == .holdSpace ? nil : shortcut
            }
            .removeDuplicates()
            .sink { [weak preferences] shortcut in
                monitor?.stop()
                monitor = nil
                preferences?.openEdgeShortcutUnavailable = false
                guard let shortcut else { return }
                let candidate = makeMonitor(shortcut)
                do {
                    try candidate.start()
                    monitor = candidate
                } catch {
                    candidate.stop()
                    preferences?.openEdgeShortcutUnavailable = true
                }
            }
        return AnyCancellable {
            observation.cancel()
            monitor?.stop()
        }
    }

    /// Pass the published dictionary through: @Published emits before storage
    /// changes, so rereading preferences here would register stale bindings.
    static func observeToolShortcuts(
        _ preferences: HotkeyPreferences,
        onResolved: @escaping ([HoverTool: HotkeyShortcut]) -> Void
    ) -> AnyCancellable {
        preferences.$toolShortcuts.dropFirst().removeDuplicates().sink(receiveValue: onResolved)
    }

    /// Install the synchronous re-registration sink for the Drop *shortcut*.
    ///
    /// `@Published` emits in `willSet`, so this `sink` runs BEFORE the stored
    /// property updates. The published `shortcut` is therefore threaded straight
    /// through to `onResolved` — re-reading `preferences.dropVoiceShortcut` here
    /// would observe the prior (stale) value and rebuild Drop on the wrong
    /// monitor (the ROO-234 runtime race).
    static func observeDropShortcut(
        _ preferences: HotkeyPreferences,
        onResolved: @escaping (HotkeyShortcut) -> Void
    ) -> AnyCancellable {
        preferences.$dropVoiceShortcut
            .dropFirst()
            .removeDuplicates()
            .sink { newValue in onResolved(newValue) }
    }

    /// Install the synchronous re-registration sink for the Drop *gesture*.
    /// Same willSet/stale-read hazard as `observeDropShortcut` — the published
    /// gesture is threaded straight through.
    static func observeDropGesture(
        _ preferences: HotkeyPreferences,
        onResolved: @escaping (HotkeyGesture) -> Void
    ) -> AnyCancellable {
        preferences.$dropVoiceGesture
            .dropFirst()
            .removeDuplicates()
            .sink { newValue in onResolved(newValue) }
    }

    private func reregisterDropHotkey(
        shortcut: HotkeyShortcut? = nil,
        gesture: HotkeyGesture? = nil
    ) {
        hotkey?.stopDeliveringPendingEnd()
        // A retiring hold monitor may lose the key-up. Finish any remaining
        // take while preferences still describe the binding that started it.
        onDropHotkeyReleased()
        hotkey = nil
        dropMonitorGeneration = UUID()
        registerHotkey(dropShortcut: shortcut, dropGesture: gesture)
        if AppState.shared.dropHotkeyStatus != .ready { startPermissionRecoveryPollingIfNeeded() }
    }

    private func registerToolHotkeys(shortcuts: [HoverTool: HotkeyShortcut]? = nil) {
        guard toolHotkeys.isEmpty else { return }
        screenshotShortcut = ScreenshotShortcutGesture()
        let shortcuts = shortcuts ?? HotkeyPreferences.shared.toolShortcuts
        var unavailable = Set<HoverTool>()
        for binding in ToolHotkeyBinding.resolve(shortcuts) {
            let monitor = HotkeyShortcutMonitor(
                shortcut: binding.shortcut,
                hotKeyIDValue: binding.hotKeyID,
                onHotkey: { [weak self] in self?.onToolHotkeyActivated(binding.tool) },
                onHotkeyReleased: binding.tool == .screenshot ? { [weak self] in
                    self?.screenshotShortcut.release()
                } : nil
            )
            do {
                try monitor.start()
                toolHotkeys.append(monitor)
                if binding.tool == .clipboard {
                    HistoryHotkeyRouting.setShortcut(binding.shortcut.combo)
                }
            } catch {
                unavailable.insert(binding.tool)
                os_log("registerToolHotkey failed: %{public}@", log: Self.hotkeyLog,
                       type: .error, String(describing: error))
            }
        }
        HotkeyPreferences.shared.unavailableToolShortcuts = unavailable
    }

    private func stopToolHotkeys() {
        HistoryHotkeyRouting.setShortcut(nil)
        toolHotkeys.forEach { $0.stop() }
        toolHotkeys = []
    }

    /// Register the manual Meeting-record toggle (default ⌥M). Idempotent —
    /// a no-op while a monitor is installed (`reregisterMeetingRecordHotkey()`
    /// tears it down first). Only the fact of the trigger is ever logged —
    /// never keystrokes (invariant #2).
    /// - Parameter override: freshly published shortcut from the Settings-Save
    ///   sink; `@Published` fires in willSet, so re-reading `shared` there
    ///   would observe the stale value (same ROO-234 race as Drop and the
    ///   Hover slots).
    private func registerMeetingRecordHotkey(override: HotkeyShortcut? = nil) {
        guard meetingRecordHotkey == nil else { return }
        let shortcut = override ?? HotkeyPreferences.shared.meetingRecordShortcut
        let monitor = HotkeyShortcutMonitor(
            shortcut: shortcut,
            hotKeyIDValue: CarbonHotkeyMonitor.meetingRecordHotKeyID,
            onHotkey: { [weak self] in self?.onMeetingRecordHotkey() }
        )
        do {
            try monitor.start()
            meetingRecordHotkey = monitor
        } catch {
            os_log(
                "registerMeetingRecordHotkey failed: %{public}@",
                log: Self.hotkeyLog, type: .error,
                String(describing: error)
            )
        }
    }

    private func reregisterMeetingRecordHotkey(shortcut: HotkeyShortcut) {
        meetingRecordHotkey?.stop()
        meetingRecordHotkey = nil
        registerMeetingRecordHotkey(override: shortcut)
    }

    /// ⌥M (or the rebound shortcut) — toggle a manual meeting recording.
    private func onMeetingRecordHotkey() {
        registerIslandHotkeyActivity()
        HotkeyRecordingCapture.enqueueAction {
            await AppState.shared.meetingsCoordinator?.toggleManualRecording()
        }
    }

    private func reregisterToolHotkeys(shortcuts: [HoverTool: HotkeyShortcut]) {
        stopToolHotkeys()
        registerToolHotkeys(shortcuts: shortcuts)
    }

    /// Shares the tile's effect, independent of visibility and layout order.
    private func onToolHotkeyActivated(_ tool: HoverTool) {
        if tool == .screenshot { openScreenshot(fromShortcut: true); return }
        registerIslandHotkeyActivity()
        let effect = HoverSlotRouter.effect(for: tool)
        if let mode = effect.hotkeyTranslationToggle {
            // A second press of the same tool hotkey closes the window.
            openTranslation(mode, toggles: true)
            return
        }

        switch effect {
        case .openPanel(let panel):
            if panel == .tasks, TodoFloatingController.shared.reveal() { return }
            // Inline-panel tools render their sub-panel INSIDE the drawer, so
            // they need programmatic expansion (still gated on `allowsExpansion`
            // in `IslandView`, D4).
            AppState.shared.programmaticHoverExpansion = true
            hoverPanelRequestToken += 1
            AppState.shared.programmaticHoverPanelRequest = HoverPanelRequest(
                panel: panel,
                token: hoverPanelRequestToken,
                togglesIfOpen: true
            )
        case .toggleDropMode:
            // The keyboard path bypasses the hover tile, so the toggled mode must
            // be published for IslandView to sync its tile state AND show the
            // transient ON Smart/Fast right-band status — otherwise the toggle is
            // invisible and reads as "the hotkey does nothing".
            let newMode = IslandPanel.shared.actions.toggleDropMode(.hotkey)
            AppState.shared.publishDropModeHotkeyToggle(newMode)
        case .comingSoon:
            // A tool listed with a "Soon" badge has no effect.
            break
        case .openSettings, .openHotkeys, .openNotes:
            let controller = settingsWindowController
            if Self.consumeWindowHotkey(
                controller?.window,
                atDestination: controller.map { effect.isShowingSettingsDestination(in: $0.selection) } ?? false,
                editingTarget: effect == .openNotes && controller?.selectedTab == .notes && controller?.isEditingNote == true,
                appIsActive: NSApp.isActive, hasModalWindow: NSApp.modalWindow != nil
            ) { return }
            effect.invoke(on: IslandPanel.shared.actions)
        case .toggleMeetingRecord, .openMonitor, .openCalendar, .openTranslate, .openSubtitles, .openScreenshot, .openHelpCenter, .quit:
            // Action/navigate tools open their own surfaces (window / toggle)
            // instantly — forcing the drawer open here would flash an empty
            // Hover for ~4s (Stage 3 review fix). Run the effect directly
            // without requesting expansion.
            effect.invoke(on: IslandPanel.shared.actions)
        }
    }

    // MARK: - whytap:// links

    /// `kAEGetURL` handler. Malformed links are ignored; the URL itself is not logged.
    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor,
                                         withReplyEvent reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: string),
              let request = WhytapLink.request(for: url)
        else {
            os_log("whytap_link rejected", log: Self.log, type: .info)
            return
        }
        if acceptsLinkRequests {
            handle(request)
        } else {
            pendingLinkRequest = request
        }
    }

    private func handle(_ request: WhytapLinkRequest) {
        guard !isConfirmingLinkChange else { return }
        switch request {
        case .show(let destination):
            show(destination)
        case .propose(let change):
            propose(change)
        }
    }

    /// The only path from a link to a change: Whytap's own confirmation,
    /// then the same validated `HotkeyPreferences.apply` as Settings Save.
    /// WHY: .project-docs/decisions/2026-10-21-whytap-link-hotkeys.md
    private func propose(_ change: WhytapLinkChange) {
        guard !isConfirmingLinkChange else { return }
        registerIslandHotkeyActivity()
        let preferences = HotkeyPreferences.shared
        isConfirmingLinkChange = true
        defer { isConfirmingLinkChange = false }
        switch change.plan(for: preferences.configuration) {
        case .unchanged:
            break
        case .conflict(let owners):
            WhytapLinkConfirmation.showConflict(change, owners: owners)
        case .confirm(let current):
            guard WhytapLinkConfirmation.confirm(change, replacing: current),
                  // Settings may have changed while the dialog was open.
                  change.plan(for: preferences.configuration) == .confirm(current: current)
            else { break }
            do {
                try preferences.apply(change.applied(to: preferences.configuration))
            } catch {
                os_log("whytap_link change not applied", log: Self.log, type: .error)
            }
        }
        show(.settings(.tab(.hotkeys)))
    }

    /// Shows the link's place. Never runs a tool's action.
    /// WHY: .project-docs/decisions/2026-10-20-whytap-links.md
    private func show(_ destination: WhytapLinkDestination) {
        registerIslandHotkeyActivity()
        switch destination {
        case .hoverPanel(let panel):
            if panel == .tasks, TodoFloatingController.shared.reveal() { return }
            AppState.shared.programmaticHoverExpansion = true
            hoverPanelRequestToken += 1
            AppState.shared.programmaticHoverPanelRequest = HoverPanelRequest(
                panel: panel, token: hoverPanelRequestToken
            )
        case .settings(let target):
            let controller = ensureSettingsWindowController()
            if case .tab(let tab) = target {
                controller.show(tab: tab)
            } else {
                controller.show()
            }
            controller.selection.setHighlight(target)
        case .toolboxTool(let tool):
            let controller = ensureSettingsWindowController()
            controller.show(tab: .features)
            controller.selection.focus(tool)
        case .translation(let mode):
            openTranslation(mode)
        case .meeting(let id):
            _ = showMeetingNote(id: id)
        case .island:
            // Already woken above: a link this version does not know.
            break
        }
    }

    /// Explicit interactive requests only. The settings and panel routes
    /// share the app's normal presentation. Case still asks the user for authentication.
    private func showAgentPanel(_ target: AgentPanelTarget, work: AgentWorkTurn? = nil) async throws -> AgentPanelRequest.Outcome {
        func canOpen() -> Bool {
            if let work, (try? work.validate()) == nil { return false }
            return AgentPanelTarget.canOpen(in: AppState.shared) && !isConfirmingLinkChange
                && NSApp.modalWindow == nil && settingsWindowController?.window?.attachedSheet == nil
                && UserPreferencesCache.shared.currentAgentEnabled && AgentSettingsStore.shared.allowActions
        }
        guard canOpen() else { return .busy }
        switch target {
        case .settings(let tab):
            let controller = ensureSettingsWindowController()
            guard !controller.isEditingNote else { return .busy }
            show(.settings(.tab(tab)))
            let selection = controller.selection
            guard let window = controller.window, window.isVisible, !window.isMiniaturized,
                  selection.selectedTab == tab.resolved,
                  tab.resolved != .features || selection.shownFeature == tab.featureScreen else { return .unconfirmed }
            return .shown
        case .drawer(.tasks) where TodoFloatingController.shared.panel != nil:
            let floating = TodoFloatingController.shared
            guard floating.reveal(), let panel = floating.panel, panel.isVisible,
                  panel.alphaValue > 0, !panel.isMiniaturized else { return .unconfirmed }
            return .shown
        case .edge, .drawer:
            registerIslandHotkeyActivity()
            return try await IslandPanel.shared.showForAgent(target, canOpen: canOpen) { panel in
                self.show(.hoverPanel(panel))
            }
        }
    }

    /// Opens Settings -> Meetings on one note. Only shows it, and never over a
    /// note the user is editing: leaving that note would drop the edit.
    @discardableResult
    private func showMeetingNote(id: UUID) -> AppControlMeetings.OpenResult {
        let controller = ensureSettingsWindowController()
        guard !controller.isEditingNote else { return .editing }
        openSettingsWindow(tab: .notes)
        controller.selectNoteMeeting(id: id)
        return .shown
    }

    private func openTranslation(_ mode: TranslationWindowController.Mode, toggles: Bool = false) {
        registerIslandHotkeyActivity()
        let controller = ensureTranslationController()
        if toggles { controller.toggle(mode) } else { controller.show(mode) }
    }

    private func ensureTranslationController() -> TranslationWindowController {
        if translationWindowController == nil {
            translationWindowController = TranslationWindowController(
                openSettings: { [weak self] feature in self?.openSettingsWindow(tab: .apiAndModels, feature: feature) },
                activityChanged: { AppState.shared.translationActive = $0 }
            )
        }
        return translationWindowController!
    }

    private func openScreenshot(fromShortcut: Bool = false) {
        let request = screenshotShortcut.request(
            fromShortcut: fromShortcut, captureActive: screenshotCoordinator?.isActive == true,
            at: ProcessInfo.processInfo.systemUptime, interval: NSEvent.doubleClickInterval,
            hintVisible: screenshotCoordinator?.fullDisplayHint != nil
        )
        guard request != .ignore else { return }
        if screenshotCoordinator == nil {
            screenshotCoordinator = ScreenshotCoordinator(
                activityChanged: { active in
                    if !active { ShotHotkeyRouting.isActive = false }
                    AppState.shared.screenshotActive = active
                },
                preparationChanged: { [weak self] preparing in
                    ShotHotkeyRouting.isActive = !preparing && self?.screenshotCoordinator?.isActive == true
                    AppState.shared.screenshotPreparing = preparing
                    if !preparing { self?.registerIslandHotkeyActivity() }
                }
            )
        }
        let shortcut = fromShortcut ? HotkeyPreferences.shared.configuration.toolShortcuts[.screenshot] : nil
        screenshotCoordinator?.start(fullDisplay: request == .fullDisplay, shortcut: shortcut)
    }

    /// Only hotkeys use this path. A background window still needs the normal
    /// show action, and a sheet must keep its parent and its current selection.
    static func consumeWindowHotkey(
        _ window: NSWindow?,
        atDestination: Bool = true,
        editingTarget: Bool = false,
        appIsActive: Bool,
        hasModalWindow: Bool
    ) -> Bool {
        if hasModalWindow || window?.attachedSheet != nil { return true }
        guard let window, appIsActive, window.isKeyWindow,
              window.isVisible, !window.isMiniaturized else { return false }
        // Re-selecting Notes would reset the active editor to the overview.
        if editingTarget { return true }
        guard atDestination else { return false }
        window.performClose(nil)
        return true
    }

    private func openHistoryFromIsland() -> HistoryStripMode {
        captureAndValidatePasteTargetForHistory()
        return historyInteraction?.rememberedFilter() ?? .clipboard
    }

    /// Copies the clicked row, or every marked row as one pasteboard. Either
    /// way the copy is suppressed from clipboard history: it is History's own.
    private func copyHistoryCardsFromIsland(_ cards: [HistoryStripCard]) {
        guard let assets = assetsDirectory, !cards.isEmpty else { return }
        let result = HistoryPasteboardWriter.writeAll(
            HistoryPastePlan.groups(for: cards), to: .general, assetsDirectory: assets
        )
        switch result {
        case .written(let receipt):
            ClipboardSuppression.shared.suppressThrough(changeCount: receipt.changeCount)
            copiedToastController?.show()
        case .failed(let cleared):
            if let cleared { ClipboardSuppression.shared.suppressThrough(changeCount: cleared) }
        case .nothing: break
        }
    }

    private func pasteHistoryCardsFromIsland(_ cards: [HistoryStripCard]) {
        guard let target = historyInteraction?.target,
              let assets = assetsDirectory, !cards.isEmpty else { return }
        let engine = autoPasteEngine
        let held = HistoryHotkeyRouting.heldDropModifiers
        Task { @MainActor in
            await HistoryMultiPaster.paste(
                cards, into: target, using: engine, pasteboard: .general,
                assetsDirectory: assets, suppression: .shared, heldDropModifiers: held
            ) {
                await LocalNotificationHub.shared.receive(LocalNotificationEvent(
                    id: UUID().uuidString, source: "builtin.history", sourceName: "History",
                    title: "Couldn’t paste multiple items",
                    body: "Can’t preserve the clipboard right now. Try again later.",
                    link: nil, timestamp: Date()
                ))
            }
        }
    }

    /// Capture before presenting the panel. The hint and the action use
    /// the same recipient, even if Drop takes a new snapshot later.
    private func captureAndValidatePasteTargetForHistory() {
        autoPasteEngine.rememberTargetBeforeRecording()
        guard var target = autoPasteEngine.currentTarget(),
              let application = NSRunningApplication(processIdentifier: target.pid),
              PasteTargetValidator.appHasFocusedTextInput(
                  pid: target.pid, bundleIdentifier: application.bundleIdentifier
              ) else {
            historyInteraction?.target = nil
            return
        }
        target.returnedField = HistoryFocus.capture(application)
        historyInteraction?.target = target
    }

    // MARK: - Capability reconciliation

    /// Pure, testable decision: given the current flag values and whether the
    /// agent monitor is already armed, compute what should change. All branching
    /// lives here so tests cover every path without wiring up AppDelegate.
    struct CapabilityReconcileDecision: Equatable {
        let armMonitor: Bool
        let disarmMonitor: Bool
        let startMeetings: Bool
        let stopMeetings: Bool
    }

    nonisolated static func reconcileDecision(
        agent _: Bool,
        google _: Bool,
        meetings: Bool,
        monitorArmed: Bool
    ) -> CapabilityReconcileDecision {
        // Keep the lightweight gesture monitor alive after both capabilities
        // are switched off. R-Cmd can then open Settings > Other (Agent) and explain
        // how to re-enable Agent instead of becoming a silent no-op.
        let needMonitor = true
        return CapabilityReconcileDecision(
            armMonitor: needMonitor && !monitorArmed,
            disarmMonitor: !needMonitor && monitorArmed,
            startMeetings: meetings,
            stopMeetings: !meetings
        )
    }

    /// Effectful applier: reads live flags, computes the decision, and applies
    /// it by calling the existing arm/disarm/start/stop entry points.
    @MainActor private func reconcileCapabilities() {
        if !UserPreferencesCache.shared.currentAgentEnabled {
            AgentLiveSession.shared.stop()
            AgentWorkspace.installed?.clear()
        }
        let d = Self.reconcileDecision(
            agent: UserPreferencesCache.shared.currentAgentEnabled,
            google: UserPreferencesCache.shared.currentGoogleEnabled,
            meetings: UserPreferencesCache.shared.currentMeetingsEnabled,
            monitorArmed: agentController != nil)
        if d.disarmMonitor {
            agentController?.stop()
            agentController = nil
            googleSearchController = nil
        }
        if d.armMonitor { startAgentIfEnabled() }
        if d.startMeetings { AppState.shared.meetingsCoordinator?.start() }
        if d.stopMeetings { AppState.shared.meetingsCoordinator?.stop() }
    }

    private func startAgentIfEnabled() {
        guard AgentFeatureGate.isEnabled,
              agentController == nil else { return }
        let nativeProvider = NativeAgentProvider(showPanel: { [weak self] destination in
            guard let self else { return .unavailable }
            return try await self.showAgentPanel(AgentPanelTarget(destination))
        })
        // ONE shared response store backs both the controller's agent stream
        // and the island flow store the answer panel renders from. Building
        // the flow store here (not letting the controller mint its own) lets
        // us hand the SAME instance to the island panel and the controller —
        // a second instance would leave the panel rendering a dead store.
        let responseStore = AskResponseStore()
        let islandFlow = IslandAgentFlowStore(responseStore: responseStore)
        let agentController = AgentController(
            resolveProvider: {
                // A former CLI choice requires explicit setup before any API request.
                // WHY: .project-docs/decisions/2026-12-23-native-only-agent.md
                guard AgentProviderStore.shared.activeProvider == .native,
                      AgentSettingsStore.shared.canRunNativeAgent(keys: ProviderKeyStore()) else { return nil }
                return nativeProvider
            },
            audioTranscriber: BatchAgentAudioTranscriber(batch: agentBatchTranscriber),
            responseStore: responseStore,
            chatStackStore: chatStackStore,
            // Stage 2 capability gate: read the live flag on every gesture so
            // changes in Settings take effect without restarting the controller.
            agentEnabled: { UserPreferencesCache.shared.currentAgentEnabled },
            onAgentSetupRequired: { [weak self] in
                if AgentProviderStore.shared.activeProvider == nil ||
                    !AgentSettingsStore.shared.canRunNativeAgent(keys: ProviderKeyStore()) {
                    self?.openSettingsWindow(tab: .agentMode, feature: .agent)
                } else {
                    self?.openSettingsWindow(tab: .agentMode)
                }
            },
            streamingVoiceEnabled: AgentFeatureGate.streamingVoiceEnabled,
            agentVoiceStreamFactory: { [weak self] in
                guard let self else { return nil }
                // resilient: false — agent-voice must never resolve .degraded
                // (the handler ignores it, silently dropping dictation).
                return try await self.makeStreamingSession(feature: .agentVoice, resilient: false)
            },
            onVoiceSetupRequired: { [weak self] reason in
                self?.openSettingsWindow(tab: .apiAndModels, feature: reason.feature)
            },
            islandAgentFlow: islandFlow,
            // The island answer panel renders its useful-links chip from this
            // exact selection instance — share it so the hotkey controller's
            // index moves the on-screen chip.
            agentLinksSelection: IslandPanel.shared.agentLinksSelection,
            escapeCloseHotkeyFactory: { [liveEditEscape] in liveEditEscape }
        )
        self.agentController = agentController
        AgentLiveSession.shared.install(agentController)
        // To-do's Ask agent opens the same field a Right Command tap opens.
        // WHY: .project-docs/decisions/2026-11-30-smart-todo.md
        TodoAgentContext.shared.openComposer = { [weak agentController] in agentController?.openTextComposer() ?? false }
        TodoAgentContext.shared.observe(appState: .shared, store: .shared)
        // To-do's check of the user's services: off until switched on in
        // Settings → Features → To-do.
        // WHY: .project-docs/decisions/2026-11-30-todo-connectors.md
        TodoCheckRunner.shared.busy = { TodoCheckRunner.liveBusy(appState: .shared) }
        TodoCheckRunner.shared.start()
        // Only To-do needs the Codex catalog for its selected model's low effort setting.
        let connectors = TodoConnectorsStore.shared
        if connectors.enabled, connectors.harness == .codex, connectors.model != nil, !connectors.chosen.isEmpty {
            Task { await AgentSettingsStore.shared.refreshCodexCatalog() }
        }
        // GoogleSearchController shares the same streaming session factory as
        // the agent. Retained on the delegate so it lives as long as
        // `agentController`.
        let googleSearchController = GoogleSearchController(
            preferences: .shared,
            voiceSessionFactory: { [weak self] in
                guard let self else { return nil }
                // resilient: false — Google-search must never resolve .degraded
                // (the handler ignores it, silently dropping dictation).
                return await Self.googleVoiceSession {
                    try await self.makeStreamingSession(feature: .voiceSearch, resilient: false)
                } onSetupRequired: { reason in
                    self.openSettingsWindow(tab: .apiAndModels, feature: reason.feature)
                }
            },
            // Bridge live partials into the same island wing the agent uses
            // (Google rides the agent flow store via activeSourceIsGoogle).
            onTranscript: { IslandPanel.shared.agentFlow.transcriptUpdated($0) },
            onVoiceRecordingChanged: { [weak self] recording in
                self?.agentController?.googleVoiceRecordingChanged(recording) { [weak self] in
                    self?.googleSearchController?.handleCancel()
                }
            }
        )
        googleSearchController.onRecognitionFailure = { [weak self, weak googleSearchController] error, audio, partial, destination in
            let item = ModelRecovery.voice(.voiceSearch, error: error, audio: audio, partial: partial,
                destination: destination) { [weak googleSearchController] in
                    googleSearchController?.handleHoldStart()
                }
            item.alternate = ("Type search", { [weak self] in
                guard let self, UserPreferencesCache.shared.currentGoogleEnabled else { return }
                self.agentController?.startGoogleTextInputUI()
                self.islandAgentFlowForGoogle()?.setActiveSourceIsGoogle(true)
                ModelRecoveryCenter.shared.collapsed = true
            })
            ModelRecoveryCenter.shared.offer(item)
        }
        self.googleSearchController = googleSearchController
        // Connect the island surfaces to the live store + action handlers so
        // the agent flow renders in the island instead of the orb panels.
        IslandPanel.shared.installAgentFlow(islandFlow)
        islandFlow.bindDropEditHint(session: dropEdit, hotkeys: .shared)
        IslandPanel.shared.installAgentActions(
            submitText: { [weak agentController] text, files in
                agentController?.submitIslandText(text, attachments: files)
            },
            cancelFlow: { [weak agentController] in
                agentController?.cancelAgentFlowFromIsland()
            }
        )
        agentController.start(googleCallbacks: makeGoogleCallbacks())
    }

    /// The controller owns the recording UI. Here the missing speech
    /// configuration takes the user to the affected row just as Drop does.
    @MainActor
    static func googleVoiceSession(
        make: () async throws -> any StreamingSessionRunning,
        onSetupRequired: (FeatureRouteError) -> Void
    ) async -> (any StreamingSessionRunning)? {
        do { return try await make() }
        catch StreamingSessionSetupError.byokMisconfigured(let reason) {
            if !Task.isCancelled { onSetupRequired(reason) }
            return nil
        } catch { return nil }
    }

    /// Build the R-Option Google-search gesture callbacks.
    /// Uses weak references to both controllers so they can be passed to
    /// `AgentController.start(googleCallbacks:)` at any call site — including
    /// the monitor-reinstall path after Accessibility loss — without creating
    /// retain cycles. Returns `.noOp` when `googleSearchController` has not
    /// yet been created (before `startAgentIfEnabled` runs).
    private func makeGoogleCallbacks() -> AgentController.GoogleCallbacks {
        guard let googleSearchController else { return .noOp }
        var callbacks = AgentController.GoogleCallbacks()
        // R-Option tap -> toggle the Google composer (open, or close if the
        // Google composer is already open — mirrors the agent `handleTap`
        // toggle).
        // WHY: docs/decisions/2026-06-18-right-option-google-search.md
        callbacks.onTextTap = Self.gatedGoogleCallback(
            isEnabled: { UserPreferencesCache.shared.currentGoogleEnabled }
        ) { [weak self] in
            HotkeyRecordingCapture.enqueueAction {
                guard let self, UserPreferencesCache.shared.currentGoogleEnabled else { return }
                let flow = self.islandAgentFlowForGoogle()
                // Toggle-CLOSE: only when the OPEN composer is the GOOGLE one.
                // `isTextComposerOpen` (state == .textInput && textInputActive)
                // is also true for an agent composer, so pair it with
                // `activeSourceIsGoogle` — together they read "an open text
                // composer that is the Google one." Never close an agent
                // composer from the Google gesture.
                if self.agentController?.isTextComposerOpen == true,
                   flow?.activeSourceIsGoogle == true {
                    flow?.setActiveSourceIsGoogle(false)
                    self.agentController?.endGoogleUI()
                    return
                }
                // Toggle-OPEN. ORDER MATTERS: drive the phase to
                // .textInputActive FIRST, then set the flag.
                // `startGoogleTextInputUI()` drives the phase via
                // `setAgentPhase`, which synchronously runs the flow store's
                // `agentPhaseChanged`, whose `.textInputActive` branch resets
                // `activeSourceIsGoogle = false` (the agent-composer leak
                // guard). Setting the flag AFTER that survives until submit;
                // setting it before would be cleared by that reset and route
                // Return to the agent.
                self.agentController?.startGoogleTextInputUI()
                flow?.setActiveSourceIsGoogle(true)
            }
        }
        // Toggle and Hold share one voice session and the same UI lifetime.
        callbacks.onVoiceTap = Self.gatedGoogleCallback(
            isEnabled: { UserPreferencesCache.shared.currentGoogleEnabled }
        ) { [weak googleSearchController] in
            HotkeyRecordingCapture.enqueueAction { await googleSearchController?.handleVoiceTap() }
        }
        callbacks.onHoldStart = Self.gatedGoogleCallback(
            isEnabled: { UserPreferencesCache.shared.currentGoogleEnabled }
        ) { [weak googleSearchController] in
            HotkeyRecordingCapture.enqueueAction { googleSearchController?.handleHoldStart() }
        }
        // Disabling Google can race a release. Allow teardown even when
        // starting another session is already disabled.
        callbacks.onHoldEnd = { [weak googleSearchController] in
            Task { @MainActor in await googleSearchController?.handleHoldEnd() }
        }
        callbacks.onCancel = { [weak googleSearchController] in
            Task { @MainActor in googleSearchController?.handleCancel() }
        }
        callbacks.onTextSubmit = Self.gatedGoogleCallbackWithArg(
            isEnabled: { UserPreferencesCache.shared.currentGoogleEnabled }
        ) { [weak self, weak googleSearchController] text in
            Task { @MainActor in
                googleSearchController?.submitText(text)
                guard let self else { return }
                self.islandAgentFlowForGoogle()?.setActiveSourceIsGoogle(false)
                self.agentController?.endGoogleUI()
            }
        }
        return callbacks
    }

    /// Wraps a no-argument Google-gesture callback so it no-ops unless
    /// `isEnabled()` returns true at call time.
    /// Read-on-use: the flag is checked at gesture time, so a capability toggle
    /// takes effect immediately without re-arming the monitor.
    /// `internal` (not private) so unit tests can call it directly.
    nonisolated static func gatedGoogleCallback(
        isEnabled: @escaping () -> Bool,
        _ body: @escaping () -> Void
    ) -> () -> Void {
        return { if isEnabled() { body() } }
    }

    /// Wraps a single-argument Google-gesture callback (e.g. `onTextSubmit`)
    /// so it no-ops unless `isEnabled()` returns true at call time.
    nonisolated static func gatedGoogleCallbackWithArg<T>(
        isEnabled: @escaping () -> Bool,
        _ body: @escaping (T) -> Void
    ) -> (T) -> Void {
        return { arg in if isEnabled() { body(arg) } }
    }

    /// Returns the island flow store used by the Google path.
    /// `AgentController` holds the store internally; reach it via the shared
    /// `IslandPanel` instance (which was given the same store in
    /// `installAgentFlow`). Returns nil before the panel is wired.
    private func islandAgentFlowForGoogle() -> IslandAgentFlowStore? {
        IslandPanel.shared.agentFlow
    }

    // MARK: - Hotkey orchestration

    /// Pure-function routing decision driven by current phase + cached
    /// user mode + presence of an in-flight streaming session. Extracted
    /// from the drop hotkey handlers so the mode-routing logic can be unit-tested
    /// without instantiating `NSApplication` (see
    /// `AppDelegateDropFlowRouteTests`).
    ///
    /// Routing rules:
    ///   - `.idle` (either mode) → open a streaming session. Fast and
    ///     smart share the live streaming pipeline; mode only decides
    ///     whether the cleanup LLM runs after the stop, so both route the
    ///     same way.
    ///   - `.recording` + session in flight → finalize streaming (stop
    ///     wins over mode — the user could flip mode between start/stop
    ///     and we MUST resolve the open WS regardless)
    ///   - `.recording` + no session → finalize the recorder (fallback
    ///     path when a run did not open a streaming session)
    ///   - `.transcribing` + streaming setup in progress (no session yet) →
    ///     record a pending stop (Task 7c): the user released/tapped while we
    ///     were still building the session, so remember it and finalize when
    ///     the session reaches `.recording`. Without this the stop is dropped
    ///     and the mic records indefinitely.
    ///   - any other in-flight phase (transcribing-after-stop / verifying /
    ///     inserting) → no-op
    static func dropFlowRoute(
        phase: AppPhase,
        mode: TranscriptionMode,
        hasStreamingSession: Bool,
        isStreamingSetupInProgress: Bool = false
    ) -> DropFlowRoute {
        switch phase {
        case .idle:
            // Both modes use the live streaming pipeline. The fast/smart
            // distinction only decides whether the transcript runs through
            // the cleanup LLM after the stop. Kept as an exhaustive switch
            // so a future third mode forces an explicit routing decision.
            switch mode {
            case .fast, .smart: return .startStreamingSession
            }
        case .recording:
            return hasStreamingSession
                ? .stopStreamingSession
                : .stopRecordingAndTranscribe
        case .transcribing:
            // `.transcribing` is ambiguous: it covers (1) streaming session
            // setup in flight, (2) post-stop wait for the provider's terminal
            // frame, and (3) batch/HTTP transcription. Only (1) — setup in
            // progress with no session yet — should remember a stop. (2) has
            // a session (stop already in flight) and (3) is the recorder
            // path; both stay no-ops.
            if isStreamingSetupInProgress, !hasStreamingSession {
                return .recordPendingStop
            }
            return .noop
        case .verifying, .inserting:
            return .noop
        case .finishing:
            // Resilient-Drop batch recovery IN FLIGHT (Task 7, `.degraded`
            // path). A Drop press is a no-op like the other in-flight phases —
            // interrupting recovery would strand the retained audio.
            return .noop
        case .deliveryFailed:
            // WHY: docs/decisions/2026-06-24-deliveryfailed-escapable-and-retry-robust.md
            // TERMINAL total-offline state (Task 7). Unlike the in-flight
            // phases this is ESCAPABLE: a Drop press abandons the failed take
            // (discarding its retained retry audio) and starts a FRESH
            // recording, so the user is never trapped in a roach-motel. The
            // manual Retry pill stays the way to RECOVER the prior take instead.
            return .discardFailedTakeAndStart
        }
    }

    static func dropHotkeyPressedRoute(
        gesture: HotkeyGesture,
        phase: AppPhase,
        mode: TranscriptionMode,
        hasStreamingSession: Bool,
        isStreamingSetupInProgress: Bool = false
    ) -> DropFlowRoute {
        switch gesture {
        case .tap:
            // Tap-tap flow: the *press* both starts and stops. A press during
            // streaming setup is therefore a stop intent → defer to
            // `dropFlowRoute`, which records a pending stop.
            return dropFlowRoute(
                phase: phase,
                mode: mode,
                hasStreamingSession: hasStreamingSession,
                isStreamingSetupInProgress: isStreamingSetupInProgress
            )
        case .hold:
            // Hold flow: the *press* only ever starts; the *release* stops
            // (handled in `dropHotkeyReleasedRoute`). A press in an in-flight
            // phase is the same hold still down, never a stop → no-op. The two
            // start-able phases are `.idle` (fresh turn) and the TERMINAL
            // `.deliveryFailed` (abandon the failed take + start fresh — see
            // `dropFlowRoute`); every other phase stays a no-op.
            guard phase == .idle || phase == .deliveryFailed else { return .noop }
            return dropFlowRoute(
                phase: phase,
                mode: mode,
                hasStreamingSession: hasStreamingSession,
                isStreamingSetupInProgress: isStreamingSetupInProgress
            )
        }
    }

    static func dropHotkeyReleasedRoute(
        gesture: HotkeyGesture,
        phase: AppPhase,
        hasStreamingSession: Bool,
        isStreamingSetupInProgress: Bool = false
    ) -> DropFlowRoute {
        guard gesture == .hold else { return .noop }
        switch phase {
        case .recording:
            return hasStreamingSession ? .stopStreamingSession : .stopRecordingAndTranscribe
        case .transcribing:
            // Release landed during streaming setup (session still being
            // built): remember the stop so the session finalizes the moment
            // it reaches .recording. Before Task 7c this required
            // phase==.recording and dropped the release, leaving the mic
            // recording indefinitely.
            if isStreamingSetupInProgress, !hasStreamingSession {
                return .recordPendingStop
            }
            return .noop
        default:
            return .noop
        }
    }

    /// Pure routing for the 10-minute max-hold cap. At the cap we finalize
    /// EXACTLY as a recording-phase release: whichever capture is live is
    /// stopped and transcribed so the text is pasted — never discarded. Any
    /// non-`.recording` phase is a no-op (the turn already finalized via a real
    /// release, or never started), which also makes the cap idempotent when a
    /// real release races the timer. Gesture-AGNOSTIC on purpose: the cap
    /// applies to hold AND toggle Drop, so — unlike `dropHotkeyReleasedRoute` —
    /// it does not gate on `.hold`.
    static func dropMaxHoldRoute(phase: AppPhase, hasStreamingSession: Bool) -> DropFlowRoute {
        guard phase == .recording else { return .noop }
        return hasStreamingSession ? .stopStreamingSession : .stopRecordingAndTranscribe
    }

    /// Escape discards a pending or active hold-Space capture without
    /// producing a transcript. A take already stopped is left to finish.
    static func dropHotkeyCancelRoute(
        phase: AppPhase,
        hasStreamingSession: Bool,
        isStreamingSetupInProgress: Bool = false
    ) -> DropCancelRoute {
        if phase == .transcribing, isStreamingSetupInProgress, !hasStreamingSession {
            return .cancelStreamingSession
        }
        guard phase == .recording else { return .noop }
        return hasStreamingSession ? .cancelStreamingSession : .cancelRecording
    }

    // MARK: - Drop auto-stop

    /// Whether the press that produced `route` starts a take that ends by
    /// itself. Only a Toggle shortcut (a hold ends on release), only a start,
    /// and only on a route whose provider sends words while the user speaks:
    /// a self-hosted OpenAI-realtime server transcribes after a commit, and a
    /// turn-based OpenAI model only after a pause, so the five seconds
    /// without words would end a take whose first sentence is long.
    /// WHY: .project-docs/decisions/2026-11-22-openai-speech-provider.md
    static func dropPressStartsAutoStopTake(
        enabled: Bool, gesture: HotkeyGesture, route: DropFlowRoute, speechRoute: FeatureRoute?
    ) -> Bool {
        guard enabled, gesture == .tap, DropHotkeyRecovery.requiresStartPermission(route) else { return false }
        if let speechRoute, case .server = speechRoute.account { return false }
        if let speechRoute, speechRoute.account == .openAI,
           !ModelRegistry.openAIStreamsWithinTurn(speechRoute.model) { return false }
        return true
    }

    private func endDropAutoStop() {
        dropAutoStopTakeActive = false
        dropAutoStopWatch.reset()
        dropAutoStopTask?.cancel()
        dropAutoStopTask = nil
    }

    /// Meter levels covering one 200 ms poll of the watcher, with one to spare.
    private static let dropAutoStopLevelsPerPoll = 7

    /// Watches an auto-stop take and stops it when the speaker has finished.
    /// A second press of the shortcut stops it sooner through the normal
    /// toggle route; this loop then sees the stop and leaves.
    private func watchDropAutoStopTake() {
        dropAutoStopTask?.cancel()
        dropAutoStopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self, self.dropAutoStopTakeActive else { return }
                let phase = AppState.shared.phase
                // The take resolved, failed or was cancelled.
                if phase == .idle || phase == .deliveryFailed { return }
                // Session setup, or a stop already under way.
                guard phase == .recording, !self.streamingStopRequested else { continue }
                // The clock starts when recording does, not during setup; a
                // transcript that arrived before this poll already started it.
                let now = ProcessInfo.processInfo.systemUptime
                // The levels published since the previous poll (30 per second).
                if let loudest = AppState.shared.audioLevels.suffix(Self.dropAutoStopLevelsPerPoll).max() {
                    self.dropAutoStopWatch.microphoneLevel(loudest, now: now)
                }
                guard self.dropAutoStopWatch.decision(now: now) == .finish else { continue }
                // Always an ordinary stop, never a cancel. With no words the
                // delivery ladder pastes nothing; if the connection dropped
                // before the first word the stop still recovers the retained
                // audio; after a failed connection it stops the batch recorder.
                self.handleDropHotkeyRoute(AppDelegate.dropMaxHoldRoute(
                    phase: AppState.shared.phase,
                    hasStreamingSession: self.streamingSession != nil
                ))
                return
            }
        }
    }

    private func onDropHotkeyPressed() {
        registerIslandHotkeyActivity()
        let gesture = HotkeyPreferences.shared.configuration.normalizedDropGesture
        let mode = UserPreferencesCache.shared.currentMode
        let route = AppDelegate.dropHotkeyPressedRoute(
            gesture: gesture,
            phase: AppState.shared.phase,
            mode: mode,
            hasStreamingSession: streamingSession != nil,
            isStreamingSetupInProgress: streamingSetupInProgress
        )
        dropAutoStopStartPending = AppDelegate.dropPressStartsAutoStopTake(
            enabled: DropAutoStopPreferences.shared.isEnabled,
            gesture: gesture,
            route: route,
            speechRoute: AIRoutingStore.shared.route(for: .drop(mode))
        )
        handleDropHotkeyRoute(route)
        dropAutoStopStartPending = false
        if dropAutoStopTakeActive, AppState.shared.phase != .idle { watchDropAutoStopTake() }
    }

    private func onDropHotkeyReleased() {
        let route = AppDelegate.dropHotkeyReleasedRoute(
            gesture: HotkeyPreferences.shared.configuration.normalizedDropGesture,
            phase: AppState.shared.phase,
            hasStreamingSession: streamingSession != nil,
            isStreamingSetupInProgress: streamingSetupInProgress
        )
        handleDropHotkeyRoute(route)
    }

    /// Escape cancels a held Drop or an active Toggle Edit. A live
    /// replacement can be restored only in the same verified editor.
    private func onDropHotkeyCancelled() {
        let route = AppDelegate.dropHotkeyCancelRoute(
            phase: AppState.shared.phase,
            hasStreamingSession: streamingSession != nil,
            isStreamingSetupInProgress: streamingSetupInProgress
        )
        switch route {
        case .cancelStreamingSession:
            cancelDropRecording(streaming: true)
        case .cancelRecording:
            cancelDropRecording(streaming: false)
        case .noop:
            break
        }
    }

    private func cancelDropRecording(streaming: Bool) {
        os_log("drop gesture cancelled streaming=%{public}@", log: Self.log, type: .info, streaming ? "true" : "false")
        DropTake.shared.invalidate()
        if streaming {
            cancelStreamingSessionIfNeeded()
        } else {
            recorder.cancel()
        }
        if let liveEdit {
            disarmEditEscape()
            liveEdit.cancel()
            let generation = streamingSetupGeneration
            AppState.shared.phase = .inserting
            Task { [weak self] in
                let restored = await liveEdit.cancelAndRestore { [weak self] in
                    self?.streamingSetupGeneration == generation && self?.liveEdit === liveEdit
                }
                guard let self, generation == self.streamingSetupGeneration else { return }
                if !restored {
                    let notice = LocalNotificationEvent(
                        id: UUID().uuidString, source: "builtin.drop", sourceName: "Drop",
                        title: "Check the last edit", body: "Couldn’t restore the original draft safely.",
                        link: nil, timestamp: Date()
                    )
                    Task { await LocalNotificationHub.shared.receive(notice) }
                }
                self.failDropTurnTelemetry(reason: "user_cancelled")
                AppState.shared.phase = .idle
            }
            return
        }
        failDropTurnTelemetry(reason: "user_cancelled")
        AppState.shared.phase = .idle
    }

    private var microphoneRequestInFlight = false

    /// The first press on a Mac that never answered the microphone question
    /// asks it and records nothing: the next press dictates. Before, the
    /// system dialog opened while the user was already speaking.
    // WHY: .project-docs/decisions/2026-11-21-first-launch-onboarding.md
    private func askMicrophoneBeforeFirstTake() {
        guard !microphoneRequestInFlight else { return }
        microphoneRequestInFlight = true
        Task { @MainActor [weak self] in
            _ = await PermissionsHelper.requestMicrophone()
            self?.microphoneRequestInFlight = false
            self?.refreshRuntimePermissions()
        }
    }

    private func rememberDropTarget() {
        let start = ContinuousClock.now
        autoPasteEngine.rememberDropTarget(returningTo: settingsWindowController?.pendingDropRecipient)
        dropEdit.begin(recipient: autoPasteEngine.hasLocalDropTarget ? nil : autoPasteEngine.dropRecipient, at: start)
        AppState.shared.dropTargetsHoverEditor = autoPasteEngine.hasLocalDropTarget && DropLocalEditor.keyWindow is IslandPanel
    }

    private func handleDropHotkeyRoute(_ route: DropFlowRoute) {
        if DropHotkeyRecovery.requiresStartPermission(route) {
            // Never put this check on stop/finalize/release routes.
            switch DropHotkeyRecovery.startGate(PermissionsHelper.snapshot()) {
            case .proceed:
                break
            case .explain:
                explainMissingDropPermission()
                return
            case .askMicrophone:
                askMicrophoneBeforeFirstTake()
                return
            }
        }
        // Escaping a parked total-offline take must ALWAYS clear the banner.
        if route == .discardFailedTakeAndStart {
            discardPendingRetry()
            AppState.shared.phase = .idle
        }

        switch route {
        case .discardFailedTakeAndStart:
            // The parked take was already discarded + the phase idled above;
            // just run the normal start path below.
            fallthrough
        case .startStreamingSession:
            // Capture the target app BEFORE any panel shows / state mutation —
            // friend's section 5: activating any UI before this captures the
            // wrong target. (FloatingDotPanel is non-activating today, so this
            // is belt-and-suspenders, but it is the contract the engine
            // documents.)
            rememberDropTarget()
            startDropTurnTelemetry()
            startDropVoiceCapture()
        case .startRecording:
            rememberDropTarget()
            startDropTurnTelemetry()
            startRecording()
        case .stopStreamingSession:
            stopStreamingSession()
        case .stopRecordingAndTranscribe:
            stopRecordingAndTranscribe()
        case .recordPendingStop:
            // The user released / tapped-stop while the session was still
            // being built. Remember it; `startStreamingSession()` applies it
            // the instant the session reaches `.recording` (see Task 7c).
            stopEditRecording()
            streamingPendingStop = true
            os_log(
                "drop: stop arrived during streaming setup; deferring finalize",
                log: Self.log, type: .info
            )
        case .noop:
            break
        }
    }

    private func startDropVoiceCapture() {
        // Only fall back to the recorder if streaming capture cannot start.
        startStreamingSession()
    }

    /// Drop-path turn diagnostics. The active turn's `DropTurnTrace` (nil
    /// between turns) doubles as the "turn in flight" guard the old
    /// `dropTurnStarted`/`dropTurnTerminated` bools provided: created at start,
    /// cleared on the single terminal emit. Carries a real `turn_id` now (was
    /// hardcoded `"pending"`) so a turn's started/completed/failed events
    /// correlate, plus a phase timeline to localise where a turn stalls.
    private var dropTurnTrace: DropTurnTrace?
    /// Fires if a turn never reaches a terminal event — the infinite-hang case
    /// that otherwise emits NOTHING (only an orphaned `voice_turn_started`,
    /// because `run()` never returns so `handleStreamingResult` never runs).
    /// Reports `last_phase` so we learn WHERE it stalled. Diagnostic only.
    private var dropTurnWatchdog: Task<Void, Never>?
    /// Hard recording-length cap. When it fires the Drop auto-finalizes through
    /// the normal stop→transcribe→paste path so a long dictation is pasted, not
    /// lost. Cancelled in `endDropTurn`, so a normal finish before the cap
    /// pre-empts it. WHY: docs/decisions/2026-06-22-drop-10min-cap-autostop.md
    private var dropMaxHoldTimer: Task<Void, Never>?
    /// Holds a ProcessInfo activity assertion for the lifetime of the turn so
    /// App Nap cannot throttle the watchdog timers while the app is backgrounded.
    private let dropActivity = DropActivityGuard()
    /// Hard cap on a single Drop recording (hold OR toggle). At the cap the turn
    /// auto-finalizes via `dropMaxHoldRoute`. 10 min is a client-side max-hold
    /// cap: long enough for any real dictation, short enough that a forgotten
    /// hold cannot keep a realtime STT session open indefinitely.
    private static let dropMaxHoldTimeout: Duration = .seconds(600)
    /// Set beyond the max hold PLUS the longest finalize (the session's own
    /// ~10 s post-stop watchdog + paste) so the diagnostic turn-watchdog fires
    /// ONLY for true hangs and never preempts a legitimate long hold (≤10 min)
    /// or its terminal.
    private static let dropTurnWatchdogTimeout: Duration = .seconds(640)

    private func startDropTurnTelemetry() {
        // The speech route stays fixed even if the user switches text processing.
        let mode = UserPreferencesCache.shared.currentMode
        DropTake.shared.begin(mode: mode, route: AIRoutingStore.shared.route(for: .drop(mode)))
        // Decided here for every take: one that follows an auto-stop take
        // never inherits its mode.
        endDropAutoStop()
        dropAutoStopTakeActive = dropAutoStopStartPending
        AppState.shared.dropDeliveryFailureMessage = nil
        pendingDropProviderFailure = nil
        pendingDropFailure = nil
        dropBatchFailed = false
        lastDropPartial = ""
        // `rememberDropTarget()` ran just before: the take's own target.
        dropLiveTake = dropLiveFeed.beginTake(target: autoPasteEngine.currentDropTarget().pid)
        AdaptiveDictation.shared.takeStarted(targetPID: autoPasteEngine.currentDropTarget().pid)
        let trace = DropTurnTrace()
        dropTurnTrace = trace
        dropActivity.begin(reason: "drop voice turn")
        armDropTurnWatchdog(for: trace)
        armDropMaxHoldTimer(for: trace)
        os_log("drop turn %{public}@ started mode=%{public}@", log: Self.log, type: .info, trace.turnId, mode.rawValue)
    }

    private func completeDropTurnTelemetry() {
        guard let trace = endDropTurn() else { return }
        trace.mark(.done)
        os_log(
            "drop turn %{public}@ completed last_phase=%{public}@ finishing_ms=%{public}d resolving_ms=%{public}d release_to_done_ms=%{public}d",
            log: Self.log, type: .default, trace.turnId, trace.lastPhase.label,
            trace.durationMs(from: .stopRequested, to: .resolving) ?? -1,
            trace.durationMs(from: .resolving, to: .done) ?? -1,
            trace.durationMs(from: .stopRequested, to: .done) ?? -1
        )
    }

    private func failDropTurnTelemetry(reason: String) {
        AdaptiveDictation.shared.notDelivered()
        if dropEdit.hasRepeat {
            if DropTake.shared.pendingRetry != nil { dropEdit.pauseForRetry() }
            else { dropEdit.reset() }
        }
        guard let trace = endDropTurn() else { return }
        os_log(
            "drop turn %{public}@ failed reason=%{public}@ last_phase=%{public}@",
            log: Self.log, type: .error, trace.turnId, reason, trace.lastPhase.label
        )
    }

    /// Tears down the in-flight turn's diagnostics exactly once: cancels the
    /// watchdog and clears the trace, returning it for the terminal emit.
    /// Returns nil when no turn is in flight (already terminated) — the guard
    /// that prevents a double terminal emit.
    private func endDropTurn() -> DropTurnTrace? {
        // Pasted, failed, cancelled or parked for retry: no client sees its
        // words, also when the diagnostic watchdog already dropped the trace.
        retireLiveEdit()
        dropLiveFeed.endTake()
        guard let trace = dropTurnTrace else { return nil }
        dropTurnWatchdog?.cancel()
        dropTurnWatchdog = nil
        dropMaxHoldTimer?.cancel()
        dropMaxHoldTimer = nil
        dropTurnTrace = nil
        dropActivity.end()
        return trace
    }

    private func armDropTurnWatchdog(for trace: DropTurnTrace) {
        dropTurnWatchdog?.cancel()
        dropTurnWatchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.dropTurnWatchdogTimeout)
            guard !Task.isCancelled, let self, self.dropTurnTrace === trace else { return }
            // The turn never reached a terminal event. Report where it stalled.
            // Diagnostic only: phase/flow are left untouched so the repro is
            // preserved for the follow-up fix.
            self.dropTurnTrace = nil
            self.dropActivity.end()   // release the App Nap guard (trace niled directly above for repro)
            os_log(
                "drop turn %{public}@ STUCK last_phase=%{public}@",
                log: Self.log, type: .error, trace.turnId, trace.lastPhase.label
            )
        }
    }

    /// Arms the hard recording cap. When it fires, the Drop auto-finalizes via
    /// the SAME route a recording-phase release takes (`dropMaxHoldRoute` →
    /// `handleDropHotkeyRoute`), so the captured transcript is pasted, never
    /// dropped. `endDropTurn` cancels it (release / complete / cancel all route
    /// through `endDropTurn`), so any normal finish before the cap pre-empts it.
    /// The `dropTurnTrace === trace` guard plus the `.noop` route for a
    /// non-`.recording` phase make it idempotent with a real release that races
    /// the cap: whichever flips the phase out of `.recording` first wins.
    private func armDropMaxHoldTimer(for trace: DropTurnTrace) {
        dropMaxHoldTimer?.cancel()
        dropMaxHoldTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.dropMaxHoldTimeout)
            guard !Task.isCancelled, let self, self.dropTurnTrace === trace else { return }
            let route = AppDelegate.dropMaxHoldRoute(
                phase: AppState.shared.phase,
                hasStreamingSession: self.streamingSession != nil
            )
            guard route != .noop else { return }
            os_log(
                "drop turn %{public}@ hit recording cap → auto-finalizing",
                log: Self.log, type: .info, trace.turnId
            )
            self.handleDropHotkeyRoute(route)
        }
    }

    private func startRecording() {
        do {
            try recorder.start()
            dropTurnTrace?.mark(.recording)
            if dropAutoStopTakeActive {
                dropAutoStopWatch.recordingBegan(now: ProcessInfo.processInfo.systemUptime)
            }
            AppState.shared.phase = .recording
        } catch {
            FileHandle.standardError.write(Data("✗ start recording failed: \(error)\n".utf8))
            AppState.shared.phase = .idle
        }
    }

    private func stopRecordingAndTranscribe() {
        stopEditRecording()
        dropTurnTrace?.mark(.stopRequested)
        // `AutoPasteEngine.rememberDropTarget()` ran at hotkey-down
        // time (see `onHotkey`), so the engine's captured target is the
        // authoritative source. Fall back to the live frontmost only if the
        // engine has nothing (e.g. the very first hotkey before remember runs).
        let target = autoPasteEngine.currentDropTarget()
        let targetApp = target.name
            ?? NSWorkspace.shared.frontmostApplication?.localizedName
        let targetPID = target.pid

        let wav: Data
        do {
            wav = try recorder.stop()
        } catch {
            FileHandle.standardError.write(Data("✗ stop recording failed: \(error)\n".utf8))
            // Stage 0b: recorder failed before transcribe — close the funnel.
            failDropTurnTelemetry(reason: "recorder_stop_failed")
            AppState.shared.phase = .idle
            return
        }

        // Pre-flight silence guard, same reasoning as the Agent path in
        // `AgentController.handleHoldEnd`: a quick Drop tap can produce a tiny
        // non-empty WAV containing no speech. The Drop path doesn't surface a
        // visible error UI (it falls through to `phase = .idle`), but we still
        // avoid the wasted decode and log a single line for parity with the
        // Agent path.
        let detector = AudioSilenceDetector()
        let durationSeconds = recorder.lastDurationSeconds
        let peakEnergy = recorder.peakEnergy
        switch detector.decide(durationSeconds: durationSeconds, peakEnergy: peakEnergy) {
        case .drop(let reason):
            os_log(
                "drop gesture dropped pre-transcribe reason=%{public}@ duration_ms=%{public}d peak_energy=%{public}.3f",
                log: Self.log,
                type: .info,
                reason.rawValue,
                Int(durationSeconds * 1000),
                Double(peakEnergy)
            )
            // Stage 0b: silence guard rejected — close the funnel as failure.
            failDropTurnTelemetry(reason: "silence_guard_\(reason.rawValue)")
            AppState.shared.phase = .idle
            return
        case .proceed:
            break
        }

        AppState.shared.phase = .transcribing

        // A recorder WAV is also a complete take. Keep it through a
        // failed batch or timeout just like the streaming engine's PCM.
        // WHY: docs/decisions/2026-12-21-drop-open-failure.md
        let generation = streamingSetupGeneration
        Task { @MainActor in
            guard generation == streamingSetupGeneration, !Task.isCancelled else { return }
            await recoverViaBatch(pcm: wav, targetApp: targetApp, targetPID: targetPID)
        }
    }

    // MARK: - Streaming transcription (Phase 1)

    /// Full-clear of the Task 7(c) setup-window flags. Used by every path
    /// that abandons or resolves a turn (setup failure, cancellation, result
    /// handling). The ONE intentional exception is the success site inside
    /// `startStreamingSession()`, which clears the setup flag but *consumes*
    /// (not discards) a pending stop — keep that site inline.
    private func clearStreamingSetupWindow() {
        streamingSetupInProgress = false
        streamingPendingStop = false
    }

    /// Open a direct-to-provider streaming session, mirror the
    /// async path's UI states (`phase = .recording`), and resolve to a
    /// paste in `stopStreamingSession()`. A failed connection after capture
    /// starts keeps the microphone and recovers the full take at Stop.
    private func startStreamingSession() {
        streamingStopRequested = false
        // Open the pending-stop window: a hold-release / stop-tap arriving
        // before the session is assigned must be remembered, not dropped
        // (Task 7c). Reset any stale pending stop from a prior turn.
        streamingSetupInProgress = true
        streamingPendingStop = false
        let setupGeneration = streamingSetupGeneration
        AppState.shared.phase = .transcribing
        Task { @MainActor in
            guard streamingSetupGeneration == setupGeneration, !Task.isCancelled else { return }
            let session: any StreamingSessionRunning
            do {
                // Drop is the only call site where resilient delivery is
                // enabled — agent-voice and Google-search pass resilient:false
                // so they can never resolve .degraded (their handlers ignore it,
                // which would silently drop the dictation).
                session = try await makeStreamingSession(
                    feature: DropTake.shared.feature,
                    resilient: AgentFeatureGate.resilientDropDeliveryEnabled,
                    endsOnlyByStop: dropAutoStopTakeActive
                )
            } catch {
                // Stale-turn gate: a newer turn claimed the window while we
                // were suspended — its setup will surface its own failures;
                // this task must not touch phase/flags/telemetry it no
                // longer owns.
                guard streamingSetupGeneration == setupGeneration else { return }
                // Config problem (no speech provider chosen, BYOK key
                // missing) — surface it and idle.
                clearStreamingSetupWindow()
                os_log(
                    "streaming: setup config problem (%{public}@)",
                    log: Self.log, type: .error,
                    String(describing: error)
                )
                failDropTurnTelemetry(reason: "byok_misconfigured")
                AppState.shared.phase = .idle
                // The problem is one the user fixes in Settings (no model set
                // for the feature yet, key or endpoint missing). On a fresh
                // install nothing is set, so idling silently would look like
                // a dead hotkey: open Keys & models on the failing feature's
                // row, where its key and model are one click away.
                if case StreamingSessionSetupError.byokMisconfigured(let routeError) = error {
                    if let onboarding = visibleOnboarding {
                        // The try step says Drop is not set up yet (or still
                        // downloading) instead of Settings opening over it.
                        onboarding.model.noteDropSetupFailure(routeError.feature)
                    } else {
                        openSettingsWindow(tab: .apiAndModels, feature: routeError.feature)
                    }
                }
                return
            }

            // Cancellation-during-setup guard: `pauseRuntimeForSleep()` /
            // `applicationWillTerminate` may have fired WHILE we were
            // suspended in `makeStreamingSession()`. At that
            // point `streamingSession` was still nil, so
            // `cancelStreamingSessionIfNeeded()` had no session to cancel —
            // it cleared `streamingSetupInProgress` instead. Without this
            // guard we would assign and run a brand-new session on a machine
            // that was just told to sleep — on wake it records and pastes
            // pre-sleep speech. The session-internal cancel guards can't
            // help: cancel() was never called on a session that didn't exist
            // yet.
            //
            // Two stale flavors, checked in order:
            //   1. Generation mismatch — a NEWER turn started after our
            //      cancellation (sleep set phase back to .idle; user pressed
            //      again on wake before our setup resumed). Tear down our
            //      session and touch NOTHING else: flags, phase, and
            //      telemetry belong to the new turn now.
            //   2. Same generation, flag cleared — cancelled with no
            //      successor turn. Tear down, close the turn's telemetry,
            //      park the phase at idle.
            // Both catch branches return above, so reaching this point with
            // our generation intact and the flag still set unambiguously
            // means the window is still ours.
            guard streamingSetupGeneration == setupGeneration else {
                await session.cancel()
                return
            }
            guard streamingSetupInProgress else {
                os_log(
                    "streaming: cancelled during setup window; discarding fresh session",
                    log: Self.log, type: .info
                )
                // Tear the just-built session down. Today neither variant has
                // started its engine or resumed its transport before run(),
                // but cancel() is the contract-safe teardown if a future
                // session impl opens resources in init.
                await session.cancel()
                failDropTurnTelemetry(reason: "cancelled_during_setup")
                AppState.shared.phase = .idle
                return
            }

            self.streamingSession = session
            // This session's partials belong to this take only: a late one
            // from a cancelled session can never reach a later take.
            let liveTake = dropLiveTake
            // On-device partials say whether their window has moved past the
            // start of the take; they reach the feed through that callback.
            let onDevice = session as? OnDeviceTranscriptionSession
            onDevice?.onTranscriptWindow = { [weak self] text, shifted in
                guard self?.streamingSetupGeneration == setupGeneration else { return }
                self?.liveEdit?.receive(text, shifted: shifted, now: ProcessInfo.processInfo.systemUptime)
                self?.dropLiveFeed.partial(text, take: liveTake, shifted: shifted)
            }
            // Released while the model on this Mac still loads: the island
            // says so instead of "listening…".
            // WHY: .project-docs/decisions/2026-11-28-on-device-model-preparation.md
            onDevice?.onPreparingModel = { [weak self] in
                guard let self, self.streamingSetupGeneration == setupGeneration else { return }
                IslandPanel.shared.agentFlow.dropLocalModelPreparing()
            }
            // Surface live STT partials in the island recording wing as words
            // land — the same `onTranscriptUpdate` sink the agent voice flow
            // uses (inherited via `StreamingSessionRunning:
            // AgentRealtimeVoiceSessioning`, called on `@MainActor`). The flow
            // store maps the drop phase → wing face on its own (it observes
            // `AppState.phase`), so wiring the transcript is all that's left.
            session.onTranscriptUpdate = { [weak self, usesOnDeviceWindow = onDevice != nil] text in
                guard self?.streamingSetupGeneration == setupGeneration else { return }
                // Count inbound tokens (count only — never the text) so the
                // trace can tell "the STT provider transcribed something" from "WS opened
                // but nothing arrived". First token also stamps `.firstToken`.
                self?.dropTurnTrace?.recordToken()
                self?.lastDropPartial = text
                if self?.dropAutoStopTakeActive == true {
                    // Creates the rule if the watcher has not polled yet, so
                    // words that arrive first are never counted as silence.
                    self?.dropAutoStopWatch.transcriptChanged(
                        text, now: ProcessInfo.processInfo.systemUptime
                    )
                }
                if !usesOnDeviceWindow {
                    self?.liveEdit?.receive(text, now: ProcessInfo.processInfo.systemUptime)
                    self?.dropLiveFeed.partial(text, take: liveTake)
                }
                // An allowed app showing the words in its own field keeps
                // them out of the wing; otherwise the wing gets them as before.
                // WHY: .project-docs/decisions/2026-11-24-drop-live-for-dictation-clients.md
                guard self?.dropLiveFeed.suppressesWing != true else { return }
                IslandPanel.shared.agentFlow.dropTranscriptUpdated(text)
            }
            // Close the setup window now that the session exists. From here a
            // stop routes through `.stopStreamingSession` normally.
            streamingSetupInProgress = false
            dropTurnTrace?.mark(.recording)
            if dropAutoStopTakeActive {
                dropAutoStopWatch.recordingBegan(now: ProcessInfo.processInfo.systemUptime)
            }
            AppState.shared.phase = .recording

            if !streamingPendingStop, dropEdit.hasRepeat {
                beginLiveEdit(generation: setupGeneration)
            }

            // Apply any stop the user requested DURING setup. Must happen
            // after `phase = .recording` (so `stopStreamingSession()`'s
            // `streamingSession != nil` guard holds) and before `run()`
            // resolves. `stopStreamingSession()` launches `session.stop()`
            // in a detached Task, so it returns immediately; the subsequent
            // `await session.run()` then resolves via the stop's terminal
            // frame (or its watchdog). Without this, a start-then-instant-stop
            // would record into a live mic until the user pressed again.
            if streamingPendingStop {
                streamingPendingStop = false
                os_log(
                    "drop: applying stop deferred during streaming setup",
                    log: Self.log, type: .info
                )
                stopStreamingSession()
            }

            let startedAt = Date()
            let result = await session.run()
            await handleStreamingResult(result, startedAt: startedAt, generation: setupGeneration)
        }
    }

    /// Builds the real-time transcription session for `feature` (direct to the
    /// provider of that feature's own route) through
    /// `TranscriptionSessionFactory`. Shared by the drop flow, the agent voice
    /// factory and voice search so the construction recipe has one source of
    /// truth. A thrown route error (feature Not set, key missing, bad server
    /// address or language) surfaces as `.byokMisconfigured`.
    ///
    /// `resilient` must be `true` ONLY for the Drop call site. Agent-voice and
    /// Google-search pass `false` explicitly — their result handlers treat
    /// `.degraded` as a no-op and would silently drop dictation if the flag
    /// were accidentally inherited.
    private func makeStreamingSession(
        feature: AIFeature,
        resilient: Bool = false,
        endsOnlyByStop: Bool = false
    ) async throws -> any StreamingSessionRunning {
        let factory = TranscriptionSessionFactory()
        do {
            return try factory.make(
                feature: feature,
                language: PrivacyPreferences.shared.selectedLanguage?.code,
                resilient: resilient,
                endsOnlyByStop: endsOnlyByStop
            )
        } catch let error as FeatureRouteError {
            os_log(
                "streaming: BYOK factory failed: %{public}@",
                log: Self.log, type: .error,
                String(describing: error)
            )
            throw StreamingSessionSetupError.byokMisconfigured(error)
        }
    }

    /// Tear-down hook for app termination / sleep. Fires a cancellation
    /// at the session so its receive loop returns and the URLSession
    /// task closes. No-op when no session is in flight.
    private func cancelStreamingSessionIfNeeded() {
        // Always clear the setup/pending flags, even when no session exists
        // yet: a sleep/quit during the setup window must not leave a
        // pending stop that fires against the next turn's session. The
        // in-flight setup Task observes the cleared flag after
        // `makeStreamingSession()` returns and discards its fresh session.
        clearStreamingSetupWindow()
        guard let session = streamingSession else { return }
        streamingSession = nil
        streamingStopRequested = false
        Task { @MainActor in
            await session.cancel()
        }
    }

    /// Resolve the in-flight streaming session by signalling end-of-stream.
    /// The `run()` task above is already awaiting the terminal event; it
    /// will receive it and dispatch to `handleStreamingResult`.
    private func stopStreamingSession() {
        guard let session = streamingSession else { return }
        stopEditRecording()
        streamingStopRequested = true
        dropTurnTrace?.mark(.stopRequested)
        AppState.shared.phase = .transcribing
        Task { @MainActor in
            await session.stop()
        }
    }

    /// Dispatch the resolved streaming session result back through the
    /// existing post-processing + paste pipeline so the user-visible UX
    /// for Phase 1 matches the async path.
    private func handleStreamingResult(
        _ result: StreamingSessionResult,
        startedAt: Date,
        generation: UInt64
    ) async {
        // Defense-in-depth: only the turn that still owns the streaming slot may
        // apply its result. A newer turn bumps `streamingSetupGeneration`
        // (notably one started straight off a terminal failure via
        // `.discardFailedTakeAndStart`), so a stale `session.run()` continuation
        // must NOT clear the session / overwrite the phase / close telemetry that
        // now belong to the newer turn — just drop it.
        guard Self.shouldApplyStreamingResult(
            resultGeneration: generation,
            currentGeneration: streamingSetupGeneration
        ) else {
            os_log("streaming: dropping stale result (generation superseded)", log: Self.log, type: .info)
            return
        }
        dropTurnTrace?.mark(.resolving)
        let stopRequested = streamingStopRequested
        // Snapshot the locally-retained PCM BEFORE clearing the session: the
        // `.degraded` recovery path batch-transcribes it. Empty for every
        // non-degraded outcome (and for sessions that don't retain audio), so
        // capturing it unconditionally here is cheap and keeps the teardown in
        // one place.
        let capturedPCM = streamingSession?.capturedAudioPCM16() ?? Data()
        streamingSession = nil
        streamingStopRequested = false
        // The turn is resolving; clear the setup/pending window so a late
        // hotkey can't apply a pending stop to a finished session.
        clearStreamingSetupWindow()

        let target = autoPasteEngine.currentDropTarget()
        let targetApp = target.name
            ?? NSWorkspace.shared.frontmostApplication?.localizedName
        let targetPID = target.pid

        // Preserve both the audio and the pending request until the full
        // transcript is known. Closing with an empty final would discard both.
        if dropEdit.hasRepeat, DropEditRecovery.needed(
            for: result, stopped: stopRequested, hasAudio: !capturedPCM.isEmpty,
            resilient: AgentFeatureGate.resilientDropDeliveryEnabled
        ) {
            stopEditRecording()
            let context = await dropEdit.claimRecordedEdit(turnID: dropTurnTrace?.turnId)
            guard generation == streamingSetupGeneration, !Task.isCancelled else { return }
            if let context {
                await recoverRecordedEdit(result, pcm: capturedPCM, context: context, app: targetApp)
                return
            }
        }
        let final: String?
        switch result {
        case .transcript(let text) where stopRequested: final = text
        case .endpointDetected(let text): final = text
        default: final = nil
        }
        if let final, dropEdit.hasRepeat {
            AppState.shared.phase = .transcribing
            await finishLiveEdit(transcript: final, generation: generation)
        } else {
            disarmEditEscape()
            await liveEdit?.cancelAndSettleWrite()
        }
        guard generation == streamingSetupGeneration, !Task.isCancelled else { return }

        // Explicit cancellation never enters recovery, History or Retry.
        if result != .cancelled, (stopRequested || final != nil || liveEdit?.appliedSpeech != nil), dropEdit.hasRepeat {
            let closed = await dropEdit.closeRecording(turnID: dropTurnTrace?.turnId)
            guard generation == streamingSetupGeneration, !Task.isCancelled else { return }
            if let closed {
                let speech: String
                switch result {
                case .transcript(let text), .endpointDetected(let text):
                    speech = text
                    forgetDropKeyRefusal()
                default: speech = ""
                }
                closed.silentRepeat = final != nil && Self.streamingTranscriptIsEmpty(speech) && liveEdit?.didFinishSilently == true
                finishRecordedEdit(closed, transcript: speech, app: targetApp)
                return
            }
        }

        switch result {
        case .cancelled:
            os_log("streaming cancelled by user", log: Self.log, type: .info)
            failDropTurnTelemetry(reason: "cancelled")
            AppState.shared.phase = .idle
        case .failed(let err):
            os_log(
                "streaming failed: %{public}@",
                log: Self.log, type: .error,
                String(describing: err)
            )
            // Pre-stop setup failure: re-arm the batch recorder so the user's
            // speech is not silently lost (before they even hit stop). The
            // resolver doesn't cover this arm — it would try to batch-transcribe
            // audio that was never captured.
            if Self.shouldFallbackToRecorderOnStreamingFailure(
                stopRequested: stopRequested,
                error: err
            ) {
                os_log(
                    "streaming setup failed before stop; falling back to recorder",
                    log: Self.log,
                    type: .info
                )
                startRecording()
                return
            }
            // Mic hardware failure: the audio engine itself is dead. Routing
            // through the resolver produces a misleading "degraded_no_audio"
            // reason — emit the correct veto telemetry and return to idle,
            // matching pre-Task-3 behavior for this specific error.
            if case .audioEngineFailed = err {
                failDropTurnTelemetry(reason: "streaming_\(err)")
                AppState.shared.phase = .idle
                return
            }
            // Flag-off parity / rollback guarantee: the resolver's recovery rungs
            // (batch + raw-partial salvage) ARE the resilient-delivery feature.
            // With the flag off, a post-stop terminal failure must take the
            // pre-resilient path — fail to idle — so turning the flag off fully
            // disables the new delivery behavior. The audio tee and the UI
            // partial are populated regardless of the flag, so without this gate
            // the resolver would still salvage/batch-recover a flag-off turn.
            if !AgentFeatureGate.resilientDropDeliveryEnabled {
                failDropTurnTelemetry(reason: "streaming_\(err)")
                AppState.shared.phase = .idle
                return
            }
            // All other failures route through the resolver: salvage the
            // realtime partial or batch-transcribe retained audio instead of
            // silently idling.
            await resolveViaSink(result: result, stopRequested: stopRequested, capturedPCM: capturedPCM, startedAt: startedAt, targetApp: targetApp, targetPID: targetPID)
        case .transcript, .endpointDetected, .degraded:
            await resolveViaSink(
                result: result,
                stopRequested: stopRequested,
                capturedPCM: capturedPCM,
                startedAt: startedAt,
                targetApp: targetApp,
                targetPID: targetPID
            )
        }
    }

    /// Whether a streaming failure should re-arm the batch recorder.
    ///
    /// Two independent vetoes:
    ///   - `stopRequested` — the user already finalized; starting a NEW
    ///     recording behind their back after a finalization failure would be
    ///     a surprise mic activation.
    ///   - `.audioEngineFailed` — the mic itself is dead (input format went
    ///     invalid / route-change restart exhausted). Re-arming the recorder
    ///     points a second capture stack at the same dead device, recording
    ///     silence right after the route change killed the engine. Fail to
    ///     idle instead; the next user-initiated press retries with whatever
    ///     device CoreAudio has by then.
    /// Other errors keep the original semantics: pre-stop transport/setup
    /// failures fall back so Drop does not blink away unexplained.
    static func shouldFallbackToRecorderOnStreamingFailure(
        stopRequested: Bool,
        error: StreamingSessionError
    ) -> Bool {
        switch error {
        case .audioEngineFailed,
             .endOfStreamSendFailed,
             .watchdogTimeout,
             .unknown:
            return false
        default:
            break
        }
        return !stopRequested
    }

    /// Whether a resolved streaming transcript is effectively empty (Task 7d).
    /// Trims whitespace + newlines; an empty result means a tap-tap misfire or
    /// pure silence. The caller skips cleanup so the LLM can't hallucinate
    /// text onto the focused field. Pure so it is unit-tested in isolation.
    /// Mirrors the agent path's `trimmed.isEmpty`.
    static func streamingTranscriptIsEmpty(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // WHY: docs/decisions/2026-12-24-continuous-drop-edit.md
    private func makeLiveEdit(generation: UInt64) -> DropEditLive? {
        let target = autoPasteEngine.currentDropTarget()
        guard let pid = target.pid, let postProcessor else { return nil }
        return DropEditLive(
            session: dropEdit, engine: autoPasteEngine, turnID: dropTurnTrace?.turnId ?? "unavailable",
            now: ProcessInfo.processInfo.systemUptime, mode: { UserPreferencesCache.shared.currentMode },
            isCurrent: { [weak self] in
                self?.streamingSetupGeneration == generation && DropEditPreferences.shared.isEnabled
            }
        ) { [weak self] input, context, mode in
            guard let self, pid == context.target.recipient.pid else { throw CancellationError() }
            var formatting = SmartFormattingProfile.plain
            if mode == .smart {
                let snapshot = await SmartFormattingMetadataReader.snapshot(forPID: pid)
                formatting = SmartFormattingProfile.resolve(
                    bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                    appName: target.name, documentURL: snapshot?.documentURL, focusedRole: snapshot?.focusedRole
                )
            }
            let checkField: LLMRequestCheck = {
                guard !Task.isCancelled, self.streamingSetupGeneration == generation,
                      DropEditPreferences.shared.isEnabled else { throw CancellationError() }
                let check = context.target.check()
                guard check == .ready else { throw DropEditLive.FieldUnavailable(check: check) }
            }
            try checkField()
            return try await postProcessor.processRepeat(
                input.speech, previous: input.previous, mode: mode, fillerTerms: .current(),
                expectedRoute: context.route, targetApp: target.name,
                language: PrivacyPreferences.shared.selectedLanguage?.code,
                outputLanguage: self.outputLanguageCodeForDrop(mode: mode), formatting: formatting,
                live: true, recordingEnded: input.recordingEnded, precedingCommand: input.precedingCommand,
                original: input.original, priorAttempts: context.priorAttempts, recheckField: {
                    guard !context.closed else { throw CancellationError() }
                    try checkField()
                }, diagnostics: context.diagnostics.decision
            )
        }
    }

    private func beginLiveEdit(generation: UInt64) {
        guard let live = makeLiveEdit(generation: generation) else { return }
        let configuration = HotkeyPreferences.shared.configuration
        let needsEscape = !HotkeyShortcutMonitor.isDropHoldTap(
            shortcut: configuration.dropVoiceShortcut, gesture: configuration.normalizedDropGesture
        )
        liveEdit = live
        live.monitorMicrophone(onVerified: { [weak self] in
            // Hold already owns Esc. Toggle needs a temporary handler while
            // the verified repeat can change the user's text.
            guard needsEscape, let self else { return }
            try self.armEditEscape(generation: generation)
        }, level: { AppState.shared.audioLevels.suffix(3).max() ?? 0 })
    }

    private func armEditEscape(generation: UInt64) throws {
        try liveEditEscape.startEdit(in: .shared) { [weak self] in
            guard let self, self.streamingSetupGeneration == generation, self.liveEdit != nil else { return }
            self.cancelDropRecording(streaming: true)
        }
    }

    private func disarmEditEscape() {
        liveEditEscape.stopEdit(in: .shared)
    }

    /// A very short take can stop during setup, before live monitoring
    /// starts. It still uses the verified field and the same Edit route.
    private func stopEditRecording() {
        guard dropEdit.hasRepeat else { return }
        dropEdit.markStopped()
        if liveEdit == nil { liveEdit = makeLiveEdit(generation: streamingSetupGeneration) }
        guard let liveEdit else { return }
        liveEdit.stop()
        // A held shortcut no longer owns Esc once the user releases it.
        guard dropEdit.canCancelStoppedEdit else { disarmEditEscape(); return }
        do { try armEditEscape(generation: streamingSetupGeneration) }
        catch { liveEdit.cancel() }
    }

    private func finishLiveEdit(transcript: String, generation: UInt64) async {
        defer { if generation == streamingSetupGeneration { disarmEditEscape() } }
        guard let context = await dropEdit.claim(turnID: dropTurnTrace?.turnId),
              generation == streamingSetupGeneration, !Task.isCancelled, !context.closed,
              !context.isNewDraft else { return }
        // A provider endpoint also ends capture, without a hotkey gesture.
        stopEditRecording()
        await liveEdit?.finish(transcript: transcript)
    }

    private func retireLiveEdit() {
        disarmEditEscape()
        liveEdit?.cancel()
        liveEdit = nil
    }

    /// Reuse the island's Retry without sending an edit command as a new
    /// dictation or paying for a second decision after a refused paste.
    private func parkRepeat(_ context: DropEditSession.Context, take: DropProcessingRetry,
                            reason: String, message: String) -> Bool {
        guard !context.mayHavePosted else { return false }
        DropTake.shared.pendingRetry = dropEdit.processingRetry(for: take, recorder: dropHistoryRecorder)
        AppState.shared.dropDeliveryFailureMessage = message
        failDropTurnTelemetry(reason: reason)
        AppState.shared.phase = .deliveryFailed
        return false
    }

    private func deliverRepeat(_ result: DropEditRequest.Result, context: DropEditSession.Context,
                               take: DropProcessingRetry, generation: UInt64,
                               fired: DropWords.Fired = .init()) async -> Bool {
        AppState.shared.phase = .inserting
        let cached = context.pending != nil
        // Added text is new dictation and is watched like any other take; a
        // rewritten draft is not.
        let learning = result.action == .append ? result.chunk.map {
            adaptiveTake(pasted: $0, raw: take.rawText, mode: take.mode, formatting: result.formatting, fired: fired)
        } : nil
        let watched = learning == nil ? nil : AdaptiveDictation.shared.capture(pid: context.target.recipient.pid)
        let delivered = await dropEdit.apply(result, to: context, using: autoPasteEngine) { [weak self] in
            self?.streamingSetupGeneration == generation
        }
        guard generation == streamingSetupGeneration, !Task.isCancelled else { return false }
        let done = completeRepeat(result, context: context, take: take, delivered: delivered, cached: cached)
        if done, let learning { AdaptiveDictation.shared.delivered(learning, handle: watched) }
        else { AdaptiveDictation.shared.notDelivered() }
        return done
    }

    private func completeRepeat(_ result: DropEditRequest.Result, context: DropEditSession.Context,
                                take: DropProcessingRetry, delivered: Bool, cached: Bool) -> Bool {
        context.diagnostics.delivery(.init(delivered: delivered, mayHavePosted: context.mayHavePosted || context.liveOriginal != nil),
                                     action: result.action, newDraft: context.isNewDraft, cached: cached)
        if !delivered && !context.mayHavePosted {
            let check = context.target.check()
            let message = check == .ready ? "Couldn’t paste" : check.retryMessage
            return parkRepeat(context, take: take, reason: "edit_before_post_\(check.rawValue)", message: message)
        }
        discardPendingRetry()
        let saved = context.recordOnce(take, result: result, recorder: dropHistoryRecorder)
        guard delivered else {
            // A key event or AX write could have reached the editor. An
            // automatic replay or even a Retry button could duplicate it.
            dropEdit.reset()
            failDropTurnTelemetry(reason: "edit_post_unconfirmed")
            let notice = LocalNotificationEvent(
                id: UUID().uuidString, source: "builtin.drop", sourceName: "Drop",
                title: "Check the last insertion",
                body: saved ? "Couldn’t verify the change. A copy is in History → Drop."
                            : "Couldn’t verify the change in the editor.",
                link: nil, timestamp: Date(), dropHistoryID: context.historyID,
                compactBody: saved ? "Unverified. See History → Drop." : nil
            )
            Task { await LocalNotificationHub.shared.receive(notice) }
            AppState.shared.phase = .idle
            return false
        }
        completeDropTurnTelemetry()
        noteDeliveredDropForLanguageOffer(take.rawText)
        AppState.shared.phase = .idle
        return true
    }

    private func recoverRecordedEdit(_ result: StreamingSessionResult, pcm: Data,
                                     context: DropEditSession.Context, app: String?) async {
        let generation = streamingSetupGeneration
        let retrying = context.closed
        if !retrying { stopEditRecording() }
        AppState.shared.phase = .finishing
        let transcriber = dropBatchTranscriber
        let partial = retrying || liveEdit?.incompleteWindow == true ? "" : lastDropPartial
        let available = await transcriber.isAvailable()
        guard generation == streamingSetupGeneration, !Task.isCancelled else { return }
        let recovery = await DropEditRecovery.resolve(
            result: result, pcm: pcm, partial: partial, session: dropEdit, context: context,
            live: retrying ? nil : liveEdit, account: DropTake.shared.route?.account, available: available,
            isCurrent: { [weak self] in self?.streamingSetupGeneration == generation },
            noteFailure: { [weak self] error in
                guard let self, generation == self.streamingSetupGeneration else { return }
                self.pendingDropFailure = ModelFailure(error: error)
                self.pendingDropProviderFailure = ProviderFailure(error)
                self.dropBatchFailed = true
            },
            transcribe: { audio in
                try await transcriber.transcribe(audio: audio, language: PrivacyPreferences.shared.selectedLanguage?.code)
            }
        )
        guard let recovery, generation == streamingSetupGeneration, !Task.isCancelled else { return }
        disarmEditEscape()
        switch recovery {
        case .retry(let audio, let reason):
            // The editor is sealed. A later Retry may only transcribe into
            // History, even when no phrase reached the draft before Stop.
            dropEdit.reset()
            DropTake.shared.pendingRetry = .editAudio(audio, app: app, context: context)
            failDropTurnTelemetry(reason: reason)
            applyDropProviderFailure()
            AppState.shared.phase = .deliveryFailed
        case .unavailable:
            if let verified = context.verifiedResult {
                let take = DropProcessingRetry(rawText: context.liveSpeech, targetApp: app,
                                               targetPID: context.target.recipient.pid, mode: DropTake.shared.outputMode)
                context.recordOnce(take, result: verified, recorder: dropHistoryRecorder)
            }
            discardPendingRetry()
            failDropTurnTelemetry(reason: "edit_no_audio")
            Task { await LocalNotificationHub.shared.receive(DropEditRecovery.unavailableNotice()) }
            AppState.shared.phase = .idle
        case .finished(let raw):
            if !pcm.isEmpty, !Self.streamingTranscriptIsEmpty(raw) { forgetDropKeyRefusal() }
            finishRecordedEdit(context, transcript: raw, app: app)
        }
    }

    /// The final request has settled. Record the verified draft once,
    /// without replaying the transcript or offering a late field write.
    /// WHY: docs/decisions/2026-12-24-continuous-drop-edit.md
    private func finishRecordedEdit(_ context: DropEditSession.Context, transcript: String, app: String?) {
        // A draft changed by voice is Edit's work, not the user's own fix.
        AdaptiveDictation.shared.notDelivered()
        let raw = Self.streamingTranscriptIsEmpty(transcript)
            ? liveEdit?.interruptedSpeech ?? liveEdit?.appliedSpeech ?? context.liveSpeech : transcript
        let take = DropProcessingRetry(rawText: raw, targetApp: app, targetPID: context.target.recipient.pid,
                                       mode: context.liveMode ?? UserPreferencesCache.shared.currentMode)
        if let uncertain = context.liveUnconfirmed {
            _ = completeRepeat(uncertain, context: context, take: take, delivered: false, cached: false)
            return
        }
        if let (failure, input, mode) = context.failedReview, !context.mayHavePosted {
            context.failedReview = nil
            let account = RecoveryDestination(.dropEdit).route?.account
            failure.record(for: account)
            // Never replay a write into another draft. Retry only the failed
            // final inference, then let the user review its text.
            let expected = context.route
            let prior = context.priorAttempts
            let language = PrivacyPreferences.shared.selectedLanguage?.code
            let outputLanguage = outputLanguageCodeForDrop(mode: mode)
            let item = ModelRecovery(.dropEdit, failure: ModelFailure(failure.kind, status: failure.status,
                retryAt: failure.retryAt), original: input.speech, account: account)
            item.caption = "The last confirmed edit stays in place. Retry to review the draft before using it."
            item.action = "Retry edit"
            item.operation = { [weak self] _ in
                guard let processor = self?.postProcessor, DropEditPreferences.shared.isEnabled else {
                    throw ModelFailure(.configuration)
                }
                let review = try await processor.processRepeat(input.speech, previous: input.previous,
                    mode: mode, fillerTerms: .current(), expectedRoute: expected, targetApp: app,
                    language: language, outputLanguage: outputLanguage, live: true, recordingEnded: true,
                    precedingCommand: input.precedingCommand, original: input.original, priorAttempts: prior)
                return review.action == .noChange ? input.previous : review.text
            }
            ModelRecoveryCenter.shared.offer(item)
        }
        if let notice = context.interruptedNotice(for: take, recorder: dropHistoryRecorder) {
            guard notice.dropHistoryID != nil else {
                dropEdit.reset()
                DropTake.shared.pendingRetry = .editHistory(take, context: context)
                AppState.shared.dropDeliveryFailureMessage = DropEditRecovery.historyFailureMessage
                failDropTurnTelemetry(reason: "edit_history_failed")
                AppState.shared.phase = .deliveryFailed
                return
            }
            if !dropEdit.finishLive(context, savedInterruption: true) { dropEdit.reset() }
            discardPendingRetry()
            if let action = context.lastLiveAction, let blocked = context.blockedEdit {
                context.diagnostics.delivery(.partial, action: action, newDraft: false, cached: blocked.cached)
                failDropTurnTelemetry(reason: "edit_partial")
            } else {
                failDropTurnTelemetry(reason: "edit_stopped_before_first_change")
            }
            Task { await LocalNotificationHub.shared.receive(notice) }
            AppState.shared.phase = .idle
            return
        }
        // Losing focus after a confirmed write only ends eligibility. A Retry
        // here could overwrite the user's subsequent typing.
        if !dropEdit.finishLive(context) { dropEdit.reset() }
        else if context.silentRepeat { context.diagnostics.live(.emptyRepeat) }
        guard let visible = context.verifiedResult else {
            discardPendingRetry()
            if !context.liveSpeech.isEmpty {
                context.diagnostics.delivery(.unchanged, action: .noChange, newDraft: false, cached: false)
            }
            completeDropTurnTelemetry()
            AppState.shared.phase = .idle
            return
        }
        _ = completeRepeat(visible, context: context, take: take, delivered: true, cached: false)
    }

    /// The rules below apply to ordinary dictation and verified new drafts.
    /// Ordinary Fast bypasses the LLM. A verified, opted-in repeat gets
    /// exactly one decision on the Edit route, including when started in Fast.
    /// Smart either delivers processed text or retains
    /// its transcript for Retry. The mode belongs to the take, not the current
    /// preference when an asynchronous provider happens to finish.
    /// WHY: .project-docs/decisions/2026-10-19-strict-drop-modes.md
    @discardableResult
    private func runPostProcessAndPaste(
        rawText: String, targetApp: String?, targetPID: pid_t?,
        mode: TranscriptionMode
    ) async -> Bool {
        let generation = streamingSetupGeneration
        let policy = DropOutputPolicy(mode: mode)
        let processStartedAt = ProcessInfo.processInfo.systemUptime
        let turnID = dropTurnTrace?.turnId ?? "unavailable"
        var contextMs = 0
        var cleanupStartedAt = processStartedAt
        var formatting = SmartFormattingProfile.plain
        var deliveryFormatting = SmartFormattingProfile.plain
        let targetBundleID = targetPID.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
        let hadOffer = dropEdit.hasRepeat
        DropTake.shared.textFeature = hadOffer ? .dropEdit : .dropSmartCleanup
        if mode == .smart { AppState.shared.phase = .verifying }
        let take = DropProcessingRetry(rawText: rawText, targetApp: targetApp, targetPID: targetPID, mode: mode)
        do {
            let context = hadOffer ? await dropEdit.claim(turnID: turnID) : nil
            guard generation == streamingSetupGeneration, !Task.isCancelled else { return false }
            if context == nil, DropEditPreferences.shared.isEnabled {
                DropEditDiagnostics(turnID: turnID).ordinaryDrop(hadOffer: hadOffer)
            }
            if let context {
                // Also covers recorder fallback, an endpoint without a
                // manual stop, and recovery of an interrupted recording.
                if !context.isNewDraft {
                    await finishLiveEdit(transcript: rawText, generation: generation)
                    guard generation == streamingSetupGeneration, !Task.isCancelled else { return false }
                    let closed = await dropEdit.closeRecording(turnID: turnID)
                    guard generation == streamingSetupGeneration, !Task.isCancelled else { return false }
                    if let closed {
                        finishRecordedEdit(closed, transcript: rawText, app: targetApp)
                        return true
                    }
                    guard context.isNewDraft else { return false }
                }
                guard targetPID == context.target.recipient.pid, DropEditPreferences.shared.isEnabled else {
                    return parkRepeat(context, take: take, reason: "edit_recipient_changed", message: "Return to the draft")
                }
                if let result = context.pending {
                    return await deliverRepeat(result, context: context, take: take, generation: generation)
                }
                AppState.shared.phase = .verifying
            }
            if mode == .smart {
                // Local metadata only. Never send text from the window.
                let snapshot = await SmartFormattingMetadataReader.snapshot(forPID: targetPID)
                guard generation == streamingSetupGeneration, !Task.isCancelled else { return false }
                formatting = SmartFormattingProfile.resolve(
                    bundleID: targetBundleID, appName: targetApp,
                    documentURL: snapshot?.documentURL, focusedRole: snapshot?.focusedRole
                )
                cleanupStartedAt = ProcessInfo.processInfo.systemUptime
                contextMs = Int((cleanupStartedAt - processStartedAt) * 1000)
            }
            if let context {
                let check = await dropEdit.prepare(context)
                guard generation == streamingSetupGeneration, !Task.isCancelled else { return false }
                guard check == .ready else {
                    return parkRepeat(context, take: take, reason: "edit_before_request_\(check.rawValue)",
                                      message: check.retryMessage)
                }
                // The field cleared or the user typed a short addition.
                // Process only this take, still bound to the verified caret.
            }
            if hadOffer {
                // A stale offer or an emptied field leaves an ordinary take.
                DropTake.shared.textFeature = .dropSmartCleanup
                if mode == .smart { AppState.shared.phase = .verifying }
            }
            let prepared = try await policy.prepareDetailed(
                rawText: rawText, words: .current(),
                preservingMarkdown: { formatting != .plain }
            ) { [self] in
                guard let postProcessor else { throw OpenRouterLLMError.notConfigured }
                let prefs = PrivacyPreferences.shared
                let output = try await postProcessor.processOutput(
                    rawText, targetApp: targetApp, screenshot: nil, language: prefs.selectedLanguage?.code,
                    outputLanguage: outputLanguageCodeForDrop(mode: mode),
                    transcriptionMode: mode.rawValue, formatting: formatting
                )
                deliveryFormatting = output.deliveryProfile(formatting)
                return output.text
            }
            let final = prepared.text
            guard !Task.isCancelled, generation == streamingSetupGeneration else { return false }
            os_log(
                "drop processing ok turn_id=%{public}@ mode=%{public}@ chars=%{public}d latency_ms=%{public}d ax_ms=%{public}d cleanup_ms=%{public}d",
                log: Self.log, type: .default, turnID, mode.rawValue, final.count,
                Int((ProcessInfo.processInfo.systemUptime - processStartedAt) * 1000), contextMs,
                mode == .smart ? Int((ProcessInfo.processInfo.systemUptime - cleanupStartedAt) * 1000) : 0
            )
            if let context {
                let fresh = DropEditRequest.Result(action: .append, text: final, chunk: final, formatting: deliveryFormatting)
                return await deliverRepeat(fresh, context: context, take: take, generation: generation, fired: prepared.fired)
            }
            await finishDropDelivery(
                text: final, rawTranscript: rawText, targetApp: targetApp, formatting: deliveryFormatting,
                learning: adaptiveTake(pasted: final, raw: rawText, mode: mode, formatting: deliveryFormatting, fired: prepared.fired)
            )
            return true
        } catch {
            guard !Task.isCancelled, generation == streamingSetupGeneration else { return false }
            DropTake.shared.pendingRetry = dropEdit.processingRetry(for: take, recorder: dropHistoryRecorder)
            let feature = DropTake.shared.textFeature
            let message = error is DropEditRequest.Failure || (feature == .dropEdit && error is DecodingError)
                ? "Unclear Edit response" : DropOutputPolicy.failureMessage(for: error, feature: feature)
            offerDropRecovery(ModelFailure(error: error))
            AppState.shared.dropDeliveryFailureMessage = message
            failDropTurnTelemetry(reason: feature == .dropEdit ? "edit_failed" : "smart_cleanup_failed")
            AppState.shared.phase = .deliveryFailed
            os_log("drop cleanup failed: %{public}@", log: Self.log, type: .error, message)
            return false
        }
    }

    /// Whether a degraded turn has anything to recover. Pure so the empty/
    /// missing-prerequisite branch is unit-tested in isolation — mirrors
    /// `shouldFallbackToRecorderOnStreamingFailure` /
    /// `streamingTranscriptIsEmpty`. Returns `false` when there is no retained
    /// audio or the transcriber is unavailable. The resolver can still
    /// keep the audio for Retry if access to a supported route was lost.
    static func shouldAttemptBatchRecovery(
        hasAudio: Bool,
        hasBatchTranscriber: Bool
    ) -> Bool {
        hasAudio && hasBatchTranscriber
    }

    /// One attempt at a time, with an in-memory take still available.
    static func shouldBeginRetry(inFlight: Bool, hasPendingRetry: Bool) -> Bool {
        !inFlight && hasPendingRetry
    }

    /// Whether a resolved streaming `session.run()` result still owns the turn,
    /// i.e. no newer turn has claimed the streaming slot since this run started.
    /// Defense-in-depth: `handleStreamingResult` writes `AppState.phase` and
    /// tears down the session, so a stale continuation applying its result over
    /// a newer turn would clobber it (and `.discardFailedTakeAndStart` makes a
    /// fresh turn reachable straight from a terminal failure). Pure for tests.
    static func shouldApplyStreamingResult(resultGeneration: UInt64, currentGeneration: UInt64) -> Bool {
        resultGeneration == currentGeneration
    }

    /// Production `DropBatchRecoverySink` for a given paste target. Shared by
    /// `recoverViaBatch` (recorder fallback and audio Retry) and `resolveViaSink`
    /// (unified resolver path for all non-cancelled turn outcomes) so the
    /// side-effect wiring — phase, paste tail, retry-state, telemetry, and
    /// raw-partial salvage — is defined in exactly one place.
    private func dropDeliverySink(targetApp: String?, targetPID: pid_t?) -> DropBatchRecoverySink {
        let mode = DropTake.shared.outputMode
        let generation = streamingSetupGeneration
        // The raw-partial paste's own outcome, handed to the parking hook of
        // the same take (never an engine-wide field another paste may set).
        let rawOutcome = DropPasteOutcomeBox()
        return DropBatchRecoverySink(
            setPhase: { [weak self] phase in
                // The reason is applied only when the take really ends
                // undelivered: a take whose partial was pasted after all must
                // not open Settings or mark the key.
                guard let self, generation == self.streamingSetupGeneration else { return }
                if phase == .deliveryFailed { self.applyDropProviderFailure() }
                AppState.shared.phase = phase
            },
            deliver: { [weak self] raw in
                guard let self, generation == self.streamingSetupGeneration else { return false }
                // A transcript exists, so the speech provider accepted the
                // key: an earlier refusal recorded for it no longer holds.
                self.forgetDropKeyRefusal()
                return await self.runPostProcessAndPaste(
                    rawText: raw, targetApp: targetApp, targetPID: targetPID, mode: mode
                )
            },
            retainForRetry: { [weak self] pcm in
                guard let self, generation == self.streamingSetupGeneration else { return }
                DropTake.shared.pendingRetry = .audio(pcm, app: targetApp, pid: targetPID)
                os_log(
                    "batch recover failed; audio retained for manual retry",
                    log: Self.log, type: .error
                )
            },
            clearPendingRetry: { [weak self] in
                guard let self, generation == self.streamingSetupGeneration else { return }
                if case .audio = DropTake.shared.pendingRetry { DropTake.shared.pendingRetry = nil }
            },
            failTelemetry: { [weak self] reason in
                guard let self, generation == self.streamingSetupGeneration else { return }
                self.failDropTurnTelemetry(reason: reason)
            },
            noteBatchFailure: { [weak self] error in
                guard let self, generation == self.streamingSetupGeneration else { return }
                self.pendingDropFailure = ModelFailure(error: error)
                self.pendingDropProviderFailure = ProviderFailure(error)
                self.dropBatchFailed = true
            },
            pasteRaw: { [weak self] raw in
                // Direct paste of the raw realtime partial — no cleanup
                // (salvage rung). Returns whether the paste landed so
                // `salvageOrFail` can fall through to `.deliveryFailed` (retain
                // for retry) instead of silently losing the dictation. Only a
                // SUCCESSFUL paste parks the phase at `.idle`; on failure the
                // caller owns the phase (it flips to `.deliveryFailed`).
                rawOutcome.value = nil
                guard let self, generation == self.streamingSetupGeneration else { return false }
                let edit = self.editTarget(for: raw, formatting: .plain, recipient: self.autoPasteEngine.dropRecipient,
                                           allowRecheck: false)?.target
                let outcome = await self.autoPasteEngine.pasteWithOutcome(
                    raw, to: self.autoPasteEngine.dropRecipient
                )
                guard generation == self.streamingSetupGeneration, !Task.isCancelled else { return false }
                rawOutcome.value = outcome
                let pasted = outcome.pasted
                if pasted {
                    AppState.shared.phase = .idle
                    self.noteDeliveredDropForLanguageOffer(raw)
                    if let edit { self.offerDropEdit(edit) }
                }
                return pasted
            },
            parkRefusedPartial: { [weak self] raw in
                // The raw partial's paste was refused (target not in front,
                // clipboard changed): keep this text for Retry instead of
                // re-transcribing audio or dropping it.
                guard let self, generation == self.streamingSetupGeneration,
                      let outcome = rawOutcome.value else { return false }
                if outcome.partialUnicode {
                    // A second transcription from retained PCM would replay
                    // the posted prefix too. Finish without arming either Retry.
                    let historyID = self.dropHistoryRecorder?.recordID(
                        rawTranscript: raw, formattedText: raw, targetApp: targetApp
                    )
                    self.reportPartialPaste(historyID: historyID)
                    AppState.shared.phase = .idle
                    return true
                }
                guard let refused = DropPasteRetry.make(
                    from: outcome, text: raw, rawTranscript: raw, formatting: .plain
                ) else { return false }
                self.parkRefusedPaste(refused.retry, refusal: refused.refusal, targetApp: targetApp)
                return true
            },
            saveUndeliveredPartial: { [weak self] raw in
                guard let self, generation == self.streamingSetupGeneration,
                      self.autoPasteEngine.hasLocalDropTarget else { return false }
                return self.saveUndeliveredLocalDrop(raw: raw, formatted: raw, targetApp: targetApp)
            },
            requiresProcessingForPartial: mode == .smart || dropEdit.hasRepeat,
            speechAccount: DropTake.shared.route?.account,
            isCurrent: { [weak self] in self?.streamingSetupGeneration == generation }
        )
    }

    /// The recorder supplies a WAV. Retry can supply that WAV or the
    /// streaming engine's raw PCM. BatchTranscribing accepts both formats.
    private func recoverViaBatch(pcm: Data, targetApp: String?, targetPID: pid_t?) async {
        if dropEdit.hasRepeat {
            let generation = streamingSetupGeneration
            let context = await dropEdit.claimRecordedEdit(turnID: dropTurnTrace?.turnId)
            guard generation == streamingSetupGeneration, !Task.isCancelled else { return }
            if let context {
                await recoverRecordedEdit(.degraded, pcm: pcm, context: context, app: targetApp)
                return
            }
        }
        let prefs = PrivacyPreferences.shared
        let transcriber = dropBatchTranscriber
        let sink = dropDeliverySink(targetApp: targetApp, targetPID: targetPID)
        let hasBatchTranscriber = await transcriber.isAvailable()
        guard sink.isCurrent(), !Task.isCancelled else { return }
        await Self.runBatchRecovery(
            pcm: pcm,
            hasBatchTranscriber: hasBatchTranscriber,
            transcribe: { pcm in
                let raw = try await transcriber.transcribe(
                    audio: pcm,
                    language: prefs.selectedLanguage?.code
                )
                if DropTake.shared.retryInFlight, Self.streamingTranscriptIsEmpty(raw) { throw ModelFailure(.empty) }
                os_log("batch recover ok chars=%{public}d", log: Self.log, type: .info, raw.count)
                return raw
            },
            sink: sink
        )
    }

    /// Production binding for `resolveDelivery`: wires the real transcribe call,
    /// paste tails, retry-state, telemetry, and the raw-partial salvage. Reuses
    /// the same sink shape as `recoverViaBatch` via `dropDeliverySink`.
    private func resolveViaSink(
        result: StreamingSessionResult, stopRequested: Bool, capturedPCM: Data,
        startedAt: Date, targetApp: String?, targetPID: pid_t?
    ) async {
        // The last rolling preview can contain only the end of a command.
        let partial = liveEdit?.incompleteWindow == true ? "" : lastDropPartial
        let prefs = PrivacyPreferences.shared
        let transcriber = dropBatchTranscriber
        let sink = dropDeliverySink(targetApp: targetApp, targetPID: targetPID)
        let hasBatchTranscriber = await transcriber.isAvailable()
        guard sink.isCurrent(), !Task.isCancelled else { return }
        await Self.resolveDelivery(
            result: result, stopRequested: stopRequested,
            capturedPCM: capturedPCM, lastPartial: partial,
            startedAt: startedAt,
            hasBatchTranscriber: hasBatchTranscriber,
            transcribe: { pcm in
                try await transcriber.transcribe(
                    audio: pcm,
                    language: prefs.selectedLanguage?.code)
            },
            sink: sink)
    }

    // WHY: docs/decisions/2027-01-02-model-recovery.md
    /// The current take keeps normal Retry semantics. If the user starts a new
    /// take, the old card can still finish in isolation, but may only offer
    /// Copy, never write into the new take's editor.
    private func offerDropRecovery(_ failure: ModelFailure) {
        let take = DropTake.shared
        guard let pending = take.pendingRetry else { return }
        let feature: AIFeature
        let text: String?
        let pcm: Data?
        let target: String?
        let edit: Bool
        switch pending {
        case .processing(let input):
            feature = take.textFeature
            text = input.rawText; pcm = nil; target = input.targetApp
            edit = dropEdit.hasRepeat || feature == .dropEdit
        case .audio(let data, let app, _):
            feature = take.feature
            text = nil; pcm = data; target = app
            edit = dropEdit.hasRepeat
        case .editAudio(let data, let app, _):
            feature = take.feature
            text = nil; pcm = data; target = app
            edit = true
        case .paste, .editHistory: return
        }
        let recording = take.detachedRecording()
        let expected = RecoveryDestination(.dropSmartCleanup)
        let mode = take.outputMode
        let language = PrivacyPreferences.shared.selectedLanguage?.code
        let outputLanguage = outputLanguageCodeForDrop(mode: mode)
        let account = pcm == nil ? RecoveryDestination(feature).route?.account : take.route?.account
        failure.record(for: account)
        let item = ModelRecovery(feature, failure: failure, original: text, account: account)
        item.audio = pcm
        if edit { item.caption = "Your existing draft is unchanged. Review the recovered command before using it." }
        take.recoveryID = item.id
        let id = item.id
        item.onDiscard = { [weak self] in
            if take.recoveryID == id { self?.dismissPendingDelivery() }
        }
        do {
            item.operation = { [weak self] item in
                guard let self else { throw CancellationError() }
                if take.recoveryID == id {
                    guard AppState.shared.phase == .deliveryFailed, !take.retryInFlight else { throw CancellationError() }
                    if mode == .smart, !edit {
                        try item.checkCleanup(expected, current: RecoveryDestination(.dropSmartCleanup))
                    }
                    take.recoveryID = nil
                    self.retryPendingDelivery()
                    return nil
                }
                return try await item.resumeText(recognize: { data in
                    let batch = ProviderBatchTranscriber.forDrop(take: recording)
                    guard await batch.isAvailable() else { throw ModelFailure(.configuration) }
                    return try await batch.transcribe(audio: data, language: language)
                }, cleanup: { raw in
                    if edit { return raw }
                    if mode == .smart {
                        item.feature = .dropSmartCleanup
                        let current = RecoveryDestination(.dropSmartCleanup)
                        try item.checkCleanup(expected, current: current)
                        item.account = current.route?.account
                    }
                    let result = try await DropOutputPolicy(mode: mode).prepareDetailed(rawText: raw, words: .current()) {
                        guard let processor = self.postProcessor else { throw ModelFailure(.configuration) }
                        return try await processor.processOutput(raw, targetApp: target, language: language,
                            outputLanguage: outputLanguage, transcriptionMode: mode.rawValue).text
                    }
                    return result.text
                })
            }
        }
        ModelRecoveryCenter.shared.offer(item)
    }

    private func applyDropProviderFailure() {
        offerDropRecovery(pendingDropFailure ?? ModelFailure(.unknown))
        pendingDropFailure = nil
        guard dropBatchFailed else { return }
        dropBatchFailed = false
        let failure = pendingDropProviderFailure
        pendingDropProviderFailure = nil
        guard let failure, let route = DropTake.shared.route else {
            AppState.shared.dropDeliveryFailureMessage = nil
            return
        }
        let provider = TranscriptionProviderBrand.brand(for: route.account, in: .shared).label
        AppState.shared.dropDeliveryFailureMessage = failure == .localModelPreparing
            ? ProviderFailure.localModelPreparingMessage(OnDeviceSpeechModelStore.shared.currentPreparationTimeLeft())
            : failure.dropMessage(provider: provider)
        if let status = failure.keyStatus {
            KeyStatusStore.shared.set(status, for: route.account, at: Date())
        }
    }

    /// A take produced a transcript on its provider: a refusal recorded for
    /// that key by an earlier take is out of date. The next visit to
    /// Keys & models checks the key afresh.
    private func forgetDropKeyRefusal() {
        guard let account = DropTake.shared.route?.account, account != .thisMac,
              case .rejected = KeyStatusStore.shared.record(for: account)?.status else { return }
        KeyStatusStore.shared.forget(account)
    }

    private func discardPendingRetry() {
        DropTake.shared.pendingRetry = nil
        AppState.shared.dropDeliveryFailureMessage = nil
    }

    /// Explicit close only abandons a terminal failure.
    func dismissPendingDelivery() {
        guard AppState.shared.phase == .deliveryFailed, !DropTake.shared.retryInFlight else { return }
        DropTake.shared.invalidate()
        dropEdit.reset()
        AppState.shared.dropDeliveryFailureMessage = nil
        AppState.shared.phase = .idle
    }

    /// A refused paste stays bound to its own target and bypasses processing.
    private func retryRefusedPaste(_ pending: DropPasteRetry, generation: UInt64) async {
        var pending = pending
        if pending.needsInputField {
            guard let recipient = autoPasteEngine.retryRecipient() else {
                parkRefusedPaste(pending, refusal: .noInputField, targetApp: nil)
                return
            }
            pending.bind(to: recipient)
        }
        let edit = editTarget(for: pending.text, formatting: pending.formatting, recipient: pending.target,
                              allowRecheck: false)?.target
        let outcome = await autoPasteEngine.pasteWithOutcome(
            pending.text, formatting: pending.formatting, to: pending.target
        )
        guard generation == streamingSetupGeneration, !Task.isCancelled else { return }
        if !outcome.pasted, let refusal = outcome.refusal {
            parkRefusedPaste(pending, refusal: refusal, targetApp: pending.target?.name)
            return
        }
        if outcome.partialUnicode {
            var retry = pending
            retry.recordHistoryIfNeeded(using: dropHistoryRecorder, targetApp: pending.target?.name)
            reportPartialPaste(historyID: retry.historyID)
        }
        discardPendingRetry()
        if outcome.pasted {
            noteDeliveredDropForLanguageOffer(pending.rawTranscript)
            if let edit {
                offerDropEdit(edit)
                AppState.shared.phase = .idle
                return
            }
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard generation == streamingSetupGeneration else { return }
        if AppState.shared.phase == .inserting { AppState.shared.phase = .idle }
    }

    /// Claim the retry synchronously. Sleep or a new turn invalidates the
    /// claim before the task can start, deliver a result or clear anything.
    func retryPendingDelivery() {
        let take = DropTake.shared
        guard AppState.shared.phase == .deliveryFailed,
              Self.shouldBeginRetry(inFlight: take.retryInFlight, hasPendingRetry: take.pendingRetry != nil),
              let pending = take.pendingRetry else { return }
        let generation = take.generation
        take.retryInFlight = true
        switch pending {
        case .paste: AppState.shared.phase = .inserting
        case .processing, .editHistory: AppState.shared.phase = .verifying
        case .audio, .editAudio: AppState.shared.phase = .finishing
        }
        Task { @MainActor [weak self] in
            guard let self, generation == take.generation, !Task.isCancelled else { return }
            switch pending {
            case .paste(let paste):
                await self.retryRefusedPaste(paste, generation: generation)
            case .processing(let processing):
                await self.runPostProcessAndPaste(
                    rawText: processing.rawText, targetApp: processing.targetApp,
                    targetPID: processing.targetPID, mode: processing.mode
                )
            case .audio(let pcm, let app, let pid):
                await self.recoverViaBatch(pcm: pcm, targetApp: app, targetPID: pid)
            case .editAudio(let pcm, let app, let context):
                await self.recoverRecordedEdit(.degraded, pcm: pcm, context: context, app: app)
            case .editHistory(let retry, let context):
                if self.dropHistoryRecorder == nil, let store = try? SQLiteHistoryStore.shared() {
                    self.historyStore = store
                    self.dropHistoryRecorder = DropHistoryRecorder(store: store)
                    self.historyStripFeed = HistoryStripFeed(store: store)
                    self.historyInteraction = HistoryInteractionState()
                    self.assetsDirectory = try? HistoryStoreLocation.prepareAssetsDirectory()
                    self.copiedToastController = CopiedToastController()
                    self.prepareCopiedToastIfNeeded()
                }
                self.finishRecordedEdit(context, transcript: retry.rawText, app: retry.targetApp)
            }
            take.finishRetry(generation: generation, phase: AppState.shared.phase)
        }
    }

    /// The side-effect surface the batch-recovery state machine
    /// (`runBatchRecovery`) drives. Every effect arrives as a closure so the
    /// state machine can be unit-tested with spies instead of instantiating the
    /// AppKit-bound `AppDelegate`. Production wires these to the real phase,
    /// paste tail, retry-state, unauthorized handling, and telemetry;
    /// `DropBatchRecoveryTests`
    /// wires recorders.
    struct DropBatchRecoverySink {
        /// Move the on-screen Drop phase (`.finishing`, `.idle`, `.deliveryFailed`).
        var setPhase: (AppPhase) -> Void
        /// Deliver through the mode's processing + paste tail. False means the
        /// processing owner retained the transcript and displayed a retryable
        /// failure; recovery must not clear it or substitute a raw partial.
        var deliver: (String) async -> Bool
        /// Retain the captured PCM for a manual Retry after a failed batch.
        var retainForRetry: (Data) -> Void
        /// Clear any armed retry (on a successful delivery).
        var clearPendingRetry: () -> Void
        /// Close the turn's diagnostics with a failure reason.
        var failTelemetry: (String) -> Void
        /// The error the batch transcription ended with, before the take is
        /// parked as undelivered: the production sink turns a provider's
        /// refusal into the reason shown next to Retry.
        var noteBatchFailure: (Error) -> Void = { _ in }
        /// Paste a RAW transcript (the realtime partial) directly, bypassing
        /// cleanup — used only on the salvage rung. Async because the paste
        /// tail awaits AutoPaste.
        /// Returns whether the paste landed: a `false` lets `salvageOrFail` fall
        /// through to `.deliveryFailed` (retain for retry) instead of silently
        /// losing the dictation.
        var pasteRaw: (String) async -> Bool = { _ in true }
        /// After a refused raw-partial paste (`AutoPasteEngine.PasteRefusal`):
        /// park that text for a paste-only Retry. Returns whether it did;
        /// the parked take owns the phase (`.deliveryFailed` with its reason).
        var parkRefusedPartial: (String) -> Bool = { _ in false }
        /// A closed native field can park a raw partial in History without
        /// retaining audio for a retry into an editor that no longer exists.
        var saveUndeliveredPartial: (String) -> Bool = { _ in false }
        /// A Smart take must process recovered partials before delivering them.
        var requiresProcessingForPartial: Bool = false
        /// The take's latched provider, even if its key cannot be read now.
        var speechAccount: ProviderAccount? = nil
        var isCurrent: () -> Bool = { true }
    }

    /// Pure-ish state machine for degraded-Drop batch recovery (Task 7). Given
    /// the retained `pcm`, whether a batch transcriber is available, and an
    /// injected `transcribe` closure, it drives the `DropBatchRecoverySink`
    /// through the contractual arms:
    ///
    ///  - temporarily unavailable transcriber with audio → keep the pending recording;
    ///  - no audio / unsupported route → idle + `degraded_no_audio`;
    ///  - empty transcript → idle + `degraded_empty`, no paste, NO retry;
    ///  - success → `.finishing` then `deliver` exactly once, then idle, and
    ///    clear any pending retry;
    ///  - any other throw → keep the audio for retry + flip to
    ///    `.deliveryFailed` + `degraded_batch_failed`, and NEVER paste.
    ///
    /// Static + closure-driven so it is fully covered by `DropBatchRecoveryTests`
    /// without an `AppDelegate` instance; `recoverViaBatch` is the thin
    /// production wrapper that binds the real side effects.
    static func runBatchRecovery(
        pcm: Data,
        hasBatchTranscriber: Bool,
        deadline: BatchRecoveryDeadline = .production,
        transcribe: @escaping (Data) async throws -> String,
        sink: DropBatchRecoverySink
    ) async {
        guard sink.isCurrent() else { return }
        guard shouldAttemptBatchRecovery(
            hasAudio: !pcm.isEmpty,
            hasBatchTranscriber: hasBatchTranscriber
        ) else {
            if !pcm.isEmpty, ProviderBatchRoute.supportsBatch(sink.speechAccount) {
                parkFailedBatch(BatchTranscriptionUnavailable(), pcm: pcm, sink: sink)
            } else {
                sink.failTelemetry("degraded_no_audio")
                sink.setPhase(.idle)
            }
            return
        }
        sink.setPhase(.finishing)
        do {
            let raw = try await withBatchRecoveryDeadline(deadline) {
                guard sink.isCurrent() else { throw CancellationError() }
                try Task.checkCancellation()
                return try await transcribe(pcm)
            }
            guard sink.isCurrent() else { return }
            try Task.checkCancellation()
            if streamingTranscriptIsEmpty(raw) {
                // Empty recovered transcript: nothing to deliver and nothing
                // worth retrying — fail to idle WITHOUT pasting or arming retry.
                sink.failTelemetry("degraded_empty")
                sink.setPhase(.idle)
                return
            }
            guard await sink.deliver(raw), sink.isCurrent() else { return }
            // Delivery owns the phase tail (it ends at .idle); a successful
            // (re)delivery clears any armed retry from a prior failed attempt.
            sink.clearPendingRetry()
        } catch {
            parkFailedBatch(error, pcm: pcm, sink: sink)
        }
    }

    /// A live fragment can be minutes behind the audio. Pasting it would
    /// discard that audio and make an eventual full Retry duplicate words.
    // WHY: docs/decisions/2026-12-18-drop-audio-retry.md
    private static func parkFailedBatch(_ error: Error, pcm: Data, sink: DropBatchRecoverySink) {
        guard sink.isCurrent() else { return }
        guard !Task.isCancelled else {
            sink.failTelemetry("cancelled")
            sink.setPhase(.idle)
            return
        }
        sink.noteBatchFailure(error)
        sink.retainForRetry(pcm)
        sink.failTelemetry(error is BatchRecoveryTimeout ? "degraded_batch_timeout" : "degraded_batch_failed")
        sink.setPhase(.deliveryFailed)
    }

    /// Thrown by `withBatchRecoveryDeadline` when the batch-recovery transcribe
    /// exceeds its deadline. Typed so telemetry can distinguish a hang
    /// (`degraded_batch_timeout`) from an ordinary failure, and so external
    /// cancellation is never misreported as a timeout.
    struct BatchRecoveryTimeout: Error {}

    /// Deadline policy for the batch-recovery transcribe (rung 2 + manual
    /// Retry). A stuck decode used to wedge the island on "finishing…" —
    /// Drop hotkey `.noop`, Retry seemingly dead. 30 s end-to-end: generous
    /// for a legitimate multi-minute buffer, decisive for a hung one. `sleep`
    /// is injectable so tests can expire (or never expire) the deadline
    /// without wall-clock waits.
    /// WHY: docs/decisions/2026-07-22-hub-token-join-and-batch-recovery-deadline.md
    /// (closes the "app-level timeout" tail deferred in
    /// docs/decisions/2026-06-24-deliveryfailed-escapable-and-retry-robust.md).
    struct BatchRecoveryDeadline: Sendable {
        var seconds: TimeInterval
        var sleep: @Sendable (TimeInterval) async throws -> Void

        static let production = BatchRecoveryDeadline(seconds: 30) {
            try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
        }
    }

    /// Race `operation` against the deadline. The losing arm is cancelled.
    /// The operation's own errors — including `CancellationError` from an
    /// EXTERNAL cancel — surface untouched; only the deadline arm throws
    /// `BatchRecoveryTimeout`.
    static func withBatchRecoveryDeadline(
        _ deadline: BatchRecoveryDeadline,
        operation: @escaping @MainActor () async throws -> String
    ) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { @MainActor in try await operation() }
            group.addTask { @MainActor [sleep = deadline.sleep, seconds = deadline.seconds] in
                try await sleep(seconds)
                throw BatchRecoveryTimeout()
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw BatchRecoveryTimeout() }
            return first
        }
    }

    /// Unified Drop delivery ladder. Every non-cancelled turn outcome routes here;
    /// delivers the best available result and never loses dictation silently.
    /// Pure + closure-driven for `DropDeliveryResolverTests` (no AppDelegate).
    /// WHY: docs/superpowers/specs/2026-06-21-drop-delivery-resolver-design.md
    static func resolveDelivery(
        result: StreamingSessionResult,
        stopRequested: Bool = true,
        capturedPCM: Data,
        lastPartial: String,
        startedAt: Date = Date(),
        hasBatchTranscriber: Bool,
        deadline: BatchRecoveryDeadline = .production,
        transcribe: @escaping (Data) async throws -> String,
        sink: DropBatchRecoverySink
    ) async {
        guard sink.isCurrent() else { return }
        switch result {
        case .transcript(let text), .endpointDetected(let text):
            // A `.transcript` that resolved WITHOUT the user releasing
            // (stopRequested == false) is an abnormal/premature finish: the
            // upstream/provider closed the stream mid-hold (e.g. ElevenLabs'
            // keepalive cutting a long dictation at ~40 s), so `text` is a
            // truncated fragment — or empty — of a longer utterance whose full
            // audio is in `capturedPCM`. Recover the full audio via batch instead
            // of pasting the fragment / silence-guarding it away; the realtime
            // text is carried as the salvage fallback (the longer of it and the UI
            // partial) so we never deliver LESS than the live stream produced.
            // `.endpointDetected` (provider VAD end-of-speech) is a legitimate
            // auto-finish and is exempt — it always delivers its realtime text.
            // WHY: docs/decisions/2026-06-22-longhold-upstream-close-truncation.md
            if case .transcript = result, !stopRequested {
                await recoverOrSalvage(
                    pcm: capturedPCM,
                    lastPartial: text.count >= lastPartial.count ? text : lastPartial,
                    hasBatchTranscriber: hasBatchTranscriber,
                    deadline: deadline,
                    transcribe: transcribe, sink: sink)
                return
            }
            if streamingTranscriptIsEmpty(text) {
                sink.failTelemetry("silence_guard"); sink.setPhase(.idle); return
            }
            let latencyMs = Int(Date().timeIntervalSince(startedAt) * 1000)
            os_log(
                "streaming transcribe ok chars=%{public}d latency_ms=%{public}d",
                log: log, type: .info,
                text.count, latencyMs
            )
            guard await sink.deliver(text), sink.isCurrent() else { return }             // rung 1
            // A successful realtime delivery clears any retry armed by a PRIOR
            // failed take (parity with the batch rung), so stale PCM never
            // lingers across turns.
            sink.clearPendingRetry()
        case .cancelled:
            sink.failTelemetry("cancelled"); sink.setPhase(.idle)
        case .failed(let error) where error.onDeviceModelError != nil:
            // The model on this Mac is still loading, or did not load. The
            // batch rung would run the same model again, so the take ends
            // with the model's reason and Retry over the kept audio.
            // WHY: .project-docs/decisions/2026-11-28-on-device-model-preparation.md
            if let local = error.onDeviceModelError { sink.noteBatchFailure(local) }
            await recoverOrSalvage(
                pcm: capturedPCM, lastPartial: lastPartial,
                hasBatchTranscriber: hasBatchTranscriber,
                deadline: deadline,
                skipBatchReason: Self.localModelFailureReason(error),
                transcribe: transcribe, sink: sink)
        case .failed, .degraded:
            await recoverOrSalvage(
                pcm: capturedPCM, lastPartial: lastPartial,
                hasBatchTranscriber: hasBatchTranscriber,
                deadline: deadline,
                transcribe: transcribe, sink: sink)
        }
    }

    static func localModelFailureReason(_ error: StreamingSessionError) -> String {
        switch error {
        case .localModelPreparing: return "local_model_preparing"
        case .localModelNoText: return "local_model_no_text"
        default: return "local_model_failed"
        }
    }

    /// Prefer a complete batch. A failed request keeps the audio for Retry.
    /// A skipped or silent batch can still salvage the live words.
    private static func recoverOrSalvage(
        pcm: Data, lastPartial: String, hasBatchTranscriber: Bool,
        deadline: BatchRecoveryDeadline = .production,
        skipBatchReason: String? = nil,
        transcribe: @escaping (Data) async throws -> String, sink: DropBatchRecoverySink
    ) async {
        /// `armRetry: false` means the batch rung already SUCCEEDED and returned
        /// an empty transcript — the audio reached the provider and it heard no
        /// speech. Retry re-runs that same batch, so it can only come back empty
        /// again; arming it would park "Couldn't deliver — offline" on what is
        /// really silence. Such turns idle quietly (rung 1 does the same via
        /// `silence_guard`) and report `batchFailureReason` verbatim.
        /// WHY: docs/decisions/2026-07-26-empty-batch-is-silence-not-offline.md
        func salvageOrFail(
            batchFailureReason: String = "degraded_batch_failed",
            armRetry: Bool = true
        ) async {
            // The manual Retry armed by `retainForRetry` (.deliveryFailed →
            // `recoverViaBatch`) re-transcribes the retained PCM in batch.
            if !streamingTranscriptIsEmpty(lastPartial) {
                if sink.requiresProcessingForPartial {
                    if await sink.deliver(lastPartial), sink.isCurrent() { sink.clearPendingRetry() }
                    return
                }
                let pasted = await sink.pasteRaw(lastPartial)          // rung 3
                guard sink.isCurrent(), !Task.isCancelled else { return }
                if pasted {
                    sink.failTelemetry("salvaged_partial")
                } else if sink.parkRefusedPartial(lastPartial) {
                    // Retry pastes the kept partial; no audio retry needed.
                    sink.clearPendingRetry()
                    sink.failTelemetry("salvaged_partial_paste_refused")
                } else if sink.saveUndeliveredPartial(lastPartial) {
                    sink.clearPendingRetry()
                    sink.failTelemetry("local_editor_unavailable")
                    sink.setPhase(.idle)
                } else if !pcm.isEmpty && armRetry {
                    // The raw-partial paste itself failed (pasteboard write /
                    // modifier timeout). Don't silently lose the dictation —
                    // retain the audio and surface .deliveryFailed for a retry.
                    sink.retainForRetry(pcm)
                    sink.failTelemetry("salvaged_partial_paste_failed")
                    sink.setPhase(.deliveryFailed)
                } else {
                    // Paste failed and nothing to retain — idle is the only
                    // honest outcome, but flag it distinctly from a clean
                    // salvage.
                    sink.failTelemetry("salvaged_partial_paste_failed")
                    sink.setPhase(.idle)
                }
            } else if !pcm.isEmpty && armRetry {
                sink.retainForRetry(pcm)
                sink.failTelemetry(batchFailureReason)
                sink.setPhase(.deliveryFailed)                         // rung 4
            } else {
                // No retryable audio (empty PCM), or a batch that
                // succeeded-but-empty — the latter carries its own reason.
                sink.failTelemetry(armRetry ? "degraded_no_audio" : batchFailureReason)
                sink.setPhase(.idle)
            }
        }
        if let skipBatchReason {
            await salvageOrFail(batchFailureReason: skipBatchReason); return
        }
        guard sink.isCurrent() else { return }
        guard shouldAttemptBatchRecovery(
            hasAudio: !pcm.isEmpty,
            hasBatchTranscriber: hasBatchTranscriber
        ) else {
            // A missing key, model or original server may return before Retry.
            if !pcm.isEmpty, ProviderBatchRoute.supportsBatch(sink.speechAccount) {
                parkFailedBatch(BatchTranscriptionUnavailable(), pcm: pcm, sink: sink)
            } else {
                await salvageOrFail()
            }
            return
        }
        sink.setPhase(.finishing)
        do {
            let raw = try await withBatchRecoveryDeadline(deadline) {  // rung 2
                guard sink.isCurrent() else { throw CancellationError() }
                try Task.checkCancellation()
                return try await transcribe(pcm)
            }
            guard sink.isCurrent() else { return }
            try Task.checkCancellation()
            if streamingTranscriptIsEmpty(raw) {
                // Batch SUCCEEDED with an empty transcript = no speech in the
                // audio, not a delivery failure. Salvage a partial if there is
                // one, otherwise idle — never arm a Retry that re-uploads the
                // same silence.
                await salvageOrFail(batchFailureReason: "degraded_empty", armRetry: false)
                return
            }
            guard await sink.deliver(raw), sink.isCurrent() else { return }
            sink.clearPendingRetry()
        } catch {
            parkFailedBatch(error, pcm: pcm, sink: sink)
        }
    }

    // MARK: - Meeting Notes coordinator

    /// Instantiates the Stage 1a wiring shell and publishes a weak ref
    /// through `AppState.meetingsCoordinator` so the rest of the app
    /// (status menu, future Stage 4 hotkey guard) can read coordinator
    /// state without reaching into the app delegate.
    ///
    /// `start()` is intentionally NOT called here. `startReady()` invokes it
    /// so it only runs after permissions match the rest of the ready-state
    /// subsystems. When `MeetingsConfig.isEnabled` is `false` `start()` is a
    /// logged no-op.
    private func installMeetingsCoordinator() {
        let config = MeetingsConfig()
        // PoC switch: use process-level meeting-context probe instead of
        // device-level mic probe. Teams keeps `com.microsoft.teams2.modulehost`
        // claiming the input device after the user leaves a call (for
        // quick rejoin / huddle), so device-level "mic in use" stays
        // true → detector never sees a session boundary, recorder never
        // auto-finalizes. Process-level "is a meeting-context bundle
        // recording" releases promptly on leave. Drop-in: conforms to
        // the same `MicInUseProbing` protocol downstream relies on.
        let micProbe: MicInUseProbing = MeetingContextActiveProbe()
        let vadAdapter = SileroVADAdapter()
        let report: @MainActor @Sendable (String) -> Void = { message in
            Task { @MainActor in
                let alert = NSAlert()
                alert.messageText = "Meeting Recording"
                alert.informativeText = message
                ConfirmationPanel(alert, symbol: "waveform").run()
            }
        }
        let outputUnavailable: @MainActor @Sendable () -> Void = {
            report("System audio capture failed. Check System Audio Recording access and the output device.")
        }
        let systemAudioSource = CoreAudioSystemAudioSource(onUnavailable: outputUnavailable)
        let vadProbe = SystemAudioVADProbe(
            vad: vadAdapter,
            audioSource: systemAudioSource,
            onUnavailable: outputUnavailable
        )
        let detector = MeetingDetector(
            micProbe: micProbe,
            vadProbe: vadProbe,
            config: config,
            frontmostDetector: FrontmostAppDetector()
        )
        // Stage 3: pill + prerecord buffer wiring. Both are constructed
        // unconditionally so the AppDelegate launch path stays simple;
        // the coordinator gates on `MeetingsConfig.isEnabled` before
        // any of them does observable work. When the feature flag is
        // off the pill panel never orders front (its `applyState`
        // observer sees `.hidden` only) and the buffer never receives
        // an `append` call.
        let buffer = PrerecordBuffer(
            sampleRate: 16_000,
            capacitySeconds: MeetingsConfig.prerecordBufferCapacitySeconds
        )
        let pill = MeetingPillController(buffer: buffer)
        let pillPanel = MeetingPillPanel(controller: pill)
        // Recorder factory. Builds a real `MeetingRecorder` wired to
        // audio-only mic capture and the CoreAudio system-audio fan-out.
        // The staging directory lives under Application Support so chunks
        // survive app restarts (launch recovery picks them back up from
        // disk).
        let stagingRoot = Self.meetingsStagingRoot()
        let recorderFactory: MeetingsCoordinator.RecorderFactory = { meetingId in
            MeetingRecorder(
                micSource: MicCaptureSource(onUnavailable: {
                    report("Microphone capture stopped. Check the input device or select another microphone.")
                }),
                systemSource: vadProbe,
                micInUseProbe: micProbe,
                stagingRoot: stagingRoot
            )
        }
        // Local store + coordinator wire. Store init can throw on
        // filesystem failure (cannot create Application Support dir, SQLite
        // open fails) — degrade gracefully: log and proceed without a store.
        let store: MeetingsStore?
        do {
            store = try MeetingsStore(
                rootDirectory: MeetingsStore.defaultRootDirectory()
            )
        } catch {
            os_log(
                "MeetingsStore init failed (%{public}@) — running in degraded mode",
                log: Self.log, type: .error,
                String(describing: error)
            )
            store = nil
        }
        let coordinator = MeetingsCoordinator(
            config: config,
            detector: detector,
            pill: pill,
            buffer: buffer,
            recorderFactory: recorderFactory,
            stagingRoot: { stagingRoot },
            meetingsStore: store,
            todoStore: { .shared },
            directProcessor: MeetingBYOKProcessor(),
            meetingsEnabled: { UserPreferencesCache.shared.currentMeetingsEnabled },
            enableMeetingsCapability: { UserPreferencesCache.shared.setMeetingsEnabled(true) }
        )
        coordinator.onRecordingProblem = report
        self.meetingsCoordinator = coordinator
        self.meetingsStore = store
        self.meetingPillController = pill
        self.meetingPillPanel = pillPanel
        self.meetingPrerecordBuffer = buffer
        AppState.shared.meetingsCoordinator = coordinator

        // Start draining coordinator events so a freshly transcribed
        // meeting refreshes the open Meetings window without polling
        // the store.
        installMeetingsEventConsumer(coordinator: coordinator)

        // An audio file dropped on the island becomes a meeting.
        // WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
        let fileImports = MeetingFileImportController(
            stageFile: { [weak coordinator] url, mode in
                await coordinator?.stageAudioFile(at: url, mode: mode) ?? .failure(.unavailable)
            },
            processStaged: { [weak coordinator] id in
                await coordinator?.processStagedAudioFile(id) ?? .refused(.unavailable)
            },
            publish: { AppState.shared.meetingImportStatus = $0 },
            publishStaging: { AppState.shared.meetingImportStaging = $0 }
        )
        let dropZone = MeetingFileDropZone(
            // Closing the eye also disables the hover drop area.
            isEnabled: { [weak coordinator] in
                !DisplayPreferences.shared.hideIslandHoverWidgets && coordinator?.canImportAudioFiles == true
            },
            // Asked before the area says "Added": the first reason none of
            // the files can be taken, or nil when at least one can.
            refusal: { [weak coordinator] urls in
                guard let coordinator else { return .unavailable }
                return await coordinator.audioFilesRefusal(urls)
            },
            onDrop: { [weak fileImports] in fileImports?.accept($0, mode: $1) ?? false }
        )
        dropZone.start()
        self.meetingFileImportController = fileImports
        self.meetingFileDropZone = dropZone

        // Recover anything left in the staging dir by a previous run that
        // crashed or quit (a fully recorded meeting whose processing never
        // finished). Idempotent: noop once the staging dir is fully drained.
        coordinator.resumePendingProcessingOnLaunch()
    }

    /// Starts the Case broker socket. Only a packaged app serves it (tests
    /// and `swift run` never do); the helper is trusted by the cdhash of
    /// `Contents/Helpers/whytap` in this same bundle. Approve requests show the
    /// island prompt (`CaseApprovalController`).
    private func installCaseBroker() {
        guard caseBrokerServer == nil, Bundle.main.bundleURL.pathExtension == "app",
              let bundleID = Bundle.main.bundleIdentifier
        else { return }
        let inspector = CaseSystemProcessInspector()
        let controls = AppControlController(meetings: AppControlMeetings(
            source: { [weak self] in self?.meetingsStore },
            open: { [weak self] id in self?.showMeetingNote(id: id) ?? .unavailable }),
            connectors: AgentSourcesGate.isEnabled ? SourcesController.shared : nil)
        appControlController = controls
        // The built-in agent uses this same controller in process: one
        // allowlist, one write lock. Its user is at this Mac, so meetings
        // need no harness prompt. WHY:
        // .project-docs/decisions/2026-11-22-native-agent-app-control.md
        // The Agent can search only reviewed connectors. External setup
        // requests share the Settings controller but never join this catalog.
        // WHY: .project-docs/decisions/2026-12-23-agent-connectors.md
        if AgentSourcesGate.isEnabled {
            NativeAgentSources.installed = { SourcesController.shared.agentCatalog() }
        }
        let approvals = CaseApprovalController()
        caseApprovalController = approvals
        caseApprovalPanel = CaseApprovalPanel(controller: approvals)
        approvals.$keyDecision.assign(to: &AppState.shared.$caseDecision)
        // The interactive prompt only: Escape, idle-hide and the drawer
        // follow it, and its key tap stops with the answer.
        caseApprovalCancellable = approvals.$current
            .map { $0 != nil }
            .removeDuplicates()
            .sink { active in AppState.shared.caseApprovalActive = active }
        approvals.$current
            .map { $0 != nil && $0?.harness == nil }
            .removeDuplicates()
            .assign(to: &AppState.shared.$caseKeyApprovalActive)
        // The connected confirmation is the same attached card: the island
        // keeps its square bottom edge until it leaves too. Geometry only.
        caseCardCancellable = approvals.$current
            .combineLatest(approvals.$connected)
            .map { $0?.harness != nil || $1 != nil }
            .removeDuplicates()
            .sink { attached in AppState.shared.caseCardAttached = attached }
        // Answers are per Mac, in this app's Keychain.
        // WHY: .project-docs/decisions/2026-11-20-harness-access.md
        let harnessStore = HarnessAccessStore(
            persistence: HarnessAccessKeychain(service: BuildConfig.keychainService),
            seal: HarnessAccessSealFile(url: CaseBrokerPaths.socketURL(bundleID: bundleID)
                .deletingLastPathComponent().appendingPathComponent("harness-access-seal.json")))
        harnessAccessStore = harnessStore
        HarnessAccessStore.active = harnessStore
        let harnessGate = HarnessAccessGate(
            resolver: HarnessCallerResolver(inspector: inspector), store: harnessStore, presenter: approvals,
            dropLive: dropLiveFeed)
        // Feed teardown does not depend on the diagnostic trace: a take that
        // went idle or parked for Retry has no live words, whatever path got it there.
        // WHY: .project-docs/decisions/2026-11-24-drop-live-for-dictation-clients.md
        dropLiveFeed.endTakes(on: AppState.shared.$phase.map { String(describing: $0) }.eraseToAnyPublisher())
        let broker = CaseBroker(
            service: CaseVaultService.shared,
            resolver: CaseSystemCallerResolver(
                inspector: inspector,
                builtInOpenCodePIDs: { CaseBuiltInAgentProcesses.shared.pids }),
            approvals: approvals,
            authenticator: LocalCaseAuthenticator(),
            appControl: { [controls] request in await controls.handle(request) },
            harnessAccess: { [harnessGate] request, peerPID, perform in
                await harnessGate.handle(request, peerPID: peerPID, perform: perform)
            })
        NativeAgentAppControl.installed = NativeAgentAppControl.pluginHandler(controls: controls, broker: broker)
        // Only a foreground conversation can own an editable object. Keep
        // these callbacks out of AppControlController and the broker.
        // WHY: .project-docs/decisions/2026-12-26-agent-objects.md
        AgentWorkspace.installed = AgentFeatureActions(
            open: { [weak self] turn, destination in
                guard let self else { throw AgentWorkError.unavailable }
                try turn.validate()
                if let target = AgentPanelTarget(workspace: destination) {
                    switch try await self.showAgentPanel(target, work: turn) {
                    case .shown: return
                    case .busy: throw AgentWorkError.busy
                    case .unconfirmed: throw AgentWorkError.issue("unconfirmed", "Couldn’t confirm the panel opened.")
                    case .unavailable, .declined: throw AgentWorkError.unavailable
                    }
                }
                self.registerIslandHotkeyActivity()
                switch destination {
                case .panel(let panel):
                    if panel == .tasks, TodoFloatingController.shared.reveal() { return }
                    self.hoverPanelRequestToken += 1
                    AppState.shared.programmaticHoverExpansion = true
                    AppState.shared.programmaticHoverPanelRequest = HoverPanelRequest(
                        panel: panel, token: self.hoverPanelRequestToken)
                case .feature(let feature):
                    let window = self.ensureSettingsWindowController()
                    guard !window.isEditingNote else { throw AgentWorkError.busy }
                    window.show(tab: .features)
                    window.selection.open(feature)
                case .settings(let tab):
                    guard self.settingsWindowController?.isEditingNote != true else { throw AgentWorkError.busy }
                    self.openSettingsWindow(tab: tab)
                case .tool(let tool):
                    let effect = HoverSlotRouter.effect(for: tool)
                    if [.openSettings, .openHotkeys, .openNotes].contains(effect),
                       self.settingsWindowController?.isEditingNote == true { throw AgentWorkError.busy }
                    effect.invoke(on: IslandPanel.shared.actions)
                }
            },
            history: { [weak self] in self?.historyStore },
            meetings: { [weak self] in self?.meetingsCoordinator },
            notes: { [weak self] in self?.meetingsStore },
            subtitles: { [weak self] in self?.ensureTranslationController() }
        ).workspace()
        let server = CaseBrokerServer(
            socketURL: CaseBrokerPaths.socketURL(bundleID: bundleID),
            broker: broker,
            inspector: inspector,
            helperURL: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/whytap"))
        do {
            try server.start()
            caseBrokerServer = server
        } catch {
            os_log("case_broker start_failed", log: Self.lifecycleLog, type: .error)
        }
    }

    /// Builds the volume-duck controller (+ CoreAudio volume reader and fader)
    /// and subscribes it to recording state. The controller reads
    /// `VolumeDuckConfig.isEnabled` fresh on every transition (live Settings
    /// toggle, no relaunch). Volume is moved through CoreAudio's device scalar —
    /// no audio capture, no TCC grant. It restores only if WE lowered it (see
    /// `VolumeDuckController`).
    private func installVolumeDuck() {
        let config = VolumeDuckConfig()
        let volume = SystemOutputVolume()
        let fader = VolumeFader(write: { value, device in volume.setVolume(value, device: device) })
        let controller = VolumeDuckController(
            toggleEnabled: { config.isEnabled },
            readOutput: { volume.currentOutput() },
            fade: { from, to, duration, device in
                fader.fade(from: from, to: to, duration: duration, on: device)
            },
            activeFade: { fader.active },
            cancelFade: { fader.cancel() }
        )
        self.systemOutputVolume = volume
        self.volumeFader = fader
        self.volumeDuckController = controller

        installVolumeDuckObserver()
    }

    /// Drives `VolumeDuckController.update(recording:)` from recording state.
    /// Both the Drop flow (`$phase == .recording`) and the agent voice flow
    /// lower the volume. The Agent listens for as long as its key is held, so
    /// a reply in between must not bring the sound back. A short trailing
    /// debounce absorbs the rapid toggles a Drop hold-release produces.
    private func installVolumeDuckObserver() {
        let appState = AppState.shared
        // Merge both phase publishers into a single "something changed" signal;
        // the closure re-reads recording state fresh, so the merged value is
        // irrelevant (mapped to Void). The initial emission (phase == .idle)
        // computes `recording == false`, an idempotent no-op while not ducked —
        // so no `dropFirst()` is needed.
        let phaseChanges = appState.$phase.map { _ in () }
        let agentPhaseChanges = appState.$agentPhase.map { _ in () }
        let listeningChanges = appState.$agentLiveListening.map { _ in () }
        phaseChanges
            .merge(with: agentPhaseChanges, listeningChanges)
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] in
                guard let self else { return }
                let state = AppState.shared
                self.volumeDuckController?.update(recording: VolumeDuckController.records(
                    drop: state.phase, agent: state.agentPhase, listening: state.agentLiveListening))
            }
            .store(in: &volumeDuckCancellables)
    }

    /// Drains `coordinator.events` and refreshes the open Meetings
    /// window whenever a meeting lands. Detached `Task` because the loop
    /// runs for the lifetime of the app; cancelled on terminate.
    private func installMeetingsEventConsumer(coordinator: MeetingsCoordinator) {
        meetingsEventConsumer?.cancel()
        meetingsEventConsumer = Task { [weak self] in
            for await event in coordinator.events {
                guard !Task.isCancelled else { return }
                self?.handleMeetingsCoordinatorEvent(event)
                await MeetingReadyNotifications.shared.receive(event)
            }
        }
    }

    private func handleMeetingsCoordinatorEvent(_ event: MeetingsCoordinatorEvent) {
        switch event {
        case .newMeetingAvailable, .meetingTranscriptAvailable, .meetingFailed:
            switch event {
            case .meetingFailed(let id, _):
                ModelRecoveryCenter.shared.resolveMeeting(id)
                let audio = meetingsCoordinator?.recoverableAudio(id)
                let item = ModelRecovery(.meetings, failure: ModelFailure(.unknown))
                item.meetingID = id
                item.caption = audio?.retentionMessage ?? "Open the meeting to check the saved transcript and retry."
                item.action = "Open meeting"
                item.operation = { [weak self] _ in
                    guard let self, case .shown = self.showMeetingNote(id: id) else { throw CancellationError() }
                    return nil
                }
                ModelRecoveryCenter.shared.offer(item)
            case .meetingTranscriptAvailable(let id), .newMeetingAvailable(let id):
                ModelRecoveryCenter.shared.resolveMeeting(id)
            }
            // Refresh the open Meetings window so a new row appears in
            // the sidebar without forcing the user to close and reopen.
            // Reading the private storage on the coordinator avoids
            // constructing the window lazily — we only want to refresh
            // if it has already been opened once.
            meetingsCoordinator?.refreshOpenWindowIfNeeded()
        }
    }

    /// Application Support root for staging chunks. Spec / plan:
    /// `~/Library/Application Support/Sidekey/meetings-staging/`.
    private static func meetingsStagingRoot() -> URL {
        let supportRoot = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return supportRoot
            .appendingPathComponent("Sidekey", isDirectory: true)
            .appendingPathComponent("meetings-staging", isDirectory: true)
    }

    /// Subscribes to `DisplayPreferences.hideHelpers` so the floating
    /// `KeybindingsHintPanel` is closed when the user enables "Hide
    /// Helpers" and reopened (when the orb is on-screen) when the
    /// toggle flips back off. The three SwiftUI-hosted helper chips
    /// (`OrbActionsView`, `AgentResponsePanel`'s close row,
    /// `UsefulLinksBlockView`'s rolling chip) observe the preference
    /// directly through `@ObservedObject` and don't need a sink here.
    ///
    /// `dropFirst()` limits this sink to changes after startup.
    private func installDisplayPreferenceObserver() {
        DisplayPreferences.shared.$hideHelpers
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] hidden in
                guard let self else { return }
                if hidden {
                    self.keybindingsHintPanel?.close()
                    self.keybindingsHintPanel = nil
                } else if self.panel != nil {
                    // Only reopen if the orb is currently visible —
                    // otherwise we'd resurrect the hint before the
                    // floating panel ecosystem exists (e.g. before
                    // launch finishes).
                    self.showKeybindingsHintIfNeeded()
                }
            }
            .store(in: &cancellables)
    }

    /// Stand up the Dynamic Island idle-hide controller and its bridges, once.
    /// Idempotent — called after `IslandPanel.shared.show()` from both the ready
    /// startup and wake paths, but only the first call installs.
    ///
    /// Three bridges (spec §7.2 / §7.3):
    ///   * controller.$visibility → `AppState.idleVisibility` (drives the fade +
    ///     the panel's hit-rect collapse).
    ///   * AppState blockers + agent flow → `controller.updateBusy` (holds
    ///     `.active` while any blocker is up).
    ///   * panel mouse-activity / hover → `controller.registerActivity` /
    ///     `setHovered` (wake + B10 hover blocker). No event payload crosses —
    ///     invariant #2.
    private func installIslandIdleControllerIfNeeded() {
        guard islandIdleController == nil else { return }
        let controller = IslandIdleController(
            isEnabled: { [weak self] in self?.islandIdlePreferences.isEnabled ?? true }
        )
        islandIdleController = controller
        islandIdleCancellables.removeAll()

        // React to the Settings auto-hide toggle: a disable must un-hide the
        // island at once (not wait for the next hover/hotkey), an enable starts
        // a fresh idle window. The preference setter posts this only on a real
        // change (no spurious pokes).
        NotificationCenter.default.publisher(
            for: IslandIdlePreferences.didChangeNotification
        )
        .receive(on: RunLoop.main)
        .sink { [weak controller] _ in controller?.settingsDidChange() }
        .store(in: &islandIdleCancellables)

        // Publish visibility into AppState for the view + panel. SYNCHRONOUS
        // delivery on purpose: the controller is @MainActor, so the value is
        // already published on main — a `.receive(on: RunLoop.main)` hop here
        // deferred the WAKE by a runloop turn (and RunLoop-scheduled delivery
        // stalls in tracking modes), which read as visible lag when hovering
        // over the light.
        controller.$visibility
            .removeDuplicates()
            .sink { visibility in
                AppState.shared.setIdleVisibility(visibility)
            }
            .store(in: &islandIdleCancellables)

        // Recompute the blocker disjunction whenever AppState or the agent flow
        // store changes. `objectWillChange` fires BEFORE the value mutates, so
        // hop a runloop tick to read the settled state (mirrors the panel's
        // `subscribeToAgentFlow`).
        let recomputeBusy: () -> Void = { [weak self, weak controller] in
            guard let self, let controller else { return }
            controller.updateBusy(self.currentIslandIdleBlockers().isBusy)
        }
        AppState.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { _ in DispatchQueue.main.async(execute: recomputeBusy) }
            .store(in: &islandIdleCancellables)
        // The panel rebinds this bridge whenever the agent replaces its store.
        IslandPanel.shared.onAgentFlowChange = recomputeBusy
        LocalNotificationHub.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { _ in DispatchQueue.main.async(execute: recomputeBusy) }
            .store(in: &islandIdleCancellables)
        // Push the initial blocker state so a launch that is already busy
        // (e.g. an update pill already up) starts held.
        recomputeBusy()

        // Wake + hover blocker from the panel's mouse routing.
        IslandPanel.shared.onIslandMouseActivity = { [weak controller] in
            controller?.registerActivity()
        }
        IslandPanel.shared.onIslandHoverChange = { [weak controller] hovered in
            controller?.setHovered(hovered)
        }
        IslandPanel.shared.onIslandDrawerChange = { [weak controller] expanded in
            controller?.setDrawerExpanded(expanded)
        }
    }

    /// A brightness key changed the island display: show the Display strip briefly, without
    /// keyboard focus. While the island cannot expand the level still changes, without the strip.
    private func showBrightnessGlance() {
        registerIslandHotkeyActivity()
        let appState = AppState.shared
        guard IslandHoverPolicy.allowsExpansion(
            meetingSuggestionActive: appState.meetingSuggestionActive,
            meetingRecordingActive: appState.meetingRecordingActive,
            agentFlowActive: IslandPanel.shared.agentFlow.blocksHoverDrawer(dropTargetsDrawer: false),
            caseApprovalActive: appState.caseApprovalActive || appState.layoutSwitchCardAttached
        ) else { return }
        appState.programmaticHoverExpansion = true
        hoverPanelRequestToken += 1
        appState.programmaticHoverPanelRequest = HoverPanelRequest(
            panel: .brightness, token: hoverPanelRequestToken, isGlance: true
        )
    }

    /// Register a hotkey activation as island activity (spec §4.2): resets the
    /// idle timer and wakes a hidden island instantly. Called from each hotkey
    /// handler. Blocker-flipping hotkeys (Drop / Agent / Meeting / Hover) also
    /// wake via the busy bridge, but this covers non-blocker hotkeys (Help /
    /// History) and keeps the pill alive for the full timeout while the user
    /// interacts. Carries NO keystroke content — invariant #2.
    private func registerIslandHotkeyActivity() {
        islandIdleController?.registerActivity()
    }

    /// Snapshot the AppState-sourced idle blockers (spec §3). B10 (mouse-over)
    /// is fed separately via the panel, so it is not read here.
    private func currentIslandIdleBlockers() -> IslandIdleBlockers {
        let appState = AppState.shared
        return IslandIdleBlockers(
            dropFlowActive: appState.phase != .idle,
            agentPhaseActive: appState.agentLiveActive || appState.agentPhase != .idle,
            agentPanelVisible: IslandPanel.shared.agentFlow.isActive,
            meetingSuggestionActive: appState.meetingSuggestionActive,
            meetingRecordingActive: appState.meetingRecordingActive,
            meetingImportVisible: appState.meetingImportStatus != nil,
            updateAvailable: appState.updateAvailable != nil,
            justUpdatedVisible: appState.justUpdatedVersion != nil,
            rightModifierHeld: appState.rightCommandHeld || appState.rightOptionHeld,
            programmaticHoverExpansion: appState.programmaticHoverExpansion,
            notificationActive: LocalNotificationHub.shared.current != nil,
            caseDecisionVisible: appState.caseDecision != nil || appState.casePin != nil,
            caseApprovalActive: appState.caseApprovalActive || appState.layoutSwitchCardAttached
                || appState.adaptiveCardAttached
        )
    }

    // MARK: - Boot output

    private func printBanner() {
        print("Whytap v0.1")
        print("Hotkey: \(HotkeyPreferences.shared.dropVoiceShortcut.title)")
    }

    private func reportPermissions() {
        // Drop hotkey: Carbon `RegisterEventHotKey` (`CarbonHotkeyMonitor`),
        // gated by Accessibility. Agent gesture: `NSEvent` global monitor,
        // also Accessibility. Synth Cmd+V paste: `CGEvent.post` on
        // `.cghidEventTap`. On Tahoe consumer macOS there is no separate
        // "Post Event" pane in System Settings — Accessibility is the
        // actual gate, and `CGPreflightPostEventAccess` returns false on
        // adhoc-signed dev builds even when the post works. The
        // Post-Event print line is kept as advisory diagnostics; the
        // engine no longer guards on it.
        let axGranted = PermissionsHelper.accessibilityGranted(prompt: false)
        let postEventStatus = PermissionsHelper.postEventAccessGranted(prompt: false)
        let micStatus = PermissionsHelper.microphoneStatus()

        print("Permissions:")
        print("  [\(axGranted ? "ok" : "missing")] Accessibility")
        print("  [\(postEventStatus ? "ok" : "preflight-false")] Post Event (advisory)")
        let micLabel: String
        switch micStatus {
        case .authorized: micLabel = "ok"
        case .denied: micLabel = "denied"
        case .restricted: micLabel = "restricted"
        case .notDetermined: micLabel = "will-prompt"
        @unknown default: micLabel = "unknown"
        }
        print("  [\(micLabel)] Microphone")

    }
}
