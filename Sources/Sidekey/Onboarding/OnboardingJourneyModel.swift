import AppKit
import Combine
import Foundation

/// Why a pasted key was not taken: its shape, or the provider's answer.
/// The key check tells apart a refused key, an empty balance, a key without
/// speech access and no answer; a rate limit has no answer of its own.
enum OnboardingKeyProblem: Equatable {
    case format
    /// Neither the key's own format nor a picked mark names a provider.
    case unrecognized
    case refused
    case noCredit
    case noSpeechAccess
    case unreachable
    /// The service answered "too many requests" (HTTP 429): the key may be
    /// fine, so the same key can be tried again in a moment.
    case busy
    case other(String)

    init?(status: KeyStatus) {
        switch status {
        case .valid, .limited: return nil
        case .rejected(.invalidKey): self = .refused
        case .rejected(.outOfCredit): self = .noCredit
        case .rejected(.missingSpeechPermission): self = .noSpeechAccess
        case .unreachable: self = .unreachable
        }
    }

    /// A key is one unbroken run of printable ASCII, at least 16 characters.
    static func looksLikeAKey(_ key: String) -> Bool {
        key.count >= 16 && key.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 32 && $0.value < 127 }
    }

    func message(provider: String) -> String {
        switch self {
        case .format: return "That doesn't look like a \(provider) key. Check for missing characters."
        case .unrecognized: return "That doesn't look like a key from these providers. Check it, or pick its provider below."
        case .refused: return "\(provider) didn't accept this key. It may be mistyped or revoked."
        case .noCredit: return "The key works, but this \(provider) account is out of credit."
        case .noSpeechAccess: return "This \(provider) key has no Speech to Text access."
        case .unreachable: return "Couldn't reach \(provider). Check your connection and try again."
        case .busy: return "\(provider) is limiting requests right now. Wait a moment and try again."
        case .other(let text): return text
        }
    }

    /// No answer: the same key can simply be tried again.
    var offersRetry: Bool { self == .unreachable || self == .busy }

    /// A failed Tavily check, by its HTTP status: 401 and 403 refuse the key,
    /// 432 and 433 are Tavily's plan and pay-as-you-go limits (no credit),
    /// 429 is too many requests, and no HTTP answer is unreachable.
    // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
    init(tavily error: Error) {
        if case .service(_, let status, _)? = error as? NativeAgentError {
            switch status {
            case 401, 403: self = .refused
            case 402, 432, 433: self = .noCredit
            case 429: self = .busy
            default: self = .other("Tavily answered with an error (\(status)). Try again later.")
            }
        } else if error is URLError {
            self = .unreachable
        } else {
            self = .other("Couldn't check the Tavily key. Try again.")
        }
    }
}

/// Stand-ins for the system permission requests (the standalone preview).
struct OnboardingPermissionRequests {
    var keyboard: () -> Void
    var microphone: () -> Void
    var inputMonitoring: () -> Void
    /// "Open System Settings" on an access step.
    var openSettings: (OnboardingStep) -> Void = { _ in }
}

/// What Drop is doing while Try Drop is shown, from the app's own state: a
/// take recording, its voice level (read per frame, not published), and
/// whether the take reached the insert. The preview drives it by hand.
// WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
@MainActor
final class OnboardingVoiceSignal: ObservableObject {
    /// Drop is recording.
    @Published private(set) var recording = false
    /// Drop is working on a take (recording, transcribing or inserting).
    @Published private(set) var working = false
    /// The latest voice level, 0 to 1.
    private(set) var level = 0.0
    /// When the latest take started.
    private(set) var startedAt: Date?
    /// The latest take reached the insert (its text went somewhere).
    private(set) var inserted = false
    /// The latest take ended in Drop's own delivery failure.
    private(set) var failedDelivery = false
    private var subscriptions: Set<AnyCancellable> = []

    init(appState: AppState?) {
        guard let appState else { return }
        appState.$phase
            .sink { [weak self] phase in self?.phaseChanged(phase) }
            .store(in: &subscriptions)
        appState.dictationMeter.$levels
            .sink { [weak self] levels in self?.level = Double(levels.last ?? 0) }
            .store(in: &subscriptions)
    }

    func phaseChanged(_ phase: AppPhase) {
        let nowRecording = phase == .recording
        if nowRecording, !recording {
            startedAt = Date()
            inserted = false
            failedDelivery = false
        }
        if phase == .inserting { inserted = true }
        if phase == .deliveryFailed { failedDelivery = true }
        if !nowRecording { level = 0 }
        if recording != nowRecording { recording = nowRecording }
        let nowWorking = phase != .idle && phase != .deliveryFailed
        if working != nowWorking { working = nowWorking }
    }

    /// The preview's stand-in for the microphone.
    func setLevel(_ value: Double) { level = max(0, min(1, value)) }
}

/// The standalone preview's stand-in for Drop on Try Drop (it lives in
/// OnboardingPreviewKit, which the app does not link). The app has none:
/// there Drop itself listens and inserts into the field.
@MainActor
protocol OnboardingDropStandIn: AnyObject {
    /// Try Drop is shown: listen for the person's Drop shortcut, drive
    /// `voice` like Drop's phases and hand over the take's text.
    func attach(shortcut: HotkeyShortcut, gesture: HotkeyGesture, voice: OnboardingVoiceSignal,
                deliver: @escaping (String) -> Void)
    /// Try Drop is gone (Continue, Skip, Back or the window): stop listening
    /// and end a take that is still running.
    func detach()
}

/// Where an access step stands (the design pass's screen 04): Allow, then
/// waiting for System Settings, then allowed and on to the next step; a
/// return from System Settings with the switch still off is "not on yet",
/// with Allow again.
// WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
enum OnboardingAccessState: Equatable {
    case rest
    case waiting
    case granted
    case notOn
    /// macOS 27.3: the grant made in System Settings is on and takes effect
    /// in a new process; Whytap restarts itself and comes back to this step.
    // WHY: .project-docs/decisions/2026-11-23-keyboard-control-protection-override.md
    case restarting
}

/// What the shown step is doing: nothing yet, working, done (with what was
/// set) or failed (with the reason, the step stays).
enum OnboardingStepOutcome: Equatable {
    case idle
    case working(String)
    case done(String)
    case failed(String)

    var isDone: Bool { if case .done = self { return true } else { return false } }
}

/// Whose answer a key step's state is: a provider's key, the person's own
/// server or Tavily. An accepted key belongs to its provider; another mark
/// shows its own state and never borrows that answer.
// WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
enum OnboardingRoute: Hashable {
    case provider(AIProviderKind)
    case server
    case tavily

    var provider: AIProviderKind? { if case .provider(let kind) = self { return kind } else { return nil } }
}

/// The route a key step runs on now and the line its success showed.
struct OnboardingAcceptance: Equatable {
    let route: OnboardingRoute
    var text: String
}

/// State of one onboarding: the way through its steps, the choices and what
/// each step's action did. A successful action moves on by itself after a
/// short dwell the person can hold; Back keeps everything done.
///
/// Speech and the language model are set through the shared Speech and LLM
/// rows of Settings -> Keys & models (`APIAndModelsViewModel.selectShared`):
/// one pick covers every feature of its kind that it can serve, the rest say
/// why in one line, and nothing switches without that pick.
// WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
@MainActor
final class OnboardingJourneyModel: ObservableObject {
    @Published private(set) var step: OnboardingStep = .language {
        didSet { resumeDefaults?.set(step.rawValue, forKey: OnboardingLaunch.stepKey) }
    }
    /// Where the shown step is kept for a relaunch; nil in tests and the preview.
    private let resumeDefaults: UserDefaults?
    let taskActions: OnboardingTaskActions?
    @Published private(set) var route: OnboardingTaskRoute? {
        didSet {
            guard let resumeDefaults, let route, let data = try? JSONEncoder().encode(route) else { return }
            resumeDefaults.set(data, forKey: OnboardingLaunch.taskKey)
        }
    }
    @Published private(set) var taskError: String?
    /// Per-window only. Never copy practice content to defaults or the clipboard.
    @Published private(set) var savedTask: String?
    @Published private(set) var wasNewTask = false
    @Published var taskDraft = ""
    @Published private(set) var tourSpeechReady = false
    var handlesDropSetup: Bool { route == nil || route?.goal == .dictate || step == .tryDrop }
    var canDictate: Bool { !dropAccessMissing && (route == nil || tourSpeechReady) }
    @Published private(set) var progress: OnboardingProgress
    /// What each step's action did in this onboarding. On a key step it is
    /// the latest attempt; the route that holds is in `accepted`.
    @Published private(set) var outcomes: [OnboardingStep: OnboardingStepOutcome] = [:]
    /// The provider or server each key step's shared row runs on after this
    /// onboarding's check. It changes only after a new check succeeds.
    @Published private(set) var accepted: [OnboardingStep: OnboardingAcceptance] = [:]
    /// Whose key or server the latest attempt on a key step checked.
    private var attempts: [OnboardingStep: OnboardingRoute] = [:]
    /// The server fields as they were accepted, shown again when the person
    /// comes back to Self-hosted.
    private var acceptedServerDrafts: [OnboardingKeyStageKind: OnboardingServerDraft] = [:]
    /// The speech provider whose key field is open on the speech key step.
    @Published var speechProvider: AIProviderKind = .soniox
    /// The language model provider whose key field is open.
    @Published var llmProvider: AIProviderKind = .anthropic
    /// The dictation language; `nil` is Auto.
    @Published private(set) var language: AppLanguage?
    /// The variant picked with it on the globe ("en-GB"), kept beside it.
    @Published private(set) var languageVariant: String?
    /// Features the shared pick could not serve, one line each.
    @Published private(set) var notes: [String] = []
    /// Bumped when routes change elsewhere, so captions re-read them.
    @Published private(set) var revision = 0
    /// Why the speech or language model key was not taken, for its action.
    @Published private(set) var keyProblems: [OnboardingStep: OnboardingKeyProblem] = [:]
    /// Permission steps whose Allow was pressed: they wait for macOS.
    @Published private(set) var requested: Set<OnboardingStep> = []
    /// Which way the last step change went, for the step transition.
    @Published private(set) var direction: OnboardingNavDirection = .forward

    private(set) var start: OnboardingStart
    let models: APIAndModelsViewModel
    let permissions: PermissionsSettingsViewModel
    let onDevice: OnDeviceSpeechModelController
    let preferences: PrivacyPreferences
    let screenRecording: ScreenRecordingAccess
    private let dropSpeech: OnboardingDropSpeech
    private let openScreenRecordingSettings: () -> Void
    /// The screen request is out and its answer not yet seen.
    @Published private(set) var screenAsking = false
    /// The pending restart after a 27.3 grant; leaving the step cancels it.
    private var restartTask: Task<Void, Never>?
    /// Steps whose one automatic restart has been tried since their last
    /// Open System Settings: a blocked try waits for the Restart button.
    private var autoRestartTried: Set<OnboardingStep> = []
    private let systemAudioProbe: () async -> Void
    /// "Ask for system audio" was pressed (kept across a restart).
    @Published private(set) var systemAudioAsked = false
    /// This Mac's Screen & system audio step also asks for system audio.
    private let asksSystemAudio: Bool
    static let systemAudioAskedKey = "sidekey.onboarding.systemAudioAsked.v1"
    /// The automatic restart after a 27.3 grant is counting down.
    @Published private(set) var restartPending = false
    /// Why a restart waits (a meeting recording, dictation…), from the
    /// update restart's own rules.
    @Published private(set) var restartNote: String?

    /// System audio is still to be asked for on the Screen & system audio step.
    var systemAudioPending: Bool { asksSystemAudio && !systemAudioAsked }
    /// The step shows the system audio ask (or that it was asked), whatever
    /// the screen's own state: the two are separate consents in macOS.
    var offersSystemAudio: Bool { systemAudioPending || systemAudioAsked }

    /// A prompt alone does not prove access. Only a received audio signal does.
    var heardSystemAudio: Bool {
        !isPreview && requests == nil && SystemAudioAccess.heard(defaults: resumeDefaults ?? .standard)
    }
    /// The pause after a success, which the person can hold (Dwell Latch).
    let dwell: OnboardingDwellController
    /// Step 1's own beat: the chosen figure's click motion plays, then the
    /// step flows on. No pill; tests hold it like the dwell.
    static let sourceBeat: TimeInterval = 0.34
    private let pause: (TimeInterval) async -> Void
    private var sourceMove: Task<Void, Never>?
    /// The Tavily search key, saved the way Settings -> API keys saves it.
    private var suppliedSearch: TavilySettings?
    lazy var tavily = suppliedSearch ?? models.makeTavilySettings()
    let hotkeys: HotkeyPreferences
    let edgePlacement: EdgeFanPreferences
    /// The standalone preview: nothing asks macOS, a button stands in for Drop.
    let isPreview: Bool
    private let requests: OnboardingPermissionRequests?
    /// Drop's take while Try Drop is shown.
    let voice: OnboardingVoiceSignal
    /// The standalone preview's Drop on Try Drop; nil in the app.
    let dropStandIn: OnboardingDropStandIn?
    /// How long the take that reached the try field took, from the press.
    @Published private(set) var tryDropSeconds: Double?
    // Only in memory for Back. Never written to the saved journey.
    var lastDropText: String?
    private var tryCheck: Task<Void, Never>?
    /// The quiet after a take ends before Try Drop says nothing arrived.
    static let tryQuiet: TimeInterval = 1.2
    /// `tryQuiet` for this model; the preview's tests shorten it with its other delays.
    private let tryQuietSeconds: TimeInterval

    /// The latest speech and language model actions (a source picked, a key
    /// used, the download started). An answer that arrives after a newer
    /// action of its kind changes no route and moves nothing.
    // WHY: .project-docs/decisions/2026-11-21-first-launch-onboarding.md
    private var latest: [SharedModelKind: Int] = [:]
    private var granted: Set<OnboardingStep> = []
    private var pollTimer: Timer?
    private var subscriptions: Set<AnyCancellable> = []

    var onFinish: () -> Void = {}

    /// The speech providers of the speech key step (Drop runs on these), in
    /// their tab order. OpenAI joins them once the app can run its speech
    /// models: the registry then names its Drop model (task #73).
    let speechProviders: [AIProviderKind]
    /// The language model providers of the LLM key step.
    static let llmProviders: [AIProviderKind] = [.anthropic, .openAI, .openRouter]

    static var offersOpenAISpeech: Bool { ModelRegistry.recommended(for: .dropFast, kind: .openAI) != nil }

    init(
        models: APIAndModelsViewModel? = nil,
        permissions: PermissionsSettingsViewModel? = nil,
        onDevice: OnDeviceSpeechModelController? = nil,
        dropSpeech: OnboardingDropSpeech? = nil,
        supportsOnDevice: Bool = OnDeviceSpeechModelStore.isSupportedHost,
        preferences: PrivacyPreferences? = nil,
        screenRecording: ScreenRecordingAccess? = nil,
        openScreenRecordingSettings: @escaping () -> Void = PermissionsHelper.openScreenRecordingSettings,
        defaultsChanges: NotificationCenter = .default,
        dwellWait: ((TimeInterval) async -> Void)? = nil,
        tavily: TavilySettings? = nil,
        hotkeys: HotkeyPreferences? = nil,
        edgePlacement: EdgeFanPreferences? = nil,
        requests: OnboardingPermissionRequests? = nil,
        voice: OnboardingVoiceSignal? = nil,
        dropStandIn: OnboardingDropStandIn? = nil,
        isPreview: Bool = false,
        offersOpenAISpeech: Bool? = nil,
        resumeDefaults: UserDefaults? = nil,
        taskActions: OnboardingTaskActions? = nil,
        systemAudioProbe: (() async -> Void)? = nil,
        asksSystemAudio: Bool = PermissionsHelper.screenPaneNamesSystemAudio,
        tryQuiet: TimeInterval = OnboardingJourneyModel.tryQuiet
    ) {
        tryQuietSeconds = tryQuiet
        self.systemAudioProbe = systemAudioProbe ?? { await SystemAudioPermissionProbe.ask() }
        self.asksSystemAudio = asksSystemAudio
        _systemAudioAsked = Published(initialValue: resumeDefaults?.bool(forKey: Self.systemAudioAskedKey) ?? false)
        self.resumeDefaults = resumeDefaults
        self.taskActions = taskActions
        let raw = resumeDefaults?.string(forKey: OnboardingLaunch.stepKey)
        let saved = taskActions == nil ? raw : OnboardingLaunch.tourBookmark(raw)
        route = taskActions == nil ? nil : OnboardingLaunch.taskRoute(in: resumeDefaults, savedStep: saved)
        let openAI = offersOpenAISpeech ?? Self.offersOpenAISpeech
        speechProviders = OnboardingDropSpeech.keyProviders + (openAI ? [.openAI] : [])
        let models = models ?? APIAndModelsViewModel()
        let permissions = permissions ?? PermissionsSettingsViewModel(onComplete: {}, autoComplete: false)
        let preferences = preferences ?? .shared
        let dropSpeech = dropSpeech ?? OnboardingDropSpeech()
        let screenRecording = screenRecording ?? .shared
        self.models = models
        self.permissions = permissions
        self.onDevice = onDevice ?? .shared
        self.dropSpeech = dropSpeech
        self.preferences = preferences
        self.screenRecording = screenRecording
        self.openScreenRecordingSettings = openScreenRecordingSettings
        dwell = OnboardingDwellController(wait: dwellWait)
        pause = dwellWait ?? { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        language = preferences.selectedLanguage
        languageVariant = preferences.selectedLanguageVariant
        self.suppliedSearch = tavily
        self.hotkeys = hotkeys ?? .shared
        self.edgePlacement = edgePlacement ?? .shared
        self.requests = requests
        self.isPreview = isPreview
        self.voice = voice ?? OnboardingVoiceSignal(appState: isPreview ? nil : .shared)
        self.dropStandIn = dropStandIn

        let llm = models.sharedRow(.llm)
        let snapshot = permissions.snapshot
        var start = OnboardingStart()
        start.speechReady = dropSpeech.isReady
        start.llmReady = llm.map { $0.choice != nil || $0.isMixed } ?? false
        start.languageChosen = preferences.selectedLanguage != nil ||
            (taskActions != nil && start.speechReady && saved != OnboardingStep.language.rawValue)
        start.keyboardGranted = permissions.keyboardUsable
        start.microphoneGranted = snapshot.microphoneGranted
        start.onDeviceSupported = supportsOnDevice
        self.start = start
        tourSpeechReady = start.speechReady
        var progress = OnboardingProgress()
        if saved == OnboardingStep.speechKey.rawValue { progress.source = .yourKey }
        progress.needsInputMonitoring = !permissions.settingsOnly && permissions.dropHotkeyStatus == .inputMonitoringRequired
        let pending = PendingOnboardingSpeech.resume(in: resumeDefaults, models: models, supported: supportsOnDevice)
        let local = start.speechReady && models.currentRoute(for: .drop(dropSpeech.mode()))?.account == .thisMac
        if pending != nil || local { progress.source = .onThisMac }
        progress.speechExpected = start.speechReady || pending != nil
        self.progress = progress

        observePermissions()
        observeVoice()
        defaultsChanges.publisher(for: UserDefaults.didChangeNotification)
            .merge(with: defaultsChanges.publisher(for: .sidekeyCapabilityFlagsChanged))
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.revision += 1 }
            .store(in: &subscriptions)
        if taskActions != nil, saved == nil {
            beginOpening(start: start, progress: progress)
        }
        restore(savedStep: saved)
        if let pending {
            startOnDevice(pending)
        } else if local {
            // The previous launch may have assigned the route just before
            // quitting. Show preparation while the launch warmup runs.
            Task { [onDevice = self.onDevice] in await onDevice.refresh() }
        }
    }

    // MARK: - First run

    private func beginOpening(start: OnboardingStart, progress: OnboardingProgress) {
        let needsAccess = !start.keyboardGranted || !start.microphoneGranted || progress.needsInputMonitoring
        route = OnboardingTaskRoute(opening: OnboardingOpening(
            language: !start.languageChosen, permissions: needsAccess,
            speech: !start.speechReady, localSupported: start.onDeviceSupported))
    }

    /// Speech and model forms stay with the choice that opened them.
    /// The last third belongs to the selected examples, however many there are.
    var openingProgress: Double {
        guard let opening = route?.opening else { return fraction }
        let current = route?.goal?.page ?? step
        let pages = opening.steps
        let setup = pages.prefix { $0 != .tryDrop }.filter {
            $0 != .llmKey && $0 != .modelOffer && !($0 == .speechKey && opening.localSupported)
        }
        let examples = pages.suffix(from: pages.firstIndex(of: .tryDrop) ?? pages.endIndex)
        if let index = examples.firstIndex(of: current) {
            return (2 + Double(index - examples.startIndex + 1) / Double(examples.count)) / 3
        }
        let group: OnboardingStep
        switch current {
        case .speechKey where opening.localSupported: group = .source
        case .modelOffer, .llmKey: group = .usage
        default: group = current
        }
        let index = setup.firstIndex(of: group) ?? 0
        return Double(index + 1) / Double(setup.count) * 2 / 3
    }

    private var hasLLM: Bool {
        models.agentModel.connected || SharedModelKind.llm.features.contains { modelReady($0) }
    }

    func chooseFeatures(fastOnly: Bool) {
        guard step == .usage, route?.opening != nil else { return }
        route?.opening?.choice = fastOnly ? .fast : hasLLM ? .connected : .offer
        next()
    }

    func chooseLanguageModel(now: Bool) {
        guard step == .modelOffer else { return }
        route?.opening?.choice = now ? .connect : .later
        next()
    }

    // MARK: - The way

    var steps: [OnboardingStep] {
        let dictation = OnboardingJourney.steps(start: start, progress: progress)
        guard let route else { return dictation }
        return route.steps(dictation: dictation)
    }
    var fraction: Double { OnboardingJourney.fraction(at: step, in: steps) }
    var canGoBack: Bool { OnboardingJourney.previous(before: step, in: steps) != nil }
    /// The step's state for the way: a key step whose route holds is done,
    /// whatever another provider's attempt answered since.
    func outcome(_ step: OnboardingStep) -> OnboardingStepOutcome {
        accepted[step].map { .done($0.text) } ?? latest(step)
    }

    /// A key step's state for one provider or the server: its own attempt
    /// while that runs or failed, "accepted" when it is the route that holds,
    /// otherwise nothing yet. One provider's name never meets another's data.
    // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
    func outcome(_ step: OnboardingStep, for route: OnboardingRoute) -> OnboardingStepOutcome {
        let attempt = latest(step)
        switch attempt {
        case .working, .failed:
            if attempts[step] == route { return attempt }
        case .idle, .done:
            break
        }
        if let accepted = accepted[step], accepted.route == route { return .done(accepted.text) }
        return .idle
    }

    /// The route a key step shows now: the server's fields or the open mark.
    func shownRoute(_ step: OnboardingStep) -> OnboardingRoute {
        switch step {
        case .speechKey: return serverForms.contains(.speech) ? .server : .provider(speechProvider)
        case .llmKey: return serverForms.contains(.languageModel) ? .server : .provider(llmProvider)
        default: return .tavily
        }
    }

    /// Another mark was opened on the shown key step: a pending automatic
    /// move with the accepted route waits for Next instead.
    func routeShown(on step: OnboardingStep) {
        guard step == self.step, let accepted = accepted[step], accepted.route != shownRoute(step),
              dwell.isCounting else { return }
        dwell.cancel()
    }

    /// The server fields this onboarding accepted on a key step.
    func acceptedServerDraft(_ kind: OnboardingKeyStageKind) -> OnboardingServerDraft? {
        acceptedServerDrafts[kind]
    }

    private func latest(_ step: OnboardingStep) -> OnboardingStepOutcome { outcomes[step] ?? .idle }

    /// Steps the person went on from; one reached again by Back is passed.
    private var leftSteps: Set<OnboardingStep> = []

    /// The progress bar: every step, with skipped and unnecessary ones hollow.
    var segments: [OnboardingSegment] {
        if let route {
            let pages = route.opening?.steps ?? OnboardingTaskRoute.pages
            let current = route.goal?.page ?? step
            let index = pages.firstIndex(of: current) ?? 0
            return pages.enumerated().map { offset, page in
                OnboardingSegment(step: page, state: page == current ? .current :
                                  offset < index ? .completed : .upcoming)
            }
        }
        let done = Set(OnboardingStep.allCases.filter { outcome($0).isDone })
        let passed = leftSteps.contains(step) && (done.contains(step) || step.isInformational)
        return OnboardingJourney.segments(start: start, progress: progress, current: step, done: done,
                                          currentPassed: passed)
    }

    /// The step after this one, for "Next: Language".
    var nextStep: OnboardingStep? { OnboardingJourney.next(after: step, in: steps) }

    /// Skip or Set up later: go on and leave this step's route as it was. A
    /// key or model check still running answers for nobody now (a key it
    /// saved stays saved, but no route changes).
    // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
    func skip() {
        let kinds: [OnboardingStep: SharedModelKind] = [.speechKey: .speech, .llmKey: .llm]
        if let kind = kinds[step] {
            _ = begin(kind)
            if case .working = latest(step) { outcomes[step] = .idle }
        }
        if route?.goal != nil { return deferSetup() }
        if step == .llmKey, route?.opening != nil {
            show(.tryDrop, direction: .forward)
            route?.opening?.choice = .later
            return
        }
        next()
    }

    /// Only an interrupted setup from an older build can open the text model step.
    func restore(savedStep saved: String?) {
        progress.wantsLanguageModel = saved == OnboardingStep.llmKey.rawValue && !start.llmReady
        let restored: OnboardingStep
        if let goal = route?.goal, let saved = saved.flatMap(OnboardingStep.init(rawValue:)),
           !steps.contains(saved) {
            // A grant can remove the saved step on relaunch. The first item
            // is the return page, never a reason to skip the remaining setup.
            restored = OnboardingJourney.next(after: saved, in: Array(steps.dropFirst())) ?? goal.page
        } else {
            restored = OnboardingLaunch.resumedStep(saved: saved, on: steps)
        }
        if restored == route?.goal?.page { route = OnboardingTaskRoute(opening: route?.opening) }
        step = restored
        arrive(at: step)
    }

    /// Next, Set up later, Skip, Return or the pill: go on now.
    func next() {
        guard let next = OnboardingJourney.next(after: step, in: steps) else {
            if route?.goal != nil { return deferSetup() }
            return finish()
        }
        show(next, direction: .forward)
    }

    /// Back, by button or ← / ⌘[. Only the step changes; a pending automatic
    /// move is cancelled, and a step already done waits in review.
    func back() {
        // On the server fields, Back returns to the key field first.
        if let kind = OnboardingKeyStageKind(step: step), serverForms.contains(kind), !outcome(step, for: .server).isDone {
            return closeServerForm(kind)
        }
        guard let previous = OnboardingJourney.previous(before: step, in: steps) else { return }
        if previous == route?.goal?.page { return deferSetup() }
        show(previous, direction: .backward)
    }

    func finish() {
        stop()
        onFinish()
    }

    /// The window closed: nothing keeps polling. A running download goes on.
    func stop() {
        stopPolling()
        restartTask?.cancel()
        restartTask = nil
        restartPending = false
        dwell.cancel()
        sourceMove?.cancel()
        tryCheck?.cancel()
    }

    private func show(_ next: OnboardingStep, direction: OnboardingNavDirection) {
        taskError = nil
        dwell.cancel()
        restartTask?.cancel()
        restartTask = nil
        restartPending = false
        restartNote = nil
        sourceMove?.cancel()
        self.direction = direction
        if direction == .forward { leftSteps.insert(step) }
        if step == .llmKey, direction == .backward { progress.wantsLanguageModel = false }
        step = next
        arrive(at: next)
        let following = nextStep?.shortTitle ?? OnboardingStep.thanks.shortTitle
        // Step 1 is its own Continue: a click on a figure moves on at once.
        guard next != .source else { return }
        if direction == .backward, outcome(next).isDone || next.isInformational, next != .thanks {
            dwell.review(next: following) { [weak self] in self?.next() }
        } else if direction == .forward, next.isInformational, let seconds = next.dwell {
            dwell.schedule(seconds, next: following) { [weak self] in self?.next() }
        }
    }

    private func arrive(at step: OnboardingStep) {
        if case .failed = latest(step) { outcomes[step] = .idle }
        offerSavedKey(on: step)
        switch step {
        case .permissions, .keyboard, .microphone, .inputMonitoring, .screenRecording:
            // The system microphone prompt can outlive a visit to this step.
            if step != .microphone, !latest(step).isDone { requested.remove(step) }
            permissions.refresh(restartRecoveryPolling: false)
            startPolling()
            if direction == .forward, case .done(let text) = latest(step) {
                // macOS can grant this access while the preceding step is still visible.
                succeed(step, text, holds: step == .screenRecording && systemAudioPending)
            }
        default:
            stopPolling()
            if step == .tryDrop { refreshPractice() }
        }
    }

    /// One key serves both steps where its provider does speech and text
    /// (OpenAI): a key saved on one step opens the other step's tab with
    /// "Use saved", never asking for it again.
    private func offerSavedKey(on step: OnboardingStep) {
        switch step {
        case .llmKey where Self.llmProviders.contains(speechProvider) && keySaved(speechProvider):
            llmProvider = speechProvider
        case .speechKey where !keySaved(speechProvider):
            let saved = savedKeyProviders(.speech)
            if saved.contains(llmProvider) {
                speechProvider = llmProvider
            } else if !leftSteps.contains(.speechKey), saved.count == 1, let only = saved.first {
                speechProvider = only
            }
        case .llmKey where !keySaved(llmProvider) && !leftSteps.contains(.llmKey):
            let saved = savedKeyProviders(.languageModel)
            if saved.count == 1, let only = saved.first { llmProvider = only }
        default:
            break
        }
    }

    /// The shown step's action succeeded: show it for the step's dwell, then
    /// move on. A success of a step that is not shown is only recorded.
    /// `holds`: the step has a model to choose, so it waits for the pick or
    /// Next instead of moving on by itself.
    private func succeed(_ done: OnboardingStep, _ text: String, holds: Bool = false, route: OnboardingRoute? = nil) {
        outcomes[done] = .done(text)
        if let route { accepted[done] = OnboardingAcceptance(route: route, text: text) }
        if done == .source, step == .source { moveOnFromSource(); return }
        guard !holds, done == step, !dwell.isCounting, !dwell.isLatched, let seconds = done.dwell else { return }
        let following = nextStep?.shortTitle ?? OnboardingStep.thanks.shortTitle
        dwell.schedule(seconds, next: following) { [weak self] in self?.next() }
    }

    /// Step 1 is its own Continue: after the click's beat the chosen key flies
    /// on to step 2 in one motion, with no pill.
    private func moveOnFromSource() {
        sourceMove?.cancel()
        let choice = progress.source
        sourceMove = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.pause(Self.sourceBeat)
            guard !Task.isCancelled, self.step == .source, self.progress.source == choice else { return }
            self.next()
        }
    }

    private func begin(_ kind: SharedModelKind, keepingLocalSpeech: Bool = false) -> Int {
        if kind == .speech, !keepingLocalSpeech { resumeDefaults?.removeObject(forKey: PendingOnboardingSpeech.key) }
        let action = (latest[kind] ?? 0) + 1
        latest[kind] = action
        return action
    }

    private func isLatest(_ action: Int, _ kind: SharedModelKind) -> Bool { latest[kind] == action }

    // MARK: - 1. Source

    /// On this Mac: download the model (or use the downloaded one) and give it
    /// every speech feature it serves. The download and the route outlive the
    /// window, like before: the download's task holds this model until it
    /// lands, so closing onboarding mid-download still sets the route, unless
    /// a newer speech choice came first (here, or in Settings meanwhile).
    // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
    func chooseOnThisMac() {
        if route?.goal == nil { route?.opening?.usingKey = false }
        progress.source = .onThisMac
        progress.speechExpected = true
        startOnDevice(PendingOnboardingSpeech(models: models, defaults: resumeDefaults))
    }

    private func startOnDevice(_ pending: PendingOnboardingSpeech) {
        let action = begin(.speech, keepingLocalSpeech: true)
        let ready = onDevice.status == .ready
        if !ready { succeed(.source, "Speech on this Mac") }
        Task { @MainActor in
            let applied = await pending.apply(in: resumeDefaults, models: models, controller: onDevice,
                                              wanted: { self.isLatest(action, .speech) })
            guard let applied, isLatest(action, .speech) else { return }
            notes = models.sharedRow(.speech)?.notes ?? []
            if applied || dropSpeech.isReady {
                if ready { succeed(.source, "Speech on this Mac") }
            } else if !OnDeviceSpeechModelController.filesInPlace(onDevice.status) {
                outcomes[.source] = .failed("The download did not finish. Try again or use your key.")
            } else {
                outcomes[.source] = .failed(notes.first ?? "Couldn't use the model on this Mac")
            }
        }
    }

    func chooseYourKey() {
        if route?.goal == nil { route?.opening?.usingKey = true }
        _ = begin(.speech)
        progress.source = .yourKey
        progress.speechExpected = dropSpeech.isReady
        succeed(.source, "Your key")
    }

    // MARK: - 2. Speech key

    /// Saves (or, with an empty key, reuses the saved) key of `provider`,
    /// checks it like Settings does and makes it the shared Speech.
    func useSpeechKey(_ key: String, provider: AIProviderKind) async {
        guard let account = APIAndModelsViewModel.builtInAccount(for: provider) else { return }
        let model = ModelRegistry.recommended(for: .dropFast, kind: provider)
        // The preview offers OpenAI before the app has a speech model for it.
        guard model != nil || isPreview else { return }
        let action = begin(.speech)
        attempts[.speechKey] = .provider(provider)
        if provider == .deepgram, let model,
           let error = DeepgramLanguagePolicy.configurationError(model: model, language: language?.code) {
            let message = error.localizedDescription + " Go back to Language or choose another speech provider."
            keyProblems[.speechKey] = .other(message)
            outcomes[.speechKey] = .failed(message)
            return
        }
        outcomes[.speechKey] = .working("Checking the \(provider.displayName) key…")
        let problem = await saveOrCheck(key, account: account)
        // A newer speech choice answers for this step now; this key stays saved.
        guard isLatest(action, .speech) else { return }
        keyProblems[.speechKey] = problem
        if let problem {
            outcomes[.speechKey] = .failed(problem.message(provider: provider.displayName))
            return
        }
        guard let model else {
            progress.speechExpected = true
            pickedModels.remove(.speechKey)
            succeed(.speechKey, "\(provider.displayName) speech", route: .provider(provider))
            return
        }
        let applied = await models.selectShared(model: model, account: account, kind: .speech, replaceCustom: false,
                                                stillWanted: { [weak self] in self?.isLatest(action, .speech) ?? false })
        guard isLatest(action, .speech) else { return }
        notes = models.sharedRow(.speech)?.notes ?? []
        guard applied || dropSpeech.isReady else {
            outcomes[.speechKey] = .failed(notes.first ?? "\(provider.displayName) could not be used for speech")
            return
        }
        progress.speechExpected = true
        pickedModels.remove(.speechKey)
        // One speech model per provider, the one Settings -> Speech sets: no
        // choice here, the step moves on (the owner, REV 54).
        // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
        succeed(.speechKey, model, route: .provider(provider))
    }

    // MARK: - 3. Language model key

    /// The model the LLM step preselects for `provider`: the recommended one
    /// for the shared LLM row's features when the registry has it, otherwise
    /// the newest catalog model they can use. OpenAI has no registry default:
    /// its live catalog is the source. Whytap Agent has a separate model choice.
    func preselectedModel(_ provider: AIProviderKind) -> String? {
        // The provider's current catalog decides (its recommended family's
        // newest model); the registry only before the catalog is there.
        // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
        recommendedModel(.llmKey, provider: provider) ?? ModelRegistry.recommended(for: SharedModelKind.llm.pickerFeature, kind: provider)
    }

    /// The model a key step marks "Recommended": the language model step's
    /// family pick (OnboardingModelPick.recommended), the speech step's
    /// registry model. The one place the onboarding recommends a model.
    func recommendedModel(_ step: OnboardingStep, provider: AIProviderKind? = nil) -> String? {
        switch step {
        case .llmKey:
            let provider = provider ?? llmProvider
            return OnboardingModelPick.recommended(allChoices(for: provider, speech: false), provider: provider)?.id
        case .speechKey:
            return ModelRegistry.recommended(for: .dropFast, kind: provider ?? speechProvider)
        default:
            return nil
        }
    }

    // MARK: - The model, after a key is accepted

    /// The models a key step offers for its provider, newest first, each
    /// with a short price when the catalogs know it.
    func modelChoices(_ step: OnboardingStep, provider: AIProviderKind? = nil) -> [OnboardingModelChoice] {
        // Only the language model step offers a choice: speech has one model
        // per provider (REV 54).
        switch step {
        case .llmKey: return choices(for: provider ?? llmProvider, speech: false)
        default: return []
        }
    }

    /// Every usable model of the step's provider, for the search in
    /// "Choose model" (the list itself shows a selection).
    func modelCatalog(_ step: OnboardingStep, provider: AIProviderKind? = nil) -> [OnboardingModelChoice] {
        switch step {
        case .llmKey:
            return allChoices(for: provider ?? llmProvider, speech: false).filter { OnboardingModelPick.isListed($0.id, speech: false) }
        default: return []
        }
    }

    private func choices(for provider: AIProviderKind, speech: Bool) -> [OnboardingModelChoice] {
        let all = allChoices(for: provider, speech: speech)
        var listed = OnboardingModelPick.listed(all, speech: speech, router: provider == .openRouter)
        // The recommended model is always on the list, and first.
        if let id = recommendedModel(speech ? .speechKey : .llmKey, provider: provider),
           let recommended = all.first(where: { $0.id == id }) ?? listed.first(where: { $0.id == id }) {
            listed.removeAll { $0.id == id }
            listed.insert(recommended, at: 0)
        }
        return listed
    }

    private func allChoices(for provider: AIProviderKind, speech: Bool) -> [OnboardingModelChoice] {
        _ = revision
        guard let account = APIAndModelsViewModel.builtInAccount(for: provider) else { return [] }
        let options = models.sections(for: speech ? .dropFast : SharedModelKind.llm.pickerFeature).filter { $0.account == account }.flatMap(\.options)
        let usable = options.filter { if case .notSupported = $0.state { return false } else { return true } }
        let all = usable.map { option -> OnboardingModelChoice in
            let perMinute = provider == .openAI ? ModelRegistry.openAISpeechUSDPerMinute(option.model) : nil
            let price = speech ? perMinute.map { "$\(OnboardingModelPick.minutePrice($0)) / min" }
                               : OnboardingModelPick.shortPrice(option.priceLabel)
            return OnboardingModelChoice(id: option.model, price: price, date: option.catalogDate,
                                         outputPerMillion: speech ? nil : OnboardingModelPick.outputPrice(option.priceLabel))
        }
        return all
    }

    /// The model the step's shared row runs on its provider now.
    /// The model checked in "Choose model": none until the person picks one
    /// (the owner: "the checkmark after the choice"); the recommended model
    /// is only tagged until then, and Next keeps it.
    // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
    func checkedModel(_ step: OnboardingStep) -> String? {
        pickedModels.contains(step) ? currentModel(step) : nil
    }

    func currentModel(_ step: OnboardingStep) -> String? {
        _ = revision
        let kind: SharedModelKind = step == .speechKey ? .speech : .llm
        let provider = accepted[step]?.route.provider ?? (step == .speechKey ? speechProvider : llmProvider)
        guard let choice = models.sharedRow(kind)?.choice,
              choice.account == APIAndModelsViewModel.builtInAccount(for: provider) else { return nil }
        return choice.model
    }

    /// The pause after a picked model is applied, before the step moves on.
    static let afterModelPick: TimeInterval = 0.78

    /// A model is being applied on this step.
    @Published private(set) var choosingModel: OnboardingStep?

    /// The person picked another model on an accepted key step: it goes
    /// through the shared row like the first pick, then the step moves on.
    /// Key steps where the person picked a model in "Choose model" (the
    /// recommended one included): its button then names that model.
    @Published private(set) var pickedModels: Set<OnboardingStep> = []

    /// "Choose model" opened or closed without a pick: the automatic move
    /// waits while the list is open and goes on from where it was.
    func modelMenu(open: Bool) {
        if open { dwell.latch() } else if dwell.isLatched { dwell.resume() }
    }

    func chooseModel(_ id: String, on step: OnboardingStep) async {
        guard step == .llmKey, choosingModel == nil else { return }
        // Only the accepted provider's list picks: a provider whose key was
        // not checked here never gets the route by a model pick.
        // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
        let shown = step == .speechKey ? speechProvider : llmProvider
        guard let route = accepted[step]?.route, route == .provider(shown), let provider = route.provider else { return }
        if step == self.step, dwell.isCounting || dwell.isLatched { dwell.cancel() }
        // The model already set (the recommended one): picked, nothing to change.
        if currentModel(step) == id {
            pickedModels.insert(step)
            outcomes[step] = .done(id)
            accepted[step]?.text = id
            moveOnAfterPick(step)
            return
        }
        let kind: SharedModelKind = step == .speechKey ? .speech : .llm
        guard let account = APIAndModelsViewModel.builtInAccount(for: provider) else { return }
        let action = begin(kind)
        attempts[step] = route
        choosingModel = step
        defer { if choosingModel == step { choosingModel = nil } }
        if step == .llmKey { llmModel = id }
        let applied = await models.selectShared(model: id, account: account, kind: kind, replaceCustom: false,
                                                stillWanted: { [weak self] in self?.isLatest(action, kind) ?? false })
        guard isLatest(action, kind) else { return }
        notes = models.sharedRow(kind)?.notes ?? []
        revision += 1
        guard applied || models.sharedRow(kind)?.choice?.model == id else {
            outcomes[step] = .failed(notes.first ?? "\(provider.displayName) · \(id) could not be used")
            return
        }
        pickedModels.insert(step)
        outcomes[step] = .done(id)
        accepted[step]?.text = id
        moveOnAfterPick(step)
    }

    private func moveOnAfterPick(_ step: OnboardingStep) {
        guard step == self.step, !dwell.isCounting, !dwell.isLatched else { return }
        let following = nextStep?.shortTitle ?? OnboardingStep.thanks.shortTitle
        dwell.schedule(Self.afterModelPick, next: following) { [weak self] in self?.next() }
    }

    // MARK: - Key steps: the field and your own server

    /// The key in a key step's field changed: an earlier refusal no longer
    /// describes it. An accepted key stays accepted until a new check.
    func keyEdited(on step: OnboardingStep) {
        guard case .failed = latest(step) else { return }
        outcomes[step] = .idle
        keyProblems[step] = nil
    }

    /// Return on a key whose format names no offered provider and no mark
    /// was picked: a format problem, never a guess.
    // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
    func rejectUnrecognizedKey(on step: OnboardingStep) {
        // The search step has one provider: a key without its format is a
        // format problem, not "which provider is it".
        let problem: OnboardingKeyProblem = step == .search ? .format : .unrecognized
        keyProblems[step] = problem
        attempts[step] = shownRoute(step)
        outcomes[step] = .failed(problem.message(provider: step == .search ? "Tavily" : ""))
    }

    /// The key steps showing their own-server fields in place of the key
    /// field (the "Self-hosted" mark). The step itself does not change.
    // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
    @Published private(set) var serverForms: Set<OnboardingKeyStageKind> = []
    /// The server this onboarding added for a step, reused when the same
    /// address and key are tried again (another model, or after a refusal).
    private var addedServers: [OnboardingKeyStageKind: (address: String, key: String, account: ProviderAccount)] = [:]

    func showsServerForm(_ kind: OnboardingKeyStageKind) -> Bool { serverForms.contains(kind) }

    /// The server added on the other key step, its address and key filled in
    /// so the person names only this step's model.
    func serverPrefill(for kind: OnboardingKeyStageKind) -> OnboardingServerDraft? {
        let other: OnboardingKeyStageKind = kind == .speech ? .languageModel : .speech
        guard kind != .search, let added = addedServers[other] else { return nil }
        return OnboardingServerDraft(address: added.address, key: added.key)
    }

    /// "Self-hosted": the step's key field turns into the server's
    /// fields, in the same window and step, in the app and the preview alike.
    func useOwnServer(_ kind: OnboardingKeyStageKind) {
        guard kind.serverHelp != nil else { return }
        clearFailure(kind.step)
        serverForms.insert(kind)
    }

    /// A provider mark, Escape or Back: the fields turn back into the key field.
    func closeServerForm(_ kind: OnboardingKeyStageKind) {
        clearFailure(kind.step)
        serverForms.remove(kind)
    }

    private func clearFailure(_ step: OnboardingStep) {
        guard case .failed = latest(step) else { return }
        outcomes[step] = .idle
        keyProblems[step] = nil
    }

    /// The server's Return: the server is added the way Settings adds one
    /// (its address answers, the key if any is accepted), its model passes
    /// the same small check, and the shared Speech or LLM row takes it. On
    /// success the step is done and moves on like an accepted key, straight
    /// to the next step.
    func saveServer(_ server: OnboardingServerDraft, on kind: OnboardingKeyStageKind) async {
        let step = kind.step
        attempts[step] = .server
        guard let url = server.url else {
            outcomes[step] = .failed("Enter an address like http://localhost:11434/v1"); return
        }
        let name = server.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { outcomes[step] = .failed("Enter the model's name"); return }
        let shared: SharedModelKind = kind == .speech ? .speech : .llm
        let action = begin(shared)
        keyProblems[step] = nil
        outcomes[step] = .working("Checking \(server.name)…")
        let address = url.absoluteString
        let key = server.key.trimmingCharacters(in: .whitespacesAndNewlines)
        let account: ProviderAccount
        // The same server from either key step is added once.
        if let added = addedServers.values.first(where: { $0.address == address && $0.key == key }) {
            account = added.account
            addedServers[kind] = added
        } else {
            if let problem = await models.addServer(name: server.name, baseURL: address, key: key, proposeModels: false) {
                guard isLatest(action, shared) else { return }
                outcomes[step] = .failed(problem); return
            }
            guard isLatest(action, shared) else { return }
            guard let added = models.lastAddedServer else { outcomes[step] = .failed("Couldn't add the server"); return }
            addedServers[kind] = (address, key, added)
            account = added
        }
        let modelKind: ServerModel.Kind = kind == .speech ? .transcription : .llm
        if !models.serverHasModel(name, kind: modelKind, on: account) {
            let connection: ServerSheetConnection
            switch models.serverSheetConnection(baseURL: address, typedKey: key, account: account) {
            case .success(let made): connection = made
            case .failure(let problem): outcomes[step] = .failed(problem.message); return
            }
            let result = await models.checkServerModel(name, kind: modelKind, on: connection)
            guard isLatest(action, shared) else { return }
            switch result {
            case .passed: break
            case .failed(let text): outcomes[step] = .failed(text); return
            case .unreachable(let text): keyProblems[step] = .unreachable; outcomes[step] = .failed(text); return
            }
            if let problem = models.addServerModel(name, kind: modelKind, checked: true, to: account) {
                outcomes[step] = .failed(problem); return
            }
        }
        let applied = await models.selectShared(model: name, account: account, kind: shared, replaceCustom: false,
                                                stillWanted: { [weak self] in self?.isLatest(action, shared) ?? false })
        guard isLatest(action, shared) else { return }
        notes = models.sharedRow(shared)?.notes ?? []
        guard applied || models.sharedRow(shared)?.choice != nil else {
            outcomes[step] = .failed(notes.first ?? "\(server.name) · \(name) could not be used"); return
        }
        if shared == .speech { progress.speechExpected = true }
        pickedModels.remove(step)
        acceptedServerDrafts[kind] = server
        succeed(step, "\(server.name) · \(name)", route: .server)
    }

    /// The model the person picked on the LLM step, or `nil` for the preselected one.
    @Published var llmModel: String?

    func useLLMKey(_ key: String, provider: AIProviderKind) async {
        guard let account = APIAndModelsViewModel.builtInAccount(for: provider) else { return }
        let action = begin(.llm)
        attempts[.llmKey] = .provider(provider)
        outcomes[.llmKey] = .working("Checking the \(provider.displayName) key…")
        let problem = await saveOrCheck(key, account: account)
        guard isLatest(action, .llm) else { return }
        keyProblems[.llmKey] = problem
        if let problem {
            outcomes[.llmKey] = .failed(problem.message(provider: provider.displayName))
            return
        }
        // Saving the key loaded its catalog, so a catalog-only provider has a model now.
        guard let model = llmModel ?? preselectedModel(provider) else {
            outcomes[.llmKey] = .failed("\(provider.displayName) lists no model Whytap can use")
            return
        }
        let applied = await models.selectShared(model: model, account: account, kind: .llm, replaceCustom: false,
                                                stillWanted: { [weak self] in self?.isLatest(action, .llm) ?? false })
        guard isLatest(action, .llm) else { return }
        notes = models.sharedRow(.llm)?.notes ?? []
        guard applied || models.sharedRow(.llm)?.choice != nil else {
            outcomes[.llmKey] = .failed(notes.first ?? "\(provider.displayName) · \(model) could not be used")
            return
        }
        // With a choice of models the step waits for a pick or Next, which
        // keeps the recommended model already set.
        // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
        pickedModels.remove(.llmKey)
        succeed(.llmKey, model, holds: modelChoices(.llmKey, provider: provider).count > 1,
                route: .provider(provider))
    }

    /// A new key is checked for its shape here, then goes through Settings'
    /// save (provider check + Keychain); an empty one means "use the key
    /// already saved", checked for free.
    private func saveOrCheck(_ key: String, account: ProviderAccount) async -> OnboardingKeyProblem? {
        let candidate = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.isEmpty {
            guard models.accountIsAvailableForSelection(account) else { return .other("Paste the key first") }
            guard let status = await models.checkSavedKey(account) else {
                return .other("Couldn't read the \(account.kind.displayName) key from the Keychain")
            }
            if case .rejected = status { return OnboardingKeyProblem(status: status) ?? .refused }
            await models.refreshModels()
            return nil
        }
        guard OnboardingKeyProblem.looksLikeAKey(candidate) else { return .format }
        guard let failure = await models.replaceKeyReportingStatus(candidate, for: account) else { return nil }
        return failure.status.flatMap(OnboardingKeyProblem.init(status:)) ?? .other(failure.message)
    }

    /// Whether the provider has a saved key: named before any choice, so the
    /// secret is not read and no Keychain prompt can appear. The key is read
    /// only when the person uses it (`useSavedKey`).
    // WHY: .project-docs/decisions/2026-11-23-keyboard-control-protection-override.md
    func keySaved(_ provider: AIProviderKind) -> Bool {
        guard let account = APIAndModelsViewModel.builtInAccount(for: provider) else { return false }
        return models.hasSavedKey(account)
    }

    /// The step's providers whose key is already in the Keychain, in the
    /// order of the step's marks: named under the empty field so a key kept
    /// from an earlier setup is found without guessing its mark.
    // WHY: .project-docs/decisions/2026-11-23-keyboard-control-protection-override.md
    func savedKeyProviders(_ kind: OnboardingKeyStageKind) -> [AIProviderKind] {
        switch kind {
        case .speech: return speechProviders.filter(keySaved)
        case .languageModel: return Self.llmProviders.filter(keySaved)
        case .search: return []
        }
    }

    /// A click on a saved provider's name: its tab opens, and Return then
    /// uses its key (`useSavedKey`).
    func pickSavedKey(_ provider: AIProviderKind, on kind: OnboardingKeyStageKind) {
        switch kind {
        case .speech: speechProvider = provider
        case .languageModel: llmProvider = provider
        case .search: break
        }
    }

    /// Return in an empty key field: checks the key already saved for the
    /// open tab's provider; nothing when it has none.
    func useSavedKey(on kind: OnboardingKeyStageKind) async {
        switch kind {
        case .speech:
            guard keySaved(speechProvider) else { return }
            await useSpeechKey("", provider: speechProvider)
        case .languageModel:
            guard keySaved(llmProvider) else { return }
            await useLLMKey("", provider: llmProvider)
        case .search:
            guard tavily.configured else { return }
            await useSearchKey("")
        }
    }

    // MARK: - 4. Search

    func useSearchKey(_ key: String) async {
        attempts[.search] = .tavily
        outcomes[.search] = .working("Checking the Tavily key…")
        keyProblems[.search] = nil
        tavily.draftKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        await tavily.save()
        if tavily.messageIsError || !tavily.configured {
            let problem = tavily.lastFailure.map(OnboardingKeyProblem.init(tavily:)) ?? .other(tavily.message ?? "Key not accepted")
            keyProblems[.search] = problem
            outcomes[.search] = .failed(problem.message(provider: "Tavily"))
        } else {
            succeed(.search, "Tavily", route: .tavily)
        }
    }

    // MARK: - 5. Language

    /// The languages the speech route set on the speech steps can take:
    /// Deepgram's model lists its own; the other routes take the menu set
    /// (`AppLanguage.all`, the Soniox realtime languages).
    // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
    var speechLanguages: [AppLanguage] {
        _ = revision
        return Self.languages(account: models.sharedRow(.speech)?.choice?.account, model: models.sharedRow(.speech)?.choice?.model)
    }

    static func languages(account: ProviderAccount?, model: String?) -> [AppLanguage] {
        guard account == .deepgram, let model,
              let codes = DeepgramLanguagePolicy.supportedLanguageCodes(for: model) else { return AppLanguage.all }
        return AppLanguage.all.filter { codes.contains($0.code) }
    }

    /// Whether the speech route can find the language by itself (Deepgram
    /// models without "multi" cannot).
    var speechDetectsLanguage: Bool {
        Self.detectsLanguage(account: models.sharedRow(.speech)?.choice?.account, model: models.sharedRow(.speech)?.choice?.model)
    }

    static func detectsLanguage(account: ProviderAccount?, model: String?) -> Bool {
        guard account == .deepgram else { return true }
        return DeepgramLanguagePolicy.automaticLanguageCodes(for: model ?? "") != nil
    }

    /// Why a language is not offered: the route's own list (Soniox, whose
    /// realtime set is Whytap's menu, or a Deepgram model's), otherwise
    /// Whytap's dictation menu, never a guess about another provider.
    var speechLanguageLimit: String {
        let route = models.sharedRow(.speech)?.choice
        switch route?.account {
        case .soniox?: return "isn't available with Soniox"
        case .deepgram? where DeepgramLanguagePolicy.supportedLanguageCodes(for: route?.model ?? "") != nil:
            return "isn't available with Deepgram \(route?.model ?? "")"
        default: return "isn't in Whytap's dictation languages yet"
        }
    }

    /// `variant` ("en-GB") is stored beside the language; providers still
    /// get the language's own code.
    func setLanguage(_ language: AppLanguage?, variant: String? = nil) {
        preferences.selectedLanguage = language
        preferences.selectedLanguageVariant = language == nil ? nil : variant
        self.language = preferences.selectedLanguage
        languageVariant = preferences.selectedLanguageVariant
        let name = OnboardingLanguageVariant.all.first { $0.tag == languageVariant }
            .map { "\(language?.englishName ?? "") (\($0.code))" }
        succeed(.language, name ?? language?.englishName ?? "Detect automatically")
    }

    // MARK: - 6–8. Permissions

    var allSetupPermissionsGranted: Bool {
        permissions.keyboardUsable && (route?.goal == .call ||
            (permissions.snapshot.microphoneGranted && permissions.dropHotkeyStatus != .inputMonitoringRequired))
    }

    func requestKeyboard() {
        asking(.keyboard)
        if let requests { requests.keyboard() } else { permissions.requestAccessibility() }
    }

    func requestMicrophone() {
        guard step == .microphone || (step == .permissions && route?.goal != .call),
              !requested.contains(.microphone),
              !isPreview || requests != nil else { return }
        permissions.refresh(restartRecoveryPolling: false)
        guard permissions.snapshot.microphoneStatus == .notDetermined else { return }
        asking(.microphone)
        if let requests { requests.microphone() } else { permissions.promptForMicrophone() }
    }

    func requestInputMonitoring() {
        asking(.inputMonitoring)
        if let requests { requests.inputMonitoring() } else { permissions.requestInputMonitoring() }
    }

    /// Allow (or Allow again): the step waits for System Settings.
    private func asking(_ step: OnboardingStep) {
        requested.insert(step)
        if self.step == .permissions, step == .keyboard { autoRestartTried.remove(.permissions) }
        // A fresh Open System Settings may restart once more by itself.
        autoRestartTried.remove(step)
        if case .failed = latest(step) { outcomes[step] = .idle }
    }

    /// The access step's Allow.
    func requestAccess(_ step: OnboardingStep) {
        switch step {
        case .keyboard: requestKeyboard()
        case .microphone: requestMicrophone()
        case .inputMonitoring: requestInputMonitoring()
        case .screenRecording: requestScreenRecording()
        default: break
        }
    }

    /// Where the access step stands, from the system's own answer: only a
    /// granted check moves it on; nothing here pretends.
    func accessState(_ step: OnboardingStep) -> OnboardingAccessState {
        if needsRestart(step), !outcome(step).isDone { return .restarting }
        switch outcome(step) {
        case .done: return .granted
        case .failed: return .notOn
        default: return requested.contains(step) ? .waiting : .rest
        }
    }

    /// 27.3: the step's grant is on but works only after a restart.
    func needsRestart(_ step: OnboardingStep) -> Bool {
        switch step {
        case .permissions, .keyboard: return permissions.keyboardNeedsRestart
        case .screenRecording: return permissions.screenNeedsRestart
        default: return false
        }
    }

    /// Where keyboard control stands on 27.3, for the step's guide.
    var keyboardSetup: PermissionsSettingsViewModel.KeyboardSetup { permissions.keyboardSetup }

    /// The step's "Restart Whytap" (27.3): for a grant that is on but whose
    /// check only a new process sees.
    func restartWhytap() {
        restartTask?.cancel()
        restartTask = nil
        restartNote = permissions.restartWhytap() ? nil : permissions.restartBlocked
    }

    func openInputMonitoring() {
        // A partial grant can make this the first action after a relaunch.
        // Record the press so the usual guarded restart still applies.
        if step == .keyboard || step == .permissions { asking(.keyboard) }
        if let requests { return requests.openSettings(.inputMonitoring) }
        permissions.openInputMonitoring()
    }

    /// Asks macOS for system audio now, as a meeting's first recording would:
    /// a moment of a process tap whose audio is thrown away. macOS shows its
    /// question once; there is no way to read the answer.
    // WHY: .project-docs/decisions/2026-11-23-keyboard-control-protection-override.md
    func askSystemAudio() {
        guard !systemAudioAsked else { return }
        if step == .permissions { dwell.cancel() }
        systemAudioAsked = true
        resumeDefaults?.set(true, forKey: Self.systemAudioAskedKey)
        let probe = systemAudioProbe
        Task { await probe() }
    }

    /// The quiet "Open System Settings" while a step waits.
    func openSystemSettings(for step: OnboardingStep) {
        if let requests { return requests.openSettings(step) }
        switch step {
        case .keyboard: permissions.openKeyboardSettings()
        case .microphone: PermissionsHelper.openMicrophoneSettings()
        case .inputMonitoring: permissions.openInputMonitoring()
        case .screenRecording: openScreenRecordingSettings()
        default: break
        }
    }

    /// Coming back from System Settings: check again at once. A waiting step
    /// whose switch is still off says so, calmly, and offers Allow again;
    /// polling still moves it on if the switch turns on later.
    func recheckPermissions() {
        permissions.refresh(restartRecoveryPolling: false)
        guard [.keyboard, .microphone, .inputMonitoring, .screenRecording].contains(step),
              requested.contains(step), !latest(step).isDone, !needsRestart(step) else { return }
        // 27.3: the grant may show only after a restart; "Not on yet" would be wrong.
        if permissions.settingsOnly, step == .keyboard || step == .screenRecording { return }
        // macOS's own microphone dialog is still open: nothing was refused.
        if step == .microphone, permissions.snapshot.microphoneStatus == .notDetermined { return }
        outcomes[step] = .failed("Not on yet")
    }

    /// One request per launch, shared with Shot; afterwards System Settings.
    /// On 27.3 the step opens the pane, where the guide says to click +.
    // WHY: .project-docs/decisions/2026-11-22-shot-single-permission-prompt.md
    // WHY: .project-docs/decisions/2026-11-23-keyboard-control-protection-override.md
    func requestScreenRecording() {
        if step == .permissions { dwell.cancel() }
        asking(.screenRecording)
        // 27.3: the request shows nothing; the pane with + is the way.
        if permissions.settingsOnly { return openScreenRecordingSettings() }
        guard !screenAsking else { return }
        switch screenRecording.requestOnce(afterRequest: { [weak self] in self?.screenAsking = false }) {
        case .granted: permissions.refresh(restartRecoveryPolling: false)
        case .requested: screenAsking = true
        case .alreadyRequested: openScreenRecordingSettings()
        }
    }

    /// A permission that turns granted while its step is shown moves on; one
    /// granted earlier (another step, before the window) is only recorded.
    private func observePermissions() {
        permissions.$snapshot
            .combineLatest(permissions.$screenRecordingGranted, permissions.$dropHotkeyStatus)
            .sink { [weak self] snapshot, screen, hotkey in
                self?.permissionsChanged(snapshot: snapshot, screen: screen, hotkey: hotkey)
            }
            .store(in: &subscriptions)
    }

    private func permissionsChanged(snapshot: PermissionsHelper.Snapshot, screen: Bool, hotkey: DropHotkeyStatus) {
        let needsInputMonitoring = !permissions.settingsOnly && hotkey == .inputMonitoringRequired
        if needsInputMonitoring, !progress.needsInputMonitoring { progress.needsInputMonitoring = true }
        // Granted, revoked (a switch turned off in System Settings), the step's text.
        let settingsOnly = permissions.settingsOnly
        let launch = permissions.launchGrants
        let keyboard = PermissionsHelper.keyboardReady(snapshot, settingsOnly: settingsOnly)
        let keyboardRestart = PermissionsSettingsViewModel.needsRestart(keyboard: snapshot, launch: launch, settingsOnly: settingsOnly)
        let screenRestart = PermissionsSettingsViewModel.needsRestart(screen: screen, launch: launch, settingsOnly: settingsOnly)
        // 27.3: a grant made in System Settings works in a new process. On its
        // own step Whytap restarts and comes back here (the step is kept).
        // WHY: .project-docs/decisions/2026-11-23-keyboard-control-protection-override.md
        // Only after this step's own Open System Settings in this window:
        // a grant that is merely found here waits for the Restart button.
        // One try per press: a try blocked by a recording is not repeated by
        // this poll when the recording ends; the Restart button is the retry.
        let access = step == .permissions ? OnboardingStep.keyboard : step
        if requested.contains(access), !autoRestartTried.contains(step),
           (access == .keyboard && keyboardRestart) || (access == .screenRecording && screenRestart) {
            scheduleRestart()
        }
        // Combine sends the incoming snapshot before the published properties
        // are written. Evaluate the whole page against that same snapshot.
        let ready = keyboard && !keyboardRestart &&
            (route?.goal == .call || (snapshot.microphoneGranted && !needsInputMonitoring))
        if step == .permissions {
            if ready && !latest(.permissions).isDone { succeed(.permissions, "Permissions granted") }
            if !ready && latest(.permissions).isDone { revoked(.permissions) }
        }
        let now: [(OnboardingStep, Bool, Bool, String)] = [
            (.keyboard, keyboard && !keyboardRestart, !keyboard, "Keyboard control allowed"),
            (.microphone, snapshot.microphoneGranted, !snapshot.microphoneGranted, "Microphone allowed"),
            (.inputMonitoring, progress.needsInputMonitoring && !needsInputMonitoring && hotkey == .ready,
             needsInputMonitoring, "Keyboard access allowed"),
            (.screenRecording, screen && !screenRestart, !screen, "Screen Recording allowed"),
        ]
        for (permission, isGranted, isRevoked, text) in now {
            if isGranted, !granted.contains(permission) {
                granted.insert(permission)
                // Screen & system audio holds while system audio is still to ask.
                succeed(permission, text, holds: permission == .screenRecording && systemAudioPending)
            } else if isRevoked, granted.contains(permission) {
                revoked(permission)
            }
        }
    }

    /// A permission turned off after it was granted: the step no longer says
    /// it is allowed (nor moves on), and a fresh grant completes it again.
    // WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
    private func revoked(_ permission: OnboardingStep) {
        granted.remove(permission)
        requested.remove(permission)
        if latest(permission).isDone { outcomes[permission] = .idle }
        accepted[permission] = nil
        if permission == step, dwell.isCounting || dwell.isLatched { dwell.cancel() }
    }

    /// The restart after a 27.3 grant, a short beat after "Restarting…" shows.
    static let restartBeat: TimeInterval = 1.6

    private func scheduleRestart() {
        guard restartTask == nil, !isPreview else { return }
        let shown = step
        autoRestartTried.insert(shown)
        restartPending = true
        restartTask = Task { @MainActor [weak self] in
            await self?.pause(Self.restartBeat)
            guard let self else { return }
            self.restartPending = false
            guard !Task.isCancelled, self.step == shown, self.needsRestart(shown) else {
                self.restartTask = nil
                return
            }
            // The activity rules are checked now, at the moment of the quit.
            self.restartWhytap()
        }
    }

    private func startPolling() {
        stopPolling()
        // A person can spend several minutes in System Settings before confirming.
        // Leaving a permission step or closing the window invalidates this timer.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.pollTimer != nil else { return }
                self.permissions.refresh(restartRecoveryPolling: false)
            }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// A Drop press during the onboarding found a permission missing: the
    /// onboarding shows the first missing one instead of a repair window.
    func showPermissions() {
        if route != nil {
            if step == .tryDrop { beginSetup(.dictate) }
            else if steps.contains(.permissions) { show(.permissions, direction: .backward) }
            return
        }
        progress.permissionsMissing = true
        permissions.refresh(restartRecoveryPolling: false)
        show(permissions.keyboardUsable ? .microphone : .keyboard, direction: .forward)
    }

    // MARK: - Try Drop

    var dropMode: TranscriptionMode { dropSpeech.mode() }

    private var missingAccess: OnboardingStep? {
        if !permissions.keyboardUsable { return .keyboard }
        if !permissions.snapshot.microphoneGranted { return .microphone }
        if !permissions.settingsOnly && permissions.dropHotkeyStatus == .inputMonitoringRequired { return .inputMonitoring }
        return nil
    }

    var dropAccessMissing: Bool { missingAccess != nil }

    func returnToAccess() {
        guard step == .tryDrop else { return }
        if route != nil { return beginSetup(.dictate) }
        permissions.refresh(restartRecoveryPolling: false)
        guard let missing = missingAccess else { return }
        if !steps.contains(missing) { progress.permissionsMissing = true }
        show(missing, direction: .backward)
    }

    func retryDrop() {
        guard step == .tryDrop else { return }
        dwell.cancel()
        tryCheck?.cancel()
        tryDropSeconds = nil
        lastDropText = nil
        outcomes[.tryDrop] = .idle
    }

    func noteDictated() {
        guard step == .tryDrop else { return }
        tryCheck?.cancel()
        tryDropSeconds = voice.startedAt.map { max(0.1, Date().timeIntervalSince($0)) }
        succeed(.tryDrop, "That's Drop")
    }

    /// A take on Try Drop that ends with nothing in the field says so calmly:
    /// nothing heard, Drop's own delivery failed, or the text went to another
    /// field. A new take clears it.
    private func observeVoice() {
        voice.$working
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] working in self?.dropWorkingChanged(working) }
            .store(in: &subscriptions)
    }

    private func dropWorkingChanged(_ working: Bool) {
        tryCheck?.cancel()
        guard step == .tryDrop, !latest(.tryDrop).isDone else { return }
        if working {
            if case .failed = latest(.tryDrop) { outcomes[.tryDrop] = .idle }
            return
        }
        let voice = self.voice
        let quiet = tryQuietSeconds
        tryCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(quiet * 1_000_000_000))
            guard let self, !Task.isCancelled, self.step == .tryDrop, !voice.working,
                  !self.latest(.tryDrop).isDone else { return }
            if case .failed = self.latest(.tryDrop) { return }
            self.outcomes[.tryDrop] = .failed(voice.failedDelivery ? "Drop couldn’t finish that take — try again."
                                              : voice.inserted ? "The text went to another field — click this one and try again."
                                              : Self.noSpeech)
        }
    }

    static let noSpeech = "No speech heard — try again."

    /// Drop pressed before the model on this Mac is ready: what it is doing
    /// and how long it still needs, not an open-ended "in a moment".
    // WHY: .project-docs/decisions/2026-11-28-on-device-model-preparation.md
    static func modelNotReadyMessage(_ status: OnDeviceSpeechModelStatus, timeLeft: OnDeviceSpeechTimeLeft?) -> String {
        let left = OnDeviceSpeechProgressText.timeLeft(timeLeft ?? .estimating)
        if status == .preparing { return "The speech model is preparing · \(left). Drop works as soon as it's ready." }
        return "The speech model is still downloading · \(left). Drop works as soon as it's ready."
    }

    /// Drop was pressed before its speech was set up (or while the model is
    /// still downloading): said on the try step instead of Settings over it.
    func noteDropSetupFailure(_ feature: AIFeature) {
        if case .downloading = onDevice.status {
            outcomes[.tryDrop] = .failed(Self.modelNotReadyMessage(onDevice.status, timeLeft: onDevice.timeLeft))
        } else if onDevice.status == .preparing {
            outcomes[.tryDrop] = .failed(Self.modelNotReadyMessage(onDevice.status, timeLeft: onDevice.timeLeft))
        } else {
            outcomes[.tryDrop] = .failed("\(feature.title) has no speech model yet — set one in Settings.")
        }
    }

    // MARK: - Summary

    /// "Speech: ElevenLabs · LLM: Anthropic claude-sonnet-5-5", from the
    /// saved shared rows; empty parts are left out.
    var summary: String {
        _ = revision
        var parts: [String] = []
        if let speech = models.sharedRow(.speech)?.choice {
            parts.append("Speech: \(speech.account.kind == .onDevice ? "On this Mac" : speech.account.kind.displayName)")
        }
        if let llm = models.sharedRow(.llm)?.choice {
            parts.append("LLM: \(llm.account.kind.displayName) \(llm.model)")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Four pages and optional setup

extension OnboardingJourneyModel {
    enum ConversationSetup { case setUp, ready }

    func conversationSetup(for step: OnboardingStep) -> ConversationSetup {
        switch step {
        case .meetingSample:
            if meetingsReady && !transcriptOnly { return .ready }
        case .callSample:
            if agentReady { return .ready }
        default:
            return .ready
        }
        return .setUp
    }

    var meetingsReady: Bool {
        taskActions?.meetingsEnabled() == true && canEnableMeetings
    }

    var agentReady: Bool {
        taskActions?.agentEnabled() == true && models.agentModel.connected
    }

    /// Readiness may change in Settings or when a local download finishes.
    /// Only refresh on activation and changes, never on each animation frame.
    func refreshPractice() {
        guard route != nil, step == .tryDrop else { return }
        permissions.refresh(restartRecoveryPolling: false)
        let ready = dropSpeech.isReady
        if tourSpeechReady != ready { tourSpeechReady = ready }
    }

    func beginSetup(_ goal: OnboardingGoal) {
        guard step == goal.page, route?.goal == nil, let taskActions else { return }
        var path = OnboardingTaskRoute(goal: goal, opening: route?.opening)
        switch goal {
        case .dictate:
            refreshPractice()
            start.speechReady = tourSpeechReady
            start.languageChosen = language != nil || tourSpeechReady || outcome(.language).isDone
            start.keyboardGranted = permissions.keyboardUsable
            start.microphoneGranted = permissions.snapshot.microphoneGranted
            progress.permissionsMissing = false
            progress.needsInputMonitoring = !permissions.settingsOnly && permissions.dropHotkeyStatus == .inputMonitoringRequired
        case .notes:
            // Keep the Notes picker reachable even when speech alone is ready.
            path.needsSetup = transcriptOnly || !canEnableMeetings
        case .call:
            path.needsSetup = !taskActions.agentEnabled() || !models.agentModel.connected
            path.needsKeyboard = !permissions.keyboardUsable
        }
        route = path
        next()
    }

    /// Returning from setup keeps its feature on screen. Continue is always
    /// the only way to advance along the tour.
    func deferSetup() {
        guard let page = route?.goal?.page else { return }
        route = OnboardingTaskRoute(opening: route?.opening)
        show(page, direction: .backward)
        if page == .tryDrop { refreshPractice() }
    }

    // An empty Notes picker allows transcripts. A selected model must be usable.
    // WHY: docs/decisions/2026-12-29-first-task-onboarding.md
    var canEnableMeetings: Bool {
        modelReady(.meetings) && (transcriptOnly || modelReady(.meetingNotes))
    }

    private func modelReady(_ feature: AIFeature) -> Bool {
        let snapshot = FeatureSetupSnapshot(models: [feature: models.currentModelStatus(for: feature)])
        return FeatureCatalog.modelState(feature, snapshot: snapshot).isMet
    }

    var transcriptOnly: Bool {
        models.currentRoute(for: .meetingNotes) == nil
    }

    func confirmMeetingSetup() {
        guard step == .meetingReady, let taskActions else { return }
        guard canEnableMeetings else {
            route?.needsSetup = true
            show(.meetingModels, direction: .backward)
            return
        }
        if !taskActions.meetingsEnabled() { taskActions.enableMeetings() }
        next()
    }

    func confirmAgentSetup() {
        guard step == .agentSetup, let taskActions, models.agentModel.connected else { return }
        if !taskActions.agentEnabled(), let failure = taskActions.enableAgent() {
            taskError = failure
            return
        }
        next()
    }

    func chooseCallContext(subtitles: Bool) {
        guard step == .callContext || (step == .callSubtitles && !subtitles) else { return }
        guard !subtitles || models.agentModel.settings.allowActions else { return }
        // Leave the optional setup page through the choice that led to it.
        let wasOnSubtitles = step == .callSubtitles
        route?.subtitles = subtitles
        route?.needsKeyboard = !permissions.keyboardUsable
        if wasOnSubtitles {
            show(route?.needsKeyboard == true ? .permissions : .callQuestion, direction: .forward)
        } else { next() }
    }

    func saveTask(_ text: String) {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard step == .thanks, !title.isEmpty,
              savedTask == nil, let taskActions else { return }
        do {
            wasNewTask = try taskActions.addTask(title)
            savedTask = title
            taskError = nil
        } catch {
            taskError = "Couldn’t save the task. Edit the title and try again."
        }
    }
}
