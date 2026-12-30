import Foundation

/// The onboarding's one route change: the speech page's button names Drop,
/// and only Drop's speech rows (Fast and Smart) get the chosen model. Other
/// features stay as they are, and a Drop row that already runs keeps its
/// choice (a key or a sync that arrived during the download wins).
// WHY: .project-docs/decisions/2026-11-21-first-launch-onboarding.md
@MainActor
struct OnboardingDropSpeech {
    static let features: [AIFeature] = [.dropFast, .dropSmart]
    /// The speech providers offered under "I have an API key".
    static let keyProviders: [AIProviderKind] = [.soniox, .deepgram, .elevenLabs]

    let routing: AIRoutingStore
    let resolver: FeatureRouteResolver
    let mode: @MainActor () -> TranscriptionMode

    init(routing: AIRoutingStore? = nil, keys: ProviderKeyStore = ProviderKeyStore(),
         onDevice: OnDeviceSpeechReadiness = .live,
         mode: @escaping @MainActor () -> TranscriptionMode = { UserPreferencesCache.shared.currentMode }) {
        let routing = routing ?? .shared
        self.routing = routing
        self.resolver = FeatureRouteResolver(routing: routing, keys: keys, onDevice: onDevice)
        self.mode = mode
    }

    /// The speech route of the current Drop mode can run now.
    var isReady: Bool { runs(.drop(mode())) }

    func runs(_ feature: AIFeature) -> Bool { (try? resolver.resolve(feature)) != nil }

    /// Assigns `model` on `account` to the Drop speech rows that cannot run
    /// now. Returns the rows it changed.
    @discardableResult
    func use(_ account: ProviderAccount, model: String) -> [AIFeature] {
        let changed = Self.features.filter { !runs($0) }
        for feature in changed {
            routing.setRoute(FeatureRoute(account: account, model: model), for: feature)
        }
        return changed
    }

    /// On this Mac after its model is in place.
    @discardableResult
    func useOnDevice() -> [AIFeature] {
        use(.thisMac, model: ModelRegistry.onDeviceSpeechModel)
    }

    /// The built-in provider's recommended live model, after its key was saved.
    @discardableResult
    func use(provider kind: AIProviderKind) -> [AIFeature] {
        guard let account = Self.account(for: kind),
              let model = ModelRegistry.recommended(for: .dropFast, kind: kind) else { return [] }
        return use(account, model: model)
    }

    /// The person picked this on the speech page and pressed Continue (or
    /// saved its key there): both Drop rows get it. A row already running on
    /// the same account keeps its model.
    @discardableResult
    func choose(_ account: ProviderAccount, model: String) -> [AIFeature] {
        let changed = Self.features.filter { routing.route(for: $0)?.account != account || !runs($0) }
        for feature in changed {
            routing.setRoute(FeatureRoute(account: account, model: model), for: feature)
        }
        return changed
    }

    @discardableResult
    func choose(provider kind: AIProviderKind) -> [AIFeature] {
        guard let account = Self.account(for: kind),
              let model = ModelRegistry.recommended(for: .dropFast, kind: kind) else { return [] }
        return choose(account, model: model)
    }

    @discardableResult
    func chooseOnDevice() -> [AIFeature] {
        choose(.thisMac, model: ModelRegistry.onDeviceSpeechModel)
    }

    /// The account the current Drop mode's speech row runs on now.
    var currentAccount: ProviderAccount? {
        let feature = AIFeature.drop(mode())
        return runs(feature) ? routing.route(for: feature)?.account : nil
    }

    nonisolated static func account(for kind: AIProviderKind) -> ProviderAccount? {
        switch kind {
        case .soniox: return .soniox
        case .deepgram: return .deepgram
        case .elevenLabs: return .elevenLabs
        case .onDevice: return .thisMac
        case .openRouter, .openAI, .anthropic, .openAICompatible: return nil
        }
    }
}

/// What a feature row on the last page offers: its switch, or a way to a
/// model when the feature has none that runs.
enum OnboardingFeatureAction: Equatable {
    case toggle
    case addModel(AIFeature)

    /// Meetings needs both its speech and its notes model.
    @MainActor
    static func meetings(_ speech: OnboardingDropSpeech) -> OnboardingFeatureAction {
        for feature in [AIFeature.meetings, .meetingNotes] where !speech.runs(feature) {
            return .addModel(feature)
        }
        return .toggle
    }

    /// A previous coding tool choice still needs explicit Agent model setup.
    // WHY: .project-docs/decisions/2026-12-23-native-only-agent.md
    static func agent(activeProvider: CLIProviderID?) -> OnboardingFeatureAction {
        activeProvider == .native ? .toggle : .addModel(.agent)
    }
}

/// A user's explicit local speech choice can outlive the window and the
/// process. Keep the pre-download routes on this Mac only. A newer speech
/// choice in onboarding or Settings supersedes this one.
/// WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
@MainActor
struct PendingOnboardingSpeech: Codable, Equatable {
    static let key = "sidekey.onboarding.pendingLocalSpeech.v1"
    private let id: UUID
    private let routes: [FeatureRoute?]

    init(models: APIAndModelsViewModel, defaults: UserDefaults?) {
        id = UUID()
        routes = SharedModelKind.speech.features.map(models.currentRoute(for:))
        defaults?.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    private static func read(_ defaults: UserDefaults) -> Self? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func resume(in defaults: UserDefaults?, models: APIAndModelsViewModel, supported: Bool) -> Self? {
        guard let defaults, defaults.object(forKey: key) != nil else { return nil }
        guard supported, let pending = read(defaults), pending.unchanged(in: models) else {
            defaults.removeObject(forKey: key)
            return nil
        }
        return pending
    }

    /// Closing the window ends the tour. A subsequent quit while the
    /// download is running must still leave a resumable choice.
    static func resumeAfterFinish(in defaults: UserDefaults, models: APIAndModelsViewModel? = nil,
                                  controller: OnDeviceSpeechModelController? = nil,
                                  supported: Bool = OnDeviceSpeechModelStore.isSupportedHost) {
        guard defaults.object(forKey: key) != nil else { return }
        let models = models ?? APIAndModelsViewModel()
        guard let pending = resume(in: defaults, models: models, supported: supported) else { return }
        Task { await pending.apply(in: defaults, models: models, controller: controller ?? .shared) }
    }

    private func unchanged(in models: APIAndModelsViewModel) -> Bool {
        routes == SharedModelKind.speech.features.map(models.currentRoute(for:))
    }

    /// nil when superseded, false on a failed download or assignment.
    func apply(in defaults: UserDefaults?, models: APIAndModelsViewModel,
               controller: OnDeviceSpeechModelController,
               wanted: @MainActor () -> Bool = { true }) async -> Bool? {
        func current() -> Bool {
            wanted() && (defaults.map { Self.read($0) == self } ?? true)
        }
        defer {
            if let defaults, Self.read(defaults) == self { defaults.removeObject(forKey: Self.key) }
        }
        guard current() else { return nil }
        // Preinstalled TinyASR needs no Parakeet package, including when
        // resuming a pending local choice made before the app was updated.
        let model: String
        if models.usesTinyASR {
            guard models.hasTinyASR else { return false }
            model = TinyASRSupport.modelID
        } else {
            if controller.status != .ready {
                guard await controller.download(waitForPreparation: false) else { return current() ? false : nil }
            }
            model = ModelRegistry.onDeviceSpeechModel
        }
        guard current(), unchanged(in: models) else { return nil }
        return await models.selectShared(model: model, account: .thisMac,
                                         kind: .speech, replaceCustom: false,
                                         stillWanted: { current() && unchanged(in: models) })
    }
}
