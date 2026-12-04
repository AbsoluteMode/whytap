import Combine
import Foundation
import os.log
import Sparkle

/// A value-typed snapshot of an in-flight Sparkle update. Published via
/// `AppState.updateAvailable` so the Dynamic Island right band renders the
/// pill and invokes `install()` / `dismiss()` on user action without ever
/// importing Sparkle types.
///
/// The flow is the download-on-action path enabled by
/// `automaticallyDownloadsUpdates = false` on `SPUUpdater`:
///
///   1. Sparkle discovers an update during an hourly scheduled check → host
///      publishes a `PendingUpdate` with
///      `stage == .available(download:)`. The pill shows «Update»; NO download
///      starts yet.
///   2. User clicks «Update» → `download()` fires the held `updateFound` reply
///      directly with `.install` via `driver.invokeDownload()` using the held
///      appcast item. Bytes arrive → pill transitions to
///      `.downloading(fractionCompleted:)`.
///   3. Download finishes → install and relaunch only if the app is idle and
///      this session's user requested the download. Otherwise publish Ready
///      with Restart / Later actions. Returning to idle never triggers a restart.
///
/// The `.available` pill also exposes ✕ (`hide` closure), which only hides
/// the pill until the next launch. Sparkle never records a skipped version:
/// the driver keeps the held reply and Settings keeps an Update button.
/// WHY: .project-docs/decisions/2026-11-21-settings-update-button.md
///
/// `Equatable` compares version, build, stage tag and deferral explanation
/// so SwiftUI diffing stays stable across closure captures.
struct PendingUpdate: Equatable {

    /// Visual stage carried by the pill. Implementation closures live on
    /// the `readyToInstall` case so they are statically impossible to
    /// invoke while the update is still downloading.
    enum Stage: Equatable {
        /// Update discovered but NOT downloaded. The pill shows «Update»; the
        /// `download` closure fires the held `updateFound` reply with `.install`
        /// via `driver.invokeDownload()`, starting the download immediately.
        case available(download: () -> Void)
        /// Bytes in flight. `fractionCompleted` drives the island indicator.
        /// Also covers the brief auto-install phase after the download
        /// finishes (the pill keeps the downloading visual — no separate
        /// install step is surfaced).
        case downloading(fractionCompleted: Double)
        /// Download verified by Sparkle; install waits for a safe explicit retry
        /// when the app was busy, or when a previous session downloaded it.
        case readyToInstall(install: () -> Void)

        static func == (lhs: Stage, rhs: Stage) -> Bool {
            switch (lhs, rhs) {
            case (.available, .available): return true
            case (.downloading, .downloading): return true
            case (.readyToInstall, .readyToInstall): return true
            default: return false
            }
        }
    }

    /// `SUAppcastItem.displayVersionString` — i.e. `CFBundleShortVersionString`
    /// (e.g. "0.5.2"). Used by the pill UI.
    let displayVersion: String

    /// `SUAppcastItem.versionString` — i.e. `CFBundleVersion` / Sparkle build
    /// (e.g. "1207"). Acts as update identity; the display version may
    /// stay the same across multiple prod builds.
    let buildVersion: String

    let stage: Stage

    /// Dismisses the pill in-memory for the current session. Implemented
    /// by `UpdateController`; remembers the dismissed build so a re-
    /// trigger from Sparkle's retry cycle does not resurface the pill in
    /// the same session. NOT persisted across process restart (product
    /// decision).
    let dismiss: () -> Void

    /// Hides the `.available` pill until the next launch (the ✕ affordance).
    /// Nothing is recorded in Sparkle: the driver keeps the held reply, so
    /// Settings can still start the same update from its footer.
    let hide: () -> Void

    /// Explains why a downloaded update needs an explicit restart later.
    var restartDeferralReason: String? = nil

    /// Convenience that hands the captured install block back to the
    /// caller for `.readyToInstall`, or no-ops for other stages. The
    /// SwiftUI layer always calls this — the type system already prevents
    /// it from being mis-routed.
    func install() {
        if case .readyToInstall(let block) = stage {
            block()
        }
    }

    /// Triggers the download for `.available`; no-op otherwise.
    func startDownload() {
        if case .available(let download) = stage { download() }
    }

    /// Returns a copy of this update with a new stage, preserving
    /// `displayVersion`, `buildVersion`, `dismiss`, and `hide`. Used by
    /// `UpdateController.applyDriverStage(_:)` to transition the pill
    /// state as Sparkle progresses through download.
    func with(stage newStage: Stage, restartDeferralReason: String? = nil) -> PendingUpdate {
        PendingUpdate(
            displayVersion: displayVersion,
            buildVersion: buildVersion,
            stage: newStage,
            dismiss: dismiss,
            hide: hide,
            restartDeferralReason: restartDeferralReason
        )
    }

    static func == (lhs: PendingUpdate, rhs: PendingUpdate) -> Bool {
        lhs.displayVersion == rhs.displayVersion
            && lhs.buildVersion == rhs.buildVersion
            && lhs.stage == rhs.stage
            && lhs.restartDeferralReason == rhs.restartDeferralReason
    }
}

/// What the Settings footer offers beside the app version. Derived from the
/// island pill's stage, or from an update whose pill ✕ hid this session.
struct SettingsUpdateOffer: Equatable {
    enum Action: Equatable {
        /// Start the download (the pill's «Update»).
        case update
        /// Download or install in progress; nothing to click.
        case downloading
        /// Downloaded and waiting for Restart.
        case restart
    }

    let displayVersion: String
    let action: Action
}

/// Owns Sparkle's `SPUUpdater` + a custom `IslandUpdateUserDriver` and turns
/// update discoveries into host-rendered Dynamic Island pills without using
/// any of Sparkle's standard windows.
///
/// ## Download-on-action flow (Sparkle 2.9.1)
///
/// Sparkle is configured with `automaticallyDownloadsUpdates = false`.
/// Scheduled discoveries surface through the driver (`.available`), and the
/// download only begins when the user clicks «Update» in the island pill:
///
/// 1. **`updater(_:didFindValidUpdate:)`** — scheduled discovery fires; the
///    delegate method calls `handleDiscovered(version:build:)` for idempotency
///    / dismiss guard. The pill is only a notification that an update exists.
///    The driver holds the `updateFound` reply until the user acts.
///
/// 2. **User clicks «Update»** → `download()` closure calls `downloadAction()`
///    → `driver.invokeDownload()` → fires the held `updateFound` reply with
///    `.install`. Sparkle begins downloading the held appcast item immediately.
///
/// 3. **Driver emits `.readyToInstall`** → install only while idle and only
///    after this session's user-requested download. Busy work or a resumed
///    download leaves a Ready pill with explicit Restart / Later actions.
///    A later idle transition alone never restarts the app.
///
/// 4. **`updater(_:failedToDownloadUpdate:error:)`** — download failed; host
///    clears the pill. The next scheduled tick will retry.
///
/// ## Lifetime
///
/// `SPUUpdater` weakly references its delegate; `AppDelegate` retains this
/// controller for the whole app lifetime. The driver is stored strongly here
/// so it is never orphaned.
@MainActor
final class UpdateController: NSObject, ObservableObject {

    /// The direct Sparkle updater. `private(set)` so tests can read
    /// configuration properties (`automaticallyChecksForUpdates`, etc.)
    /// without importing Sparkle in every test file.
    private(set) var updater: SPUUpdater!

    /// Custom user driver — translates Sparkle's SPUUserDriver callbacks
    /// into primitive `DriverStage` emits. Stored strongly because
    /// `SPUUpdater` only weakly holds its user driver.
    /// `private(set)` so tests can arm and inspect driver state directly.
    private(set) var driver: IslandUpdateUserDriver!

    /// Injectable override for the user-action download trigger. In production
    /// this calls `driver.invokeDownload()` which fires the held `updateFound`
    /// reply with `.install` — the download begins immediately using Sparkle's
    /// already-discovered appcast item. In tests it can be replaced with a
    /// counter to verify the trigger fires.
    private var downloadAction: () -> Void = {}

    /// Injectable install trigger. Production calls `driver.invokeInstall()`
    /// only after the activity guard, either at download completion or on an
    /// explicit Restart click. Tests replace it with a counter.
    private var installAction: () -> Void = {}

    /// Each discovery owns its closures. Captured actions from an old pill must
    /// not download, dismiss or install a newer update, even if its build repeats.
    private var pendingGeneration = UUID()
    private var downloadRequested = false
    private var installRequested = false

    /// In-memory dismissed-build flag. Cleared on every process restart by
    /// design. NOT persisted to UserDefaults so a Later click never silently
    /// suppresses the update forever — the next launch always re-evaluates.
    private(set) var dismissedBuildVersionString: String?

    /// An update whose pill the user hid this session. Settings keeps offering
    /// it; the driver still holds Sparkle's reply for it. In memory only.
    private var hiddenUpdate: (version: String, build: String)? {
        didSet { refreshSettingsOffer(pending: appState?.updateAvailable) }
    }

    /// What the Settings footer shows beside the app version. Present while an
    /// update is known this session, including after ✕ hid the island pill.
    @Published private(set) var settingsOffer: SettingsUpdateOffer?
    private var updateAvailableObservation: AnyCancellable?

    /// Persists the build/version we are about to install so the NEW
    /// binary can show a post-relaunch "Updated" indicator (variant A). Only
    /// its `persistPendingInstall` is used here; the launch-time `checkAndShow`
    /// runs from `AppDelegate` against the same UserDefaults marker.
    private let justUpdatedIndicator: JustUpdatedIndicator

    /// Held weak so the controller does not retain its host AppState —
    /// the app delegate owns both and AppState's lifetime envelopes the
    /// controller's.
    private weak var appState: AppState?

    private static let log = OSLog(
        subsystem: "com.rootwise.sidekey",
        category: "updates"
    )

    init(
        appState: AppState,
        updatesEnabled: Bool = true,
        downloadAction: (() -> Void)? = nil,
        installAction: (() -> Void)? = nil,
        justUpdatedIndicator: JustUpdatedIndicator? = nil
    ) {
        self.appState = appState
        self.justUpdatedIndicator = justUpdatedIndicator
            ?? JustUpdatedIndicator(appState: appState)
        super.init()

        // `@Published` delivers the new value before the property changes, so
        // the offer is derived from the delivered value, not a re-read.
        updateAvailableObservation = appState.$updateAvailable.sink { [weak self] pending in
            MainActor.assumeIsolated { self?.refreshSettingsOffer(pending: pending) }
        }

        // Build the custom driver first so it is ready before the updater
        // begins its first scheduled tick.
        let userDriver = IslandUpdateUserDriver(onStage: { [weak self] stage in
            self?.applyDriverStage(stage)
        })
        self.driver = userDriver

        // Build the direct SPUUpdater — no standard windows, no standard
        // user-driver delegate needed.
        // Two-phase init: super.init() ran above, so self is valid as delegate.
        self.updater = SPUUpdater(
            hostBundle: .main,
            applicationBundle: .main,
            userDriver: userDriver,
            delegate: self
        )

        // Background scheduled checks enabled — set programmatically so a
        // user who had checks disabled in a prior build is re-enabled on
        // first launch (product decision).
        updater.automaticallyChecksForUpdates = updatesEnabled
        updater.updateCheckInterval = 3600

        // Download-on-action: Sparkle must NOT auto-download. The pill
        // surfaces "Update" first; the download begins only when the user
        // clicks. Sparkle's header warns this property persists to
        // UserDefaults and "Do not always set it on launch unless you want
        // to ignore the user's preference." — we explicitly want to ignore
        // that preference here: download-on-action is Sidekey product policy,
        // not a user-toggleable option.
        updater.automaticallyDownloadsUpdates = false

        // Wire the download action before starting the updater, in case a
        // discovery fires immediately. The default fires the held updateFound
        // reply directly with .install — the pill click starts the download
        // immediately using the appcast item Sparkle already discovered.
        // Hourly checks discover updates without starting their download.
        // WHY: docs/decisions/2026-06-19-update-direct-install.md
        if let downloadAction {
            self.downloadAction = downloadAction
        } else {
            self.downloadAction = { [weak self] in
                self?.driver.invokeDownload()
            }
        }

        // Install trigger. The default routes to the driver's held
        // readyToInstall reply (install + relaunch); tests inject a counter.
        if let installAction {
            self.installAction = installAction
        } else {
            self.installAction = { [weak self] in
                self?.driver.invokeInstall()
            }
        }

        // Start the updater — it can throw on misconfiguration (e.g. missing
        // SUFeedURL in Info.plist). Failure is non-fatal: the app runs without
        // updates rather than crashing. Error type is logged (not payload —
        // invariant #2).
        if updatesEnabled {
            do {
                try updater.start()
            } catch {
                os_log(
                    "updater.start.failed errorType=%{public}@",
                    log: Self.log,
                    type: .error,
                    String(describing: type(of: error))
                )
            }
        }

        os_log(
            "controller.init automaticChecks=%{public}@ autoDownload=%{public}@ interval=%{public}@",
            log: Self.log,
            type: .info,
            updatesEnabled ? "true" : "false",
            "false",
            "3600"
        )
    }

    // MARK: - Host-side actions

    /// Read the pending-install marker on launch and, if the install actually
    /// applied (persisted build == running `CFBundleVersion`), surface the
    /// transient "Updated vX.Y" island indicator (variant A). One-shot: the
    /// marker is consumed regardless of outcome. Call once after the island
    /// panel is on screen.
    func showJustInstalledIndicatorIfNeeded() {
        justUpdatedIndicator.checkAndShow()
    }

    /// Dismiss the transient "Updated" indicator immediately (tap). Routes to
    /// the same indicator that armed the auto-dismiss so the pending timer is
    /// cancelled too.
    func dismissJustInstalledIndicator() {
        justUpdatedIndicator.dismiss()
    }

    /// Dismiss the pending pill in-memory for this session. Remembers the
    /// build so Sparkle's retry cycle re-discovering the same build does
    /// NOT resurface the pill. For `.readyToInstall` this means the user
    /// chose "Later"; Sparkle will not auto-install because download-on-action
    /// means the install cycle only runs when the user explicitly triggers it.
    func dismissPendingUpdate() {
        if case .available = appState?.updateAvailable?.stage {
            hidePendingUpdate()
            return
        }
        let version = appState?.updateAvailable?.displayVersion
        let build = appState?.updateAvailable?.buildVersion
        if let build {
            dismissedBuildVersionString = build
        }
        os_log(
            "pendingUpdate.dismiss version=%{public}@ build=%{public}@ reason=%{public}@",
            log: Self.log,
            type: .info,
            version ?? "<none>",
            build ?? "<none>",
            "user_skip"
        )
        let wasReady: Bool
        if case .readyToInstall = appState?.updateAvailable?.stage { wasReady = true }
        else { wasReady = false }
        appState?.updateAvailable = nil
        invalidatePendingActions()
        if wasReady { driver.invokeLater() }
    }

    /// ✕ on the `.available` pill: hide it until the next launch. Sparkle's
    /// reply stays held (no skip is recorded), so `updateFromSettings()` can
    /// still start this download.
    func hidePendingUpdate() {
        guard let pending = appState?.updateAvailable,
              case .available = pending.stage else { return }
        dismissedBuildVersionString = pending.buildVersion
        os_log(
            "pendingUpdate.hide version=%{public}@ build=%{public}@",
            log: Self.log,
            type: .info,
            pending.displayVersion,
            pending.buildVersion
        )
        appState?.updateAvailable = nil
        invalidatePendingActions()
        hiddenUpdate = (pending.displayVersion, pending.buildVersion)
    }

    /// The Settings footer button: the same action the island pill offers for
    /// the current stage. A hidden update becomes the island pill again,
    /// already downloading, and then follows the ordinary flow.
    func updateFromSettings() {
        if let pending = appState?.updateAvailable {
            switch pending.stage {
            case .available: pending.startDownload()
            case .readyToInstall: pending.install()
            case .downloading: break
            }
            return
        }
        guard let hidden = hiddenUpdate else { return }
        os_log(
            "pendingUpdate.settingsUpdate version=%{public}@ build=%{public}@",
            log: Self.log,
            type: .info,
            hidden.version,
            hidden.build
        )
        dismissedBuildVersionString = nil
        hiddenUpdate = nil
        publishAvailable(version: hidden.version, build: hidden.build)
        appState?.updateAvailable?.startDownload()
    }

    private func refreshSettingsOffer(pending: PendingUpdate?) {
        let offer: SettingsUpdateOffer?
        if let pending {
            let action: SettingsUpdateOffer.Action
            switch pending.stage {
            case .available: action = .update
            case .downloading: action = .downloading
            case .readyToInstall: action = .restart
            }
            offer = SettingsUpdateOffer(displayVersion: pending.displayVersion, action: action)
        } else if let hiddenUpdate {
            offer = SettingsUpdateOffer(displayVersion: hiddenUpdate.version, action: .update)
        } else {
            offer = nil
        }
        if settingsOffer != offer { settingsOffer = offer }
    }

    // MARK: - Internal entry points

    /// Internal entry point for `didFindValidUpdate`. Publishes a `.available`
    /// pill WITHOUT starting a download — the user must click «Update».
    ///
    /// `internal` (not `private`) because tests exercise it directly —
    /// constructing an `SPUUserUpdateState` is not possible in pure Swift.
    func handleDiscovered(version: String, build: String) {
        if dismissedBuildVersionString == build {
            // The pill stays hidden, but Settings keeps offering the update.
            hiddenUpdate = (version, build)
            os_log(
                "discovery.noop reason=%{public}@ version=%{public}@ build=%{public}@",
                log: Self.log,
                type: .info,
                "dismissed_this_session",
                version,
                build
            )
            return
        }

        // Idempotency: re-entry for the same build while we're already showing
        // it must not reset state (avoids demoting a readyToInstall pill back
        // to available because a stray didFindValidUpdate fired late).
        if appState?.updateAvailable?.buildVersion == build {
            os_log(
                "discovery.noop reason=%{public}@ version=%{public}@ build=%{public}@",
                log: Self.log,
                type: .info,
                "already_pending",
                version,
                build
            )
            return
        }

        hiddenUpdate = nil
        publishAvailable(version: version, build: build)
    }

    private func publishAvailable(version: String, build: String) {
        invalidatePendingActions()
        let generation = pendingGeneration
        appState?.updateAvailable = PendingUpdate(
            displayVersion: version,
            buildVersion: build,
            stage: .available(download: { [weak self] in
                guard let self, self.isCurrent(build: build, generation: generation),
                      case .available = self.appState?.updateAvailable?.stage,
                      !self.downloadRequested else { return }
                self.downloadRequested = true
                // Publish feedback before Sparkle reports its first response/bytes.
                if let current = self.appState?.updateAvailable {
                    self.appState?.updateAvailable = current.with(stage: .downloading(fractionCompleted: 0))
                }
                self.downloadAction()
            }),
            dismiss: { [weak self] in
                guard let self, self.isCurrent(build: build, generation: generation) else { return }
                self.dismissPendingUpdate()
            },
            hide: { [weak self] in
                guard let self, self.isCurrent(build: build, generation: generation),
                      !self.downloadRequested else { return }
                self.hidePendingUpdate()
            }
        )
        os_log(
            "pendingUpdate.set stage=%{public}@ version=%{public}@ build=%{public}@",
            log: Self.log,
            type: .info,
            "available",
            version,
            build
        )
    }

    /// Maps `IslandUpdateUserDriver.DriverStage` onto the current pending
    /// update's stage, preserving `displayVersion`, `buildVersion`, and
    /// `dismiss`. Called on every driver emit.
    func applyDriverStage(_ stage: IslandUpdateUserDriver.DriverStage) {
        // A cleared session has no held reply left to start a hidden update.
        if case .cleared = stage { hiddenUpdate = nil }
        guard let current = appState?.updateAvailable else { return }
        switch stage {
        case .available:
            // Discovery already set .available via handleDiscovered; no-op.
            break
        case .downloading(let fraction):
            guard !installRequested else { return }
            if case .readyToInstall = current.stage { return }
            appState?.updateAvailable = current.with(
                stage: .downloading(fractionCompleted: fraction)
            )
        case .readyToInstall:
            guard !installRequested else { return }
            // Once deferred, duplicate driver callbacks must not turn a later
            // idle transition into an automatic restart.
            if case .readyToInstall = current.stage { return }
            if downloadRequested, restartDeferralReason == nil {
                installCurrentUpdate(current, generation: pendingGeneration)
            } else {
                publishReadyUpdate(current)
            }
        case .installing:
            // Keep the downloading/installing visual during the brief install.
            break
        case .cleared:
            appState?.updateAvailable = nil
            invalidatePendingActions()
        }
    }

    private var restartDeferralReason: String? { Self.restartDeferralReason(appState) }

    /// Why Whytap must not quit for a restart now (a meeting recording,
    /// dictation, a screenshot…), or nil. Shared with the onboarding's
    /// restart after a macOS 27.3 grant (AppRelauncher).
    @MainActor
    static func restartDeferralReason(_ appState: AppState?) -> String? {
        guard let appState else { return "Restart when your current activity is finished." }
        if appState.meetingRecordingActive || appState.isMeetingRecording {
            return "Ready. Finish the meeting recording, then choose Restart."
        }
        // WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
        if appState.meetingImportStaging {
            return "Ready. A dropped recording is being added; choose Restart in a moment."
        }
        if appState.phase != .idle {
            return "Ready. Finish dictation, then choose Restart."
        }
        if appState.translationActive {
            return "Ready. Close the translation window, then choose Restart."
        }
        if appState.voiceTranslationActive {
            return "Ready. Stop Voice translation, then choose Restart."
        }
        // WHY: .project-docs/decisions/2026-12-04-voice-always-on-microphone.md
        if appState.voiceCallActive {
            return "Ready. A call is using Whytap Microphone; choose Restart after the call."
        }
        if appState.screenshotActive {
            return "Ready. Finish the screenshot, then choose Restart."
        }
        if appState.calendarConnectionActive {
            return "Ready. Finish calendar sign-in, then choose Restart."
        }
        if appState.calendarHoverActive {
            return "Ready. Close Calendar, then choose Restart."
        }
        if appState.plannerActive || appState.todoActive {
            return "Ready. Finish or clear your To-do draft and close To-do and Planner, then choose Restart."
        }
        if appState.agentPhase != .idle {
            return "Ready. Finish the agent activity, then choose Restart."
        }
        return nil
    }

    private func publishReadyUpdate(_ current: PendingUpdate) {
        let generation = pendingGeneration
        appState?.updateAvailable = current.with(
            stage: .readyToInstall(install: { [weak self] in
                guard let self, self.isCurrent(build: current.buildVersion, generation: generation),
                      case .readyToInstall = self.appState?.updateAvailable?.stage else { return }
                self.installCurrentUpdate(current, generation: generation)
            }),
            restartDeferralReason: restartDeferralReason ?? "Ready. Choose Restart to apply the update."
        )
    }

    private func installCurrentUpdate(_ current: PendingUpdate, generation: UUID) {
        guard isCurrent(build: current.buildVersion, generation: generation), !installRequested else { return }
        guard restartDeferralReason == nil else {
            publishReadyUpdate(current)
            return
        }
        installRequested = true
        appState?.updateAvailable = current.with(stage: .downloading(fractionCompleted: 1))
        // Persist before Sparkle can terminate the app. A failed or deferred
        // restart must never claim an update has already installed.
        justUpdatedIndicator.persistPendingInstall(
            buildVersion: current.buildVersion,
            displayVersion: current.displayVersion
        )
        installAction()
    }

    private func isCurrent(build: String, generation: UUID) -> Bool {
        pendingGeneration == generation && appState?.updateAvailable?.buildVersion == build
    }

    private func invalidatePendingActions() {
        pendingGeneration = UUID()
        downloadRequested = false
        installRequested = false
    }

    /// Internal entry point for a download failure. Clears the pill so it
    /// does not look stuck; Sparkle's next scheduled tick will retry on its own.
    func handleDownloadFailed(_ update: SUAppcastItem, error: Error) {
        os_log(
            "download.failed version=%{public}@ build=%{public}@ error=%{public}@",
            log: Self.log,
            type: .error,
            update.displayVersionString,
            update.versionString,
            error.localizedDescription
        )
        // Only clear if this is the same build we were tracking. A stale
        // failure for an older build must not wipe a newer pending pill.
        if appState?.updateAvailable?.buildVersion == update.versionString {
            appState?.updateAvailable = nil
            invalidatePendingActions()
            driver.discardPendingReplies()
            hiddenUpdate = nil
        }
    }

    #if DEBUG
    /// DEBUG-only preview of the update UX for `--demo-update`. Drives the REAL
    /// island views end-to-end WITHOUT a Sparkle download:
    ///   1. publishes a `.downloading` `PendingUpdate` → the download spinner
    ///      (`IslandUpdateSpinner`) turns for `spinnerSeconds`;
    ///   2. clears it, then surfaces the "Updated" indicator through the REAL
    ///      `JustUpdatedIndicator.checkAndShow()` path (persist marker →
    ///      build-match → publish → its own 5 s auto-dismiss + tap).
    ///
    /// Uses a throwaway `JustUpdatedIndicator` on an isolated UserDefaults suite
    /// with a forced-matching build, so it neither reads nor writes the
    /// production install marker and does not touch the controller's own
    /// indicator / scheduler. Gated by the caller on the `--demo-update`
    /// launch argument; no production path reaches this.
    func runDemoUpdatePreview(spinnerSeconds: TimeInterval = 6) {
        guard let appState else { return }

        appState.updateAvailable = PendingUpdate(
            displayVersion: "1.18.0",
            buildVersion: "demo",
            stage: .downloading(fractionCompleted: 0.4),
            dismiss: {},
            hide: {}
        )

        DispatchQueue.main.asyncAfter(deadline: .now() + spinnerSeconds) { [weak self, weak appState] in
            guard let self, let appState else { return }
            appState.updateAvailable = nil

            // Real "Updated" path: a forced-match marker on a demo-only suite
            // so checkAndShow() publishes + arms the genuine 5 s auto-dismiss.
            let demoSuite = UserDefaults(suiteName: "sidekey.demoUpdate") ?? .standard
            let indicator = JustUpdatedIndicator(
                appState: appState,
                defaults: demoSuite,
                currentBuild: { "demo" }
            )
            // Retain past this closure so its 5 s auto-dismiss timer (held only
            // weakly by the scheduler's callback) actually fires; the real
            // startup path is retained by the controller, this demo one is not.
            self.demoIndicator = indicator
            indicator.persistPendingInstall(buildVersion: "demo", displayVersion: "1.18.0")
            indicator.checkAndShow()
        }
    }

    /// Retains the throwaway demo indicator so its auto-dismiss timer survives.
    private var demoIndicator: JustUpdatedIndicator?
    #endif
}

// MARK: - SPUUpdaterDelegate

extension UpdateController: SPUUpdaterDelegate {

    /// Sparkle checks this immediately before installation. If work started
    /// after our Ready check, abort this attempt instead of terminating it;
    /// the normal scheduled discovery can retry the downloaded update later.
    nonisolated func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        MainActor.assumeIsolated { self.restartDeferralReason == nil }
    }

    /// Sparkle has discovered a valid update. With
    /// `automaticallyDownloadsUpdates = false` the download has NOT started
    /// yet; the driver's `showUpdateFound(with:state:reply:)` has already
    /// emitted `.available`. This delegate method enforces the
    /// dismiss-guard and idempotency on the host side.
    ///
    /// `nonisolated` because Sparkle's protocol does not annotate this
    /// method `@MainActor`; the standard updater nevertheless dispatches
    /// callbacks on the main thread (`SPUUpdater.h` doc on the delegate
    /// contract), so `MainActor.assumeIsolated` is sound and preserves
    /// FIFO ordering across back-to-back delegate invocations (an
    /// unstructured `Task { @MainActor in ... }` hop does NOT).
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        let build = item.versionString
        MainActor.assumeIsolated {
            self.handleDiscovered(version: version, build: build)
        }
    }

    /// Download failed — clear the pill so it does not look stuck.
    /// Sparkle will retry on its own at the next scheduled tick.
    nonisolated func updater(
        _ updater: SPUUpdater,
        failedToDownloadUpdate item: SUAppcastItem,
        error: Error
    ) {
        MainActor.assumeIsolated {
            self.handleDownloadFailed(item, error: error)
        }
    }

}
