import XCTest
@testable import Sidekey

/// Gemini (Google AI Studio) is a key-only provider: its key is stored,
/// checked and backed up like the others, but no feature route, model picker,
/// proposal, onboarding step or resolver ever offers or runs it. Its one
/// consumer is Voice translation, which reads the key on its own.
/// Network is stubbed (`StubURLProtocol`), keys live in an in-memory store,
/// defaults in a throwaway suite: nothing reaches the login Keychain, no
/// window opens and no request leaves the Mac.
// WHY: .project-docs/decisions/2026-12-01-gemini-provider-key.md
@MainActor
final class GeminiProviderKeyTests: XCTestCase {
    private static let geminiKey = "AIzaSyD-synthetic-0123456789abcdefghijk"

    // MARK: - Identity

    func test_storage_id_round_trips_and_names_the_google_kind() throws {
        XCTAssertEqual(ProviderAccount.google.storageID, "google")
        XCTAssertEqual(ProviderAccount(storageID: "google"), .google)
        XCTAssertNil(ProviderAccount(storageID: "Google"), "one account, one spelling")
        XCTAssertNil(ProviderAccount(storageID: "gemini"))
        XCTAssertEqual(ProviderAccount.google.kind, .google)
        XCTAssertEqual(AIProviderKind.google.rawValue, "google")
        XCTAssertEqual(AIProviderKind.google.displayName, "Google", "the company, like the other tiles")

        let encoded = try JSONEncoder().encode(FeatureRoute(account: .google, model: GeminiLiveTranslatePrice.model))
        XCTAssertTrue(String(decoding: encoded, as: UTF8.self).contains("\"account\":\"google\""))
        XCTAssertEqual(try JSONDecoder().decode(FeatureRoute.self, from: encoded).account, .google)
    }

    func test_keychain_account_is_byok_google_api_key() throws {
        let (routing, keys) = try makeStores()
        XCTAssertEqual(ProviderAccount.googleKeychainAccount, "byok.google.api_key")
        XCTAssertEqual(ProviderAccount.google.keychainAccount(in: routing), "byok.google.api_key")
        XCTAssertNotEqual(ProviderAccount.google.keychainAccount(in: routing),
                          ProviderAccount.anthropic.keychainAccount(in: routing))

        try keys.save("  \(Self.geminiKey)\n", account: ProviderAccount.googleKeychainAccount)
        XCTAssertEqual(keys.lookup(account: "byok.google.api_key"), .key(Self.geminiKey))
    }

    // MARK: - Key check

    func test_key_check_sends_the_key_only_in_the_x_goog_api_key_header() async throws {
        let checker = makeChecker { _ in (200, [:], Data(#"{"models":[]}"#.utf8)) }
        let status = await checker.check(.google, apiKey: Self.geminiKey, server: nil, allowPaidProbe: true)

        XCTAssertEqual(status, .valid)
        XCTAssertEqual(StubURLProtocol.capturedRequests.count, 1, "one free request, no paid probe")
        let request = try XCTUnwrap(StubURLProtocol.capturedRequests.first)
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(url.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models")
        XCTAssertNil(url.query, "never ?key=")
        XCTAssertFalse(url.absoluteString.contains(Self.geminiKey))
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), Self.geminiKey)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func test_key_check_without_a_key_is_rejected_without_a_request() async {
        let checker = makeChecker { _ in (200, [:], Data()) }
        let status = await checker.check(.google, apiKey: "  ", server: nil, allowPaidProbe: false)
        XCTAssertEqual(status, .rejected(.invalidKey))
        XCTAssertTrue(StubURLProtocol.capturedRequests.isEmpty)
    }

    func test_key_check_status_mapping() async {
        let invalidKeyBody = #"""
        {"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT",
        "details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"API_KEY_INVALID",
        "domain":"googleapis.com","metadata":{"service":"generativelanguage.googleapis.com"}}]}}
        """#
        let otherBadRequest = #"{"error":{"code":400,"message":"Bad request","status":"INVALID_ARGUMENT"}}"#
        let table: [(Int, String, KeyStatus)] = [
            (200, "{}", .valid),
            (400, invalidKeyBody, .rejected(.invalidKey)),
            (400, otherBadRequest, .unreachable),
            (400, "<html>proxy</html>", .unreachable),
            (401, "{}", .rejected(.invalidKey)),
            (403, #"{"error":{"code":403,"status":"PERMISSION_DENIED"}}"#, .rejected(.invalidKey)),
            (429, #"{"error":{"code":429,"status":"RESOURCE_EXHAUSTED"}}"#, .unreachable),
            (500, "{}", .unreachable),
            (503, "{}", .unreachable),
        ]
        for (code, body, expected) in table {
            let checker = makeChecker { _ in (code, [:], Data(body.utf8)) }
            let status = await checker.check(.google, apiKey: Self.geminiKey, server: nil, allowPaidProbe: true)
            XCTAssertEqual(status, expected, "HTTP \(code) \(body.prefix(40))")
            XCTAssertEqual(StubURLProtocol.capturedRequests.count, 1, "HTTP \(code): no retry, no probe")
        }
    }

    func test_key_check_offline_is_unreachable() async {
        let checker = makeChecker { _ in throw URLError(.notConnectedToInternet) }
        let status = await checker.check(.google, apiKey: Self.geminiKey, server: nil, allowPaidProbe: true)
        XCTAssertEqual(status, .unreachable)
    }

    // MARK: - Not offered for any route

    func test_no_feature_has_a_model_use_or_recommended_model_on_gemini() {
        for feature in AIFeature.allCases {
            XCTAssertNil(feature.modelUse(on: .google), feature.rawValue)
            XCTAssertNil(ModelRegistry.recommended(for: feature, kind: .google), feature.rawValue)
        }
        XCTAssertFalse(ModelRegistry.models.contains { $0.kind == .google })
    }

    func test_catalog_fetch_for_gemini_lists_nothing_and_sends_nothing() async throws {
        StubURLProtocol.reset()
        addTeardownBlock { StubURLProtocol.reset() }
        StubURLProtocol.handler = { _ in (200, [:], Data(#"{"models":[{"name":"models/gemini"}]}"#.utf8)) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        addTeardownBlock { session.invalidateAndCancel() }

        let models = try await ModelCatalogFetcher(session: session)
            .fetch(account: .google, apiKey: Self.geminiKey, server: nil)
        XCTAssertTrue(models.isEmpty)
        XCTAssertTrue(StubURLProtocol.capturedRequests.isEmpty)
    }

    func test_route_on_gemini_never_resolves_even_with_its_key() throws {
        let (routing, keys) = try makeStores()
        try keys.save(Self.geminiKey, account: ProviderAccount.googleKeychainAccount)
        let resolver = FeatureRouteResolver(routing: routing, keys: keys, onDevice: .unavailable)
        let route = FeatureRoute(account: .google, model: GeminiLiveTranslatePrice.model)

        for feature in AIFeature.activeCases {
            XCTAssertThrowsError(try resolver.resolve(route, for: feature), feature.rawValue) { error in
                XCTAssertEqual(error as? FeatureRouteError, .notSet(feature))
            }
        }
        // A routing document naming Gemini (hand-edited, or from a newer build).
        routing.setRoute(route, for: .translation)
        XCTAssertThrowsError(try resolver.resolve(.translation)) { error in
            XCTAssertEqual(error as? FeatureRouteError, .notSet(.translation))
        }
    }

    func test_key_saves_with_a_tile_but_no_picker_section_proposal_or_route() async throws {
        let env = try makeViewModel()
        let model = env.model

        let failure = await model.addKey(Self.geminiKey, kind: .google)
        XCTAssertNil(failure)
        XCTAssertEqual(env.keys.lookup(account: "byok.google.api_key"), .key(Self.geminiKey))
        XCTAssertEqual(env.checker.accounts, [.google], "checked before saving")

        // The API keys tile knows the key; nothing else changes.
        let chip = try XCTUnwrap(model.chips.first { $0.account == .google })
        XCTAssertEqual(chip.title, "Google")
        XCTAssertEqual(chip.statusText, "Key works")
        XCTAssertNil(model.proposal, "no \"Use Gemini for\" offer")
        XCTAssertNil(model.unsetBanner, "a Gemini key alone sets up no feature model")
        for feature in AIFeature.allCases {
            XCTAssertNil(env.routing.route(for: feature), feature.rawValue)
        }

        // No picker, shared row, hint or app-control list offers Gemini.
        for feature in AIFeature.activeCases {
            XCTAssertFalse(model.sections(for: feature).contains { $0.account == .google }, feature.rawValue)
            XCTAssertFalse(model.missingProviderHint(for: feature)?.contains("Gemini") ?? false, feature.rawValue)
        }
        for kind in SharedModelKind.allCases {
            XCTAssertFalse(model.sharedSections(kind).contains { $0.account == .google }, kind.rawValue)
        }

        // Picking a Gemini model by hand (app control, a stale picker) is refused.
        let picked = await model.select(model: GeminiLiveTranslatePrice.model, account: .google, for: .translation)
        XCTAssertFalse(picked)
        XCTAssertNil(env.routing.route(for: .translation))

        // Removing the key forgets it and its status.
        model.remove(.google)
        XCTAssertEqual(env.keys.lookup(account: "byok.google.api_key"), .absent)
        XCTAssertFalse(model.chips.contains { $0.account == .google })
    }

    func test_rejected_key_is_not_saved() async throws {
        let env = try makeViewModel(status: .rejected(.invalidKey))
        let failure = await env.model.replaceKey(Self.geminiKey, for: .google)
        XCTAssertEqual(failure, "Key not accepted")
        XCTAssertEqual(env.keys.lookup(account: "byok.google.api_key"), .absent)
    }

    func test_tile_names_its_use() {
        XCTAssertTrue(AIProviderKind.allCases.contains(.google), "a tile in API keys")
        XCTAssertEqual(AIProviderKind.google.keyTileDetail, "Voice translation")
        XCTAssertEqual(ProviderKindIcon.assetName(for: .google), AgentModelBrand.google.assetName)
    }

    // MARK: - Onboarding

    func test_onboarding_recognises_a_gemini_key_but_never_offers_gemini() {
        XCTAssertFalse(OnboardingDropSpeech.keyProviders.contains(.google))
        XCTAssertFalse(OnboardingJourneyModel.llmProviders.contains(.google))
        XCTAssertNil(OnboardingKeyProvider.of(.google))
        XCTAssertNil(OnboardingDropSpeech.account(for: .google))
        XCTAssertTrue(OnboardingKeyProvider.prefixes.contains { $0.prefix == "AIza" && $0.kind == .provider(.google) })

        let offered = (OnboardingDropSpeech.keyProviders + [.openAI] + OnboardingJourneyModel.llmProviders)
            .compactMap(OnboardingKeyProvider.of) + [.tavily]
        XCTAssertNil(OnboardingKeyProvider.detect(Self.geminiKey, among: offered),
                     "a Gemini key names no onboarding provider")
    }

    // MARK: - Backup

    func test_backup_allow_list_carries_the_gemini_key() throws {
        XCTAssertTrue(ConfigBackupRegistry.credentialAccounts.contains("byok.google.api_key"))
        XCTAssertTrue(ConfigBackupRegistry.isCredentialAccount("byok.google.api_key"))
        XCTAssertNoThrow(try ConfigBackupRegistry.validate([:], credentials: ["byok.google.api_key": Self.geminiKey]))

        let suite = "GeminiBackup-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(try ConfigBackupRegistry.credentialAccounts(in: defaults).contains("byok.google.api_key"))
    }

    // MARK: - Costs

    func test_live_translate_prices() {
        XCTAssertEqual(GeminiLiveTranslatePrice.model, "gemini-4-live-translate")
        XCTAssertEqual(GeminiLiveTranslatePrice.inputUSDPerMinute, 0.00525, accuracy: 1e-9)
        XCTAssertEqual(GeminiLiveTranslatePrice.outputUSDPerMinute, 0.0315, accuracy: 1e-9)
        XCTAssertEqual(GeminiLiveTranslatePrice.usdPerMinute, 0.03675, accuracy: 1e-9)

        let context = AIUsageContext(feature: .translation, account: .google, model: GeminiLiveTranslatePrice.model)
        let event = AIUsageEvent.speech(context, seconds: 120)
        XCTAssertEqual(event.currency, .usd)
        XCTAssertEqual(event.basis, .estimated)
        XCTAssertEqual(try XCTUnwrap(event.amount), 0.0735, accuracy: 1e-9)

        let unknown = AIUsageEvent.speech(
            AIUsageContext(feature: .translation, account: .google, model: "gemini-other"), seconds: 120)
        XCTAssertNil(unknown.amount, "an unknown model has no price, never zero")
        XCTAssertEqual(unknown.basis, .unavailable)
    }

    // MARK: - Helpers

    private func makeChecker(
        handler: @escaping (URLRequest) throws -> (Int, [String: String], Data)
    ) -> ProviderKeyChecker {
        StubURLProtocol.reset()
        addTeardownBlock { StubURLProtocol.reset() }
        StubURLProtocol.handler = handler
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        addTeardownBlock { session.invalidateAndCancel() }
        return ProviderKeyChecker(session: session)
    }

    private func makeStores() throws -> (AIRoutingStore, ProviderKeyStore) {
        let suite = "GeminiKey-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let box = InMemoryTokenStore.Box()
        return (AIRoutingStore(defaults: defaults),
                ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) }))
    }

    /// Answers every key check with `status` and records which account asked.
    private final class Checker: ProviderKeyChecking, @unchecked Sendable {
        private let lock = NSLock()
        private let status: KeyStatus
        private var log: [ProviderAccount] = []
        init(_ status: KeyStatus) { self.status = status }
        var accounts: [ProviderAccount] { lock.withLock { log } }
        func check(_ account: ProviderAccount, apiKey: String?, server: ServerEndpoint?, allowPaidProbe: Bool) async -> KeyStatus {
            lock.withLock { log.append(account) }
            return status
        }
    }

    /// No catalog refresh, probe or endpoint list reaches a provider.
    private struct Offline: ModelCatalogFetching, ModelProbing, OpenRouterEndpointsFetching {
        func fetch(account: ProviderAccount, apiKey: String?, server: ServerEndpoint?) async throws -> [CatalogModel] {
            throw CatalogFetchError.offline
        }
        func probe(_ route: ResolvedRoute, use: ModelUse, catalog: CatalogModel?) async -> ProbeOutcome {
            .inconclusive(reason: "offline")
        }
        func endpoints(model: String, apiKey: String) async throws -> [OpenRouterEndpoint] { [] }
    }

    private struct ViewModelEnv {
        let model: APIAndModelsViewModel
        let routing: AIRoutingStore
        let keys: ProviderKeyStore
        let checker: Checker
    }

    private func makeViewModel(status: KeyStatus = .valid) throws -> ViewModelEnv {
        let suite = "GeminiViewModel-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let catalogURL = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".json")
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: catalogURL)
        }
        let routing = AIRoutingStore(defaults: defaults)
        let box = InMemoryTokenStore.Box()
        let keys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) })
        let checker = Checker(status)
        let offline = Offline()
        let model = APIAndModelsViewModel(
            routing: routing, keys: keys, catalogs: ModelCatalogStore(fileURL: catalogURL, fetcher: offline),
            checks: ModelCheckStore(defaults: defaults), keyStatuses: KeyStatusStore(defaults: defaults),
            keyChecker: checker, probe: offline, endpoints: offline, inputLanguage: { nil }, onDevice: .unavailable,
            subtitleEngine: SubtitleAudioTranslate.Choice(defaults: defaults))
        return ViewModelEnv(model: model, routing: routing, keys: keys, checker: checker)
    }
}
