import AppKit
import AVFoundation
import FluidAudio
import SwiftUI
import XCTest
@testable import Sidekey

/// A Mac in a chosen state for the Features screens: temporary routing and
/// key stores, fixed permissions, a frozen on-device model status. No real
/// credentials, permission requests, downloads or network.
@MainActor
struct FeaturesFixture {
    enum State {
        /// First launch on Apple Silicon: no key, no model, nothing allowed.
        case freshInstall
        /// The same, on an Intel Mac that cannot run the local model.
        case freshIntel
        /// Dictation works on the local model; the Agent is on without a model;
        /// Google search is on; Meeting Notes are off.
        case usual
    }

    private struct NoModel: Error {}

    private actor FixedStore: OnDeviceSpeechModelManaging {
        let fixed: OnDeviceSpeechModelStatus
        init(_ status: OnDeviceSpeechModelStatus) { fixed = status }
        func status() -> OnDeviceSpeechModelStatus { fixed }
        func download(progress: (@Sendable (Double) -> Void)?) async throws {}
        func delete() async throws {}
        func acquire() async throws -> AsrManager { throw NoModel() }
        func release() {}
    }

    private struct Offline: ModelCatalogFetching, ProviderKeyChecking, ModelProbing, OpenRouterEndpointsFetching {
        func fetch(account: ProviderAccount, apiKey: String?, server: ServerEndpoint?) async throws -> [CatalogModel] { [] }
        func check(_ account: ProviderAccount, apiKey: String?, server: ServerEndpoint?, allowPaidProbe: Bool) async -> KeyStatus { .valid }
        func probe(_ route: ResolvedRoute, use: ModelUse, catalog: CatalogModel?) async -> ProbeOutcome { .passed }
        func endpoints(model: String, apiKey: String) async throws -> [OpenRouterEndpoint] { [] }
    }

    let defaults: UserDefaults
    let routing: AIRoutingStore
    let models: APIAndModelsViewModel
    let permissions: PermissionsSettingsViewModel
    let hotkeys: HotkeyPreferences
    let environment: FeaturesEnvironment
    /// Hover, Notify and Monitor read only these: a layout in the test's own
    /// defaults, Notify and Monitor folders in a temporary directory, and a
    /// clipboard that is a box, never the user's pasteboard.
    let hoverStore: HoverLayoutStore
    let notifySupervisor: NotifyScriptSupervisor
    let monitor: MonitorStore
    /// Calendar's sources in the temporary defaults: the usual Mac shows one
    /// calendar of a fake EventKit, a fresh install none. Nothing reads the
    /// Mac's own calendars or asks macOS.
    let calendars: CalendarConnections
    let connectorKeys: ProviderKeyStore
    let files: URL
    let clipboard = CopiedText()
    private let suite: String
    private let previousShortcut: DropHotkeyStatus
    private let catalogURL: URL

    init(_ state: State, dropMode: TranscriptionMode = .fast,
         onDevice status: OnDeviceSpeechModelStatus? = nil,
         keys injectedKeys: ProviderKeyStore? = nil,
         layoutSwitch: LayoutSwitchController? = nil) async throws {
        suite = "Features-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        catalogURL = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".json")
        try Data("{}".utf8).write(to: catalogURL)
        let offline = Offline()
        routing = AIRoutingStore(defaults: defaults)
        let keyStatuses = KeyStatusStore(defaults: defaults)
        let usual = state == .usual
        let modelStatus = status ?? (usual ? .ready : .notDownloaded)
        if usual {
            let local = ModelRegistry.onDeviceSpeechModel
            for feature in [AIFeature.dropFast, .voiceSearch] {
                routing.setRoute(FeatureRoute(account: .thisMac, model: local), for: feature)
            }
            keyStatuses.set(.valid, for: .thisMac, at: Date())
        }
        let box = InMemoryTokenStore.Box()
        models = APIAndModelsViewModel(
            routing: routing,
            keys: injectedKeys ?? ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) }),
            catalogs: ModelCatalogStore(fileURL: catalogURL, fetcher: offline),
            checks: ModelCheckStore(defaults: defaults), keyStatuses: keyStatuses,
            keyChecker: offline, probe: offline, endpoints: offline, inputLanguage: { nil },
            onDevice: modelStatus == .ready ? .ready : .unavailable)

        // The view model copies the shortcut status when it is made.
        // It also follows later changes, so the shared value is put back only
        // in `cleanUp`.
        previousShortcut = AppState.shared.dropHotkeyStatus
        AppState.shared.dropHotkeyStatus = usual ? .ready : .accessibilityRequired
        permissions = PermissionsSettingsViewModel(
            onComplete: {}, autoComplete: false,
            snapshotProvider: { .init(accessibilityGranted: usual, microphoneStatus: usual ? .authorized : .notDetermined) },
            screenRecordingAccessProvider: { false },
            screenRecordingRequester: {},
            accessibilityRequester: {},
            openAccessibilitySettings: {},
            usesProtectionOverridePane: { false },
            openScreenRecordingSettings: {},
            launchGrants: .init(snapshot: .init(accessibilityGranted: usual,
                                                microphoneStatus: usual ? .authorized : .notDetermined),
                                screenRecording: false),
            openInputMonitoringSettings: {},
            relaunch: { nil },
            runtimeRefresh: { _, _ in })

        hotkeys = HotkeyPreferences(defaults: defaults)
        let controller = OnDeviceSpeechModelController(store: FixedStore(modelStatus))
        await controller.refresh()
        files = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let notifyRoot = files.appendingPathComponent("notifications", isDirectory: true)
        let hub = LocalNotificationHub(directory: notifyRoot)
        hub.setSuspended(true)
        hoverStore = HoverLayoutStore(defaults: defaults)
        notifySupervisor = NotifyScriptSupervisor(directory: notifyRoot, hub: hub)
        monitor = MonitorStore(root: files.appendingPathComponent("Monitor", isDirectory: true),
                               collector: { _ in throw CancellationError() })
        defaults.set(usual, forKey: CalendarAccountSettings.appleEnabledKey)
        let workFeed = CalendarFeed(id: "apple:work", accountID: nil, remoteID: "work", title: "Work · iCloud",
                                    provider: .apple, displayService: nil, sourceTitle: "iCloud",
                                    calendarTitle: "Work", sourceID: "icloud")
        calendars = CalendarConnections(
            defaults: defaults, oauth: CalendarOAuthClient(storage: PlannerMemoryCredentials()),
            apple: AppleCalendarAccess(status: { usual ? .fullAccess : .notDetermined }, request: { false },
                                       read: { _ in ([workFeed], []) }, list: { [workFeed] }))
        // As Features Home does on appear: the access and the list, no events.
        calendars.prepareMacCalendars()
        let clipboard = clipboard
        var environment = FeaturesEnvironment(
            dropMode: { dropMode },
            caseProtect: CaseProtectSettings(defaults: defaults),
            volumeDuck: VolumeDuckConfig(defaults: defaults),
            autoStop: DropAutoStopPreferences(defaults: defaults),
            dropEdit: DropEditPreferences(defaults: defaults),
            adaptive: AdaptiveDictation(dependencies: .init(defaults: defaults, watcher: .init(fields: AXAdaptiveFieldAccess()))),
            replacements: DropReplacementStore(defaults: defaults),
            agentOn: { usual }, meetingsOn: { false }, googleOn: { usual },
            supportsOnDevice: state != .freshIntel,
            onDevice: controller,
            hotkeys: hotkeys,
            hoverStore: hoverStore,
            notifySupervisor: notifySupervisor,
            meetingNotifications: MeetingReadyNotifications(defaults: defaults, hub: hub),
            taskNotifications: TaskStatusNotifications(defaults: defaults, hub: hub),
            notificationSounds: NotificationSoundSettings(defaults: defaults),
            monitor: monitor,
            notifyRoot: notifyRoot,
            copyText: { clipboard.texts.append($0) })
        let translation = TranslationSettingsModels(text: TextTranslationModel(), subtitles: LiveSubtitleModel())
        environment.translationModels = { translation }
        environment.vocabulary = VocabularyCache(defaults: defaults)
        environment.filler = FillerTermsStore(defaults: defaults)
        environment.edgePlacement = EdgeFanPreferences(defaults: defaults, center: NotificationCenter())
        environment.calendarConnections = calendars
        connectorKeys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) })
        environment.agentSources = SourcesController(
            enabled: true, directory: files.appendingPathComponent("agent"),
            keys: connectorKeys,
            classifier: nil, environment: .init(resolve: { _ in XCTFail("Unexpected connector launch"); return nil },
                                               base: { [:] }))
        environment.agentSettings = AgentSettingsStore(defaults: defaults, routing: routing)
        environment.backup = BackupViewModel(defaults: defaults, keyStore: MemoryTokenStore(),
                                              githubTokenStore: MemoryTokenStore(), pendingKeyStore: MemoryTokenStore())
        let tasks = TodoConnectorsStore(defaults: defaults)
        environment.todoConnectors = TodoConnectorsModel(store: tasks, runner: TodoCheckRunner(store: tasks),
                                                         settings: environment.agentSettings, read: { _ in
            XCTFail("A disabled task integration must not load services")
            return []
        })
        if let layoutSwitch {
            environment.layoutSwitch = layoutSwitch
            environment.switchOn = { layoutSwitch.isEnabled }
            environment.setSwitch = layoutSwitch.setEnabled
        }
        self.environment = environment
    }

    func cleanUp() {
        AppState.shared.dropHotkeyStatus = previousShortcut
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: catalogURL)
        notifySupervisor.stop()
        try? FileManager.default.removeItem(at: files)
    }

    func context(_ selection: SettingsWindowSelection) -> FeatureScreenContext {
        FeatureScreenContext(snapshot: snapshot, selection: selection, models: models,
                             permissions: permissions, environment: environment)
    }

    var snapshot: FeatureSetupSnapshot {
        .live(models: models, permissions: permissions, environment: environment)
    }

    /// What Copy prompt put on the clipboard, in order.
    final class CopiedText {
        var texts: [String] = []
    }

    /// The whole Settings shell on `tab`.
    func shell(selection: SettingsWindowSelection, codingTools: CodingToolsAccess? = nil) -> SettingsWindowView {
        var view = SettingsWindowView(
            permissionsViewModel: permissions, apiAndModelsViewModel: models,
            selection: selection,
            otherVolumeDuckConfig: VolumeDuckConfig(defaults: defaults),
            privacyPreferences: PrivacyPreferences(defaults: defaults),
            featuresEnvironment: environment,
            codingTools: codingTools ?? .fixed())
        view.identity = AppBuildIdentity(info: ["CFBundleName": "Whytap", "CFBundleShortVersionString": "Preview"], bundleURL: files)
        return view
    }

    /// Draws `view` in a window that never reaches the screen and returns the
    /// hosting view with its bitmap.
    @discardableResult
    static func render<V: View>(_ view: V, size: NSSize, dark: Bool, to url: URL? = nil,
                                settle: TimeInterval = 0.25,
                                file: StaticString = #filePath, line: UInt = #line) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: settle))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.height, size.height, "The view must not grow beyond the window", file: file, line: line)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), file: file, line: line)
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let url {
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]), file: file, line: line).write(to: url)
        }
        XCTAssertFalse(window.isVisible, file: file, line: line)
        XCTAssertFalse(window.isKeyWindow, file: file, line: line)
        return bitmap
    }

    /// Where review images go; nil when the run should not save any.
    static var renderDirectory: URL? {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_SETTINGS_FEATURES_RENDER_DIR"] else { return nil }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
