import XCTest
@testable import Sidekey

@MainActor
final class RouteCredentialTests: XCTestCase {
    final class Vault {
        var denyDelete = true
        var items: [String: String] = [:]

        struct Item: TokenStore {
            struct Denied: Error {}
            let vault: Vault
            let account: String
            func read() throws -> String? { vault.items[account] }
            func save(_ token: String) throws { vault.items[account] = token }
            func delete() throws {
                if vault.denyDelete { throw Denied() }
                vault.items[account] = nil
            }
        }

        var keys: ProviderKeyStore { ProviderKeyStore { Item(vault: self, account: $0) } }
    }

    struct FixtureProvider: ModelCatalogFetching, ProviderKeyChecking, OpenRouterEndpointsFetching {
        func fetch(account: ProviderAccount, apiKey: String?, server: ServerEndpoint?) async throws -> [CatalogModel] {
            [CatalogModel(id: account == .openRouter ? "vendor/model" : "gpt-6.2-sol",
                          contextLength: 120_000, supportsTools: true,
                          reasoning: .init(mandatory: true, supportedEfforts: ["low", "high"]))]
        }
        func endpoints(model: String, apiKey: String) async throws -> [OpenRouterEndpoint] { [] }
        func check(_ account: ProviderAccount, apiKey: String?, server: ServerEndpoint?, allowPaidProbe: Bool) async -> KeyStatus {
            .valid
        }
    }

    @MainActor
    final class Fixture {
        let vault = Vault()
        let suite = UUID().uuidString
        let defaults: UserDefaults
        let routing: AIRoutingStore
        let provider: AgentProviderStore
        let settings: AgentSettingsStore
        let checks: ModelCheckStore
        let catalogs: ModelCatalogStore
        let keys: ProviderKeyStore
        let vm: APIAndModelsViewModel
        let file: URL
        let route = FeatureRoute(account: .openAI, model: "gpt-6.2-sol")

        init() throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            file = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
            routing = AIRoutingStore(defaults: defaults)
            provider = AgentProviderStore(defaults: defaults)
            catalogs = ModelCatalogStore(fileURL: file, fetcher: FixtureProvider())
            checks = ModelCheckStore(defaults: defaults)
            keys = vault.keys
            settings = AgentSettingsStore(defaults: defaults, routing: routing, catalogs: catalogs, whytapMCPCommand: { nil })
            try keys.save("synthetic", account: ProviderAccount.openAIKeychainAccount)
            try keys.save("speech-fixture", account: XCTUnwrap(ProviderAccount.soniox.keychainAccount(in: routing)))
            routing.setRoute(route, for: .agent)
            routing.setRoute(route, for: .translation)
            routing.setRoute(.init(account: .soniox, model: "stt-rt-v6"), for: .agentVoice)
            provider.markConnected(.native)
            let agent = AgentModelSettings(store: provider, settings: settings, keys: keys, probe: { .connected(sessionID: nil) })
            vm = APIAndModelsViewModel(routing: routing, keys: keys, catalogs: catalogs, checks: checks,
                keyStatuses: KeyStatusStore(defaults: defaults), keyChecker: FixtureProvider(), endpoints: FixtureProvider(),
                inputLanguage: { nil }, onDevice: .unavailable, agentSettings: settings, agentModel: agent,
                subtitleEngine: .init(defaults: defaults))
        }

        func selectOpenRouterWithMissingCatalog() async throws -> FeatureRoute {
            let route = FeatureRoute(account: .openRouter, model: "vendor/model")
            try keys.save("fixture", account: OpenRouterLLMKeyStore.account)
            await catalogs.refresh(.openRouter, apiKey: "fixture", server: nil)
            routing.setRoute(route, for: .agent)
            for feature in SharedModelKind.llm.features { routing.setRoute(route, for: feature) }
            settings.nativeEffort = "high"
            routing.llmSettings.setEffort("high", for: nil, route: route, catalogs: catalogs)
            catalogs.forget(.openRouter)
            vm.setPresented(false)
            vm.setPresented(true)
            return route
        }

        func cleanup() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file)
        }
    }

    func testDeleteFailureRetainsKeyRoutesAndAgentThenRetryDisconnectsOnlyAgentModel() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let state = f.routing.state
        XCTAssertNotNil(f.vm.remove(.openAI))
        XCTAssertEqual(f.routing.state, state)
        XCTAssertTrue(f.vm.agentModel.connected)
        XCTAssertTrue(f.vm.hasSavedKey(.openAI))
        f.vault.denyDelete = false
        XCTAssertNil(f.vm.remove(.openAI))
        XCTAssertNil(f.provider.activeProvider)
        XCTAssertNil(f.routing.route(for: .agent))
        XCTAssertNil(f.routing.route(for: .translation))
        XCTAssertFalse(f.vm.agentModel.connected)
        XCTAssertFalse(f.settings.canRunNativeAgent(keys: f.keys))
        XCTAssertFalse(f.vm.hasSavedKey(.openAI))
        XCTAssertNil(f.vm.remove(.openAI), "An already absent key can be removed")
        XCTAssertNoThrow(try FeatureRouteResolver(routing: f.routing, keys: f.keys).resolve(.agentVoice))
    }

    func testAgentRequiresItsOwnCredentialAndIgnoresSuccessForAnOldModel() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        f.vault.items[ProviderAccount.openAIKeychainAccount] = nil
        XCTAssertFalse(f.vm.agentModel.connected)
        XCTAssertFalse(f.settings.canRunNativeAgent(keys: f.keys))
        XCTAssertNoThrow(try FeatureRouteResolver(routing: f.routing, keys: f.keys).resolve(.agentVoice))
        try f.keys.save("replacement", account: ProviderAccount.openAIKeychainAccount)
        f.provider.disconnect()
        let agent = AgentModelSettings(store: f.provider, settings: f.settings, keys: f.keys) {
            f.routing.setRoute(.init(account: .openAI, model: "other"), for: .agent)
            return .connected(sessionID: nil)
        }
        await agent.useModel()
        XCTAssertNil(f.provider.activeProvider)
    }

    func testServerFailurePreservesDraftAndKeylessServerStillRuns() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let server = f.routing.addServer(name: "Local", baseURL: "https://fixture.invalid/v1")
        let account = ProviderAccount.server(server.id)
        f.routing.addModel(.init(name: "local", kind: .llm, checked: true), toServer: server.id)
        f.routing.setRoute(.init(account: account, model: "local"), for: .agent)
        XCTAssertTrue(f.vm.agentModel.connected)
        try f.keys.save("synthetic", account: server.keyAccount)
        let sheet = ServerSheetModel(viewModel: f.vm, account: account)
        let state = f.routing.state
        XCTAssertFalse(sheet.removeServer())
        XCTAssertNotNil(sheet.saveError)
        XCTAssertEqual(f.routing.state, state)
        XCTAssertEqual(sheet.draft.rows.first?.name, "local")
        XCTAssertTrue(f.vm.agentModel.connected)
        f.vault.denyDelete = false
        XCTAssertTrue(sheet.removeServer())
        XCTAssertNil(f.routing.server(server.id))
        XCTAssertNil(f.provider.activeProvider)
        XCTAssertEqual(f.routing.route(for: .translation), f.route)
    }

    func testCredentialChangeInvalidatesOnlyItsOwnChecksAndReoffersAgentModel() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let chat = ModelCheckKey(account: f.route.account.storageID, model: f.route.model, use: .chat)
        let tools = ModelCheckKey(account: f.route.account.storageID, model: f.route.model, use: .chatWithTools)
        let other = ModelCheckKey(account: ProviderAccount.openRouter.storageID, model: f.route.model, use: .chat)
        for key in [chat, tools, other] {
            f.checks.store(.failed(reason: "Old access"), for: key,
                           adapterVersion: ModelRegistry.adapterVersion(.openAI, key.use), at: Date())
        }
        f.checks.recordRefusal(feature: .translation, model: f.route.model, at: Date())
        let failure = await f.vm.replaceKey("new", for: .openAI)
        XCTAssertNil(failure)
        let saved = ModelCheckStore(defaults: f.defaults)
        XCTAssertNil(saved.record(for: chat))
        XCTAssertNil(saved.record(for: tools))
        XCTAssertNil(saved.refusedModel(for: .translation))
        XCTAssertNotNil(saved.record(for: other))
        f.routing.setRoute(nil, for: .agent)
        XCTAssertFalse(f.vm.agentModel.connected)
        XCTAssertTrue(f.vm.sections(for: .agent).contains { section in
            section.account == .openAI && section.options.contains { $0.model == f.route.model }
        })
    }

    private struct PausedClient: OpenRouterLLMClienting {
        let started: XCTestExpectation
        let gate: AsyncStream<Void>
        let refuses: Bool

        func listModels(endpoint: OpenAICompatibleLLMEndpoint) async throws -> [OpenRouterModelOption] { [] }
        func complete(endpoint: OpenAICompatibleLLMEndpoint, model: String,
                      messages: [OpenRouterChatMessage]) async throws -> String {
            started.fulfill()
            for await _ in gate {}
            if refuses { throw OpenRouterLLMError.unexpectedStatus(404, nil) }
            return #"["append",[],""]"#
        }
    }

    private func sendRequest(_ feature: AIFeature, fixture f: Fixture, client: PausedClient) async throws {
        let resolver = DirectLLMRouteResolver(feature: feature, routing: f.routing, keys: f.keys)
        if feature == .meetingNotes {
            let processor = MeetingBYOKProcessor(
                routing: f.routing, keys: f.keys, vocab: VocabularyCache(defaults: f.defaults),
                notesRoute: resolver, noteInstructions: MeetingNoteInstructions(defaults: f.defaults),
                openRouterClient: client, checks: f.checks, onDevice: .unavailable
            )
            let root = f.file.appendingPathExtension("meetings")
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try MeetingsStore(rootDirectory: root)
            let start = Date()
            let id = try await store.storeProcessedRecording(
                recordingId: UUID(), startedAt: start, endedAt: start.addingTimeInterval(3), duration: 3,
                title: "Test", markdown: MeetingBYOKProcessor.transcriptOnlyMarkdown,
                transcript: [TranscriptSegment(speaker: nil, start: 0, end: 3, text: "Fixture")], continuation: nil
            )
            do {
                let wrote = try await processor.makeNotesForTranscriptOnlyMeeting(id, language: nil, meetingsStore: store)
                XCTAssertTrue(wrote)
            } catch {
                await store.close()
                throw error
            }
            await store.close()
        } else {
            let processor = PostProcessor(llmRoute: resolver, openRouterClient: client, checks: f.checks)
            if feature == .dropEdit {
                let offer = await processor.repeatRoute()
                _ = try await processor.processRepeat("more", previous: "Hello", mode: .fast,
                                                      fillerTerms: [], expectedRoute: XCTUnwrap(offer))
            } else {
                _ = try await processor.process("raw")
            }
        }
    }

    func testOnlyCurrentCredentialCanSetOrClearARefusalWhileRequestIsSuspended() async throws {
        enum Change: CaseIterable { case replace, sync, unchanged }
        for feature in [AIFeature.dropSmartCleanup, .dropEdit, .meetingNotes] {
            for change in Change.allCases {
                for refuses in [true, false] {
                    let scenario = "\(feature) \(change) \(refuses ? "refusal" : "success")"
                    let f = try Fixture()
                    defer { f.cleanup() }
                    f.routing.setRoute(f.route, for: feature)
                    let gate = AsyncStream<Void>.makeStream()
                    defer { gate.continuation.finish() }
                    let client = PausedClient(started: expectation(description: scenario), gate: gate.stream,
                                              refuses: refuses)
                    let request = Task { try await sendRequest(feature, fixture: f, client: client) }
                    await fulfillment(of: [client.started], timeout: 3)
                    switch change {
                    case .replace:
                        let failure = await f.vm.replaceKey("new", for: .openAI)
                        XCTAssertNil(failure)
                    case .sync:
                        try f.keys.save("synced", account: ProviderAccount.openAIKeychainAccount)
                        SettingsSyncLiveReload.invalidateProviderChecks([ProviderAccount.openAIKeychainAccount],
                            routing: f.routing, checks: f.checks, statuses: KeyStatusStore(defaults: f.defaults),
                            catalogs: f.catalogs)
                    case .unchanged:
                        break
                    }
                    if !refuses {
                        f.checks.recordRefusal(feature: feature, model: f.route.model, at: Date())
                    }
                    gate.continuation.finish()
                    do {
                        try await request.value
                        XCTAssertFalse(refuses, scenario)
                    } catch let error as OpenRouterLLMError where refuses {
                        XCTAssertTrue(error.isModelRefusal, scenario)
                    } catch let error as MeetingNotesFailure where refuses {
                        XCTAssertEqual(error, MeetingNotesFailure(OpenRouterLLMError.unexpectedStatus(404, nil)))
                    }
                    let expected = change == .unchanged ? refuses : !refuses
                    let persisted = ModelCheckStore(defaults: f.defaults)
                    XCTAssertEqual(persisted.refusedModel(for: feature), expected ? f.route.model : nil, scenario)
                    let unsupported: Bool
                    if case .notSupported = f.vm.currentModelStatus(for: feature) { unsupported = true }
                    else { unsupported = false }
                    XCTAssertEqual(unsupported, expected, scenario)
                }
            }
        }
    }

    func testRefusalTracksKeylessServerAddressAndPinnedProvider() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let resolver = DirectLLMRouteResolver(feature: .dropSmartCleanup, routing: f.routing, keys: f.keys)
        let server = f.routing.addServer(name: "Test", baseURL: "https://fixture.invalid/v1")
        f.routing.setRoute(.init(account: .server(server.id), model: "model"), for: .dropSmartCleanup)
        let local = try await resolver.routeIfEnabled()
        let request = try XCTUnwrap(local)
        resolver.updateRefusal(for: request, refused: true, checks: f.checks)
        XCTAssertEqual(f.checks.refusedModel(for: .dropSmartCleanup), "model")
        f.routing.updateServer(server.id, name: "Test", baseURL: "https://other.invalid/v1", models: [])
        resolver.updateRefusal(for: request, refused: false, checks: f.checks)
        XCTAssertEqual(f.checks.refusedModel(for: .dropSmartCleanup), "model")

        try f.keys.save("fixture", account: OpenRouterLLMKeyStore.account)
        f.routing.setRoute(.init(account: .openRouter, model: "model", provider: "first"), for: .dropSmartCleanup)
        let pinned = try await resolver.routeIfEnabled()
        f.routing.setRoute(.init(account: .openRouter, model: "model", provider: "second"), for: .dropSmartCleanup)
        resolver.updateRefusal(for: try XCTUnwrap(pinned), refused: false, checks: f.checks)
        XCTAssertEqual(f.checks.refusedModel(for: .dropSmartCleanup), "model")
    }

    func testMissingCatalogKeepsExplicitEffortVisibleAndRestoresItOnRefresh() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let route = try await f.selectOpenRouterWithMissingCatalog()
        let llm = f.routing.llmSettings
        XCTAssertNil(f.settings.nativeEffort)
        XCTAssertNil(llm.effort(for: .translation, route: route, catalogs: f.catalogs))
        XCTAssertEqual(f.settings.pendingNativeEffort, "high")
        XCTAssertEqual(llm.pendingEffort(for: .translation, route: route, catalogs: f.catalogs), "high")
        await f.catalogs.refresh(.openRouter, apiKey: "fixture", server: nil)
        XCTAssertEqual(f.settings.nativeEffort, "high")
        XCTAssertEqual(llm.effort(for: .translation, route: route, catalogs: f.catalogs), "high")
        XCTAssertNil(f.settings.pendingNativeEffort)
        XCTAssertNil(llm.pendingEffort(for: .translation, route: route, catalogs: f.catalogs))
    }

    func testSyncUpgradesSpeechAndAdoptsAKeylessServerUsedOnlyByAgent() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let id = UUID()
        let server = ServerEndpoint(id: id, name: "Local", baseURL: "https://fixture.invalid/v1",
                                    keyAccount: AIRoutingStore.serverKeyAccount(for: id))
        let state = AIRoutingState(routes: [
            "agent": .init(account: .server(id), model: "local"),
            "dropFast": .init(account: .soniox, model: "stt-rt-v5"),
            "agentVoice": .init(account: .elevenLabs, model: "scribe_v2_realtime"),
            "voiceSearch": .init(account: .openAI, model: "whisper-1"),
            "meetings": .init(account: .elevenLabs, model: "scribe_v2_realtime")
        ], migratedRoutes: [:], servers: [server], migrationVersion: 5)
        f.defaults.set(try JSONEncoder().encode(state), forKey: AIRoutingStore.defaultsKey)
        f.routing.reloadFromDefaults()
        XCTAssertTrue(f.vm.agentModel.connected)
        XCTAssertEqual(f.settings.selectedOpenCodeModel, "local")
        XCTAssertEqual(f.routing.route(for: .dropFast)?.model, "stt-rt-v6")
        XCTAssertEqual(f.routing.route(for: .agentVoice)?.model, "scribe_v3_live")
        XCTAssertEqual(f.routing.route(for: .voiceSearch)?.model, "gpt-live-transcribe")
        XCTAssertEqual(f.routing.route(for: .meetings)?.model, "scribe_v3")
        let stored = f.defaults.data(forKey: AIRoutingStore.defaultsKey)
        f.routing.reloadFromDefaults()
        XCTAssertEqual(f.defaults.data(forKey: AIRoutingStore.defaultsKey), stored)
    }

    func testSyncNeverRewritesPartlyReadableSpeechRoutes() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let raw = Data(#"{"routes":{"dropFast":{"account":"soniox","model":"stt-rt-v5"},"future":{"account":"unknown-provider","model":"x"}},"migratedRoutes":{},"servers":[],"migrationVersion":4}"#.utf8)
        f.defaults.set(raw, forKey: AIRoutingStore.defaultsKey)
        f.routing.reloadFromDefaults()
        XCTAssertEqual(f.defaults.data(forKey: AIRoutingStore.defaultsKey), raw)
    }

    func testSyncedKeyInvalidatesItsOwnChecksWithoutChangingAssignments() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let statuses = KeyStatusStore(defaults: f.defaults)
        statuses.set(.rejected(.invalidKey), for: .openAI, at: Date())
        statuses.set(.valid, for: .soniox, at: Date())
        f.checks.recordRefusal(feature: .agent, model: f.route.model, at: Date())
        SettingsSyncLiveReload.invalidateProviderChecks([ProviderAccount.openAIKeychainAccount],
            routing: f.routing, checks: f.checks, statuses: statuses, catalogs: f.catalogs)
        XCTAssertNil(statuses.record(for: .openAI))
        XCTAssertNotNil(statuses.record(for: .soniox))
        XCTAssertNil(f.checks.refusedModel(for: .agent))
        XCTAssertEqual(f.routing.route(for: .agent), f.route)
        XCTAssertTrue(f.vm.agentModel.connected)
    }
}
