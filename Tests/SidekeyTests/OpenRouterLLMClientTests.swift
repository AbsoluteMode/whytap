import XCTest
@testable import Sidekey

final class OpenRouterLLMClientTests: XCTestCase {
    private var session: URLSession!
    private var client: OpenRouterLLMClient!

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        session = URLSession(configuration: config)
        client = OpenRouterLLMClient(
            baseURL: URL(string: "https://openrouter.ai/api/v1")!,
            session: session
        )
    }

    override func tearDown() {
        StubURLProtocol.reset()
        session.invalidateAndCancel()
        client = nil
        session = nil
        super.tearDown()
    }

    func testPartialAndEmbeddedFailuresNeverBecomeCompletedText() async throws {
        for endpoint in [OpenAICompatibleLLMEndpoint.openAI(apiKey: "example"), .openRouter(apiKey: "example"),
                         .custom(baseURL: URL(string: "https://fixture.invalid")!, apiKey: nil)] {
            for (body, reason) in [
                (#"{"choices":[{"message":{"content":"half"},"finish_reason":"length"}]}"#, ModelFailure.Kind.incomplete),
                (#"{"choices":[{"error":{"code":503},"message":{"content":"half"}}]}"#, .unavailable),
                (#"{"error":{"code":429,"type":"insufficient_quota"},"choices":[{"message":{"content":"half"}}]}"#, .billing)
            ] {
                StubURLProtocol.handler = { _ in (200, [:], Data(body.utf8)) }
                do {
                    _ = try await client.complete(endpoint: endpoint, model: "fixture",
                                                   messages: [.init(role: "user", content: "prompt")])
                    XCTFail("A fragment passed through")
                } catch let failure as ModelFailure {
                    XCTAssertEqual(failure.kind, reason)
                    XCTAssertEqual(failure.preview, reason == .incomplete ? "half" : nil)
                    XCTAssertFalse(failure.description.contains("half"))
                }
            }
        }
    }

    func testFreshTranslationClientsShareOnlyPublicCatalogMetadata() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.host, "fixture.invalid")
            if request.httpMethod == "GET" {
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return (200, [:], Data(#"{"data":[{"id":"vendor/test","reasoning":{"mandatory":true,"supported_efforts":["low","high"]}}]}"#.utf8))
            }
            return (200, [:], Data(#"{"choices":[{"message":{"content":"ok"}}]}"#.utf8))
        }
        for key in ["first", "second"] {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubURLProtocol.self]
            let client = TranslationService.makeClient(configuration: configuration)
            defer { client.session.invalidateAndCancel() }
            let endpoint = OpenAICompatibleLLMEndpoint(baseURL: URL(string: "https://fixture.invalid/v1")!,
                apiKey: key, requiresAPIKey: true, sendsOpenRouterHeaders: true)
            let service = TranslationService(route: .init(endpoint: endpoint, model: "vendor/test"), client: client)
            _ = try await service.translate("input", target: .language("en"))
        }
        XCTAssertEqual(StubURLProtocol.capturedRequests.compactMap(\.httpMethod), ["GET", "POST", "POST"])
        XCTAssertEqual(StubURLProtocol.capturedRequests.compactMap { $0.value(forHTTPHeaderField: "Authorization") },
                       ["Bearer first", "Bearer second"])
    }

    func testListModelsSendsBearerAndDecodesTextModels() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/models")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer or-key")
            let body = Data(#"""
            {
              "data": [
                {"id":"openai/gpt-4o-mini","name":"GPT-4o mini","architecture":{"output_modalities":["text"]}},
                {"id":"image/model","name":"Image","architecture":{"output_modalities":["image"]}}
              ]
            }
            """#.utf8)
            return (200, [:], body)
        }

        let models = try await client.listModels(apiKey: "or-key")

        XCTAssertEqual(models, [
            OpenRouterModelOption(id: "openai/gpt-4o-mini", name: "GPT-4o mini")
        ])
    }

    func testCompleteSendsChatCompletionRequestAndDecodesContent() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer or-key")
            XCTAssertEqual(request.value(forHTTPHeaderField: "HTTP-Referer"), BuildConfig.landingURL.absoluteString)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Title"), "Whytap")
            let body = try XCTUnwrap(StubURLProtocol.capturedBodies.last)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["model"] as? String, "openrouter/auto")
            XCTAssertNil(json["service_tier"])
            XCTAssertEqual(json["stream"] as? Bool, false)
            XCTAssertNil(json["reasoning"])
            XCTAssertNil(json["provider"])
            let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
            XCTAssertEqual(messages.first?["role"] as? String, "system")
            let response = Data(#"{"choices":[{"message":{"content":"clean text"}}]}"#.utf8)
            return (200, [:], response)
        }

        let result = try await client.complete(
            apiKey: "or-key",
            model: "openrouter/auto",
            messages: [OpenRouterChatMessage(role: "system", content: "prompt")]
        )

        XCTAssertEqual(result, "clean text")
    }

    func testDirectOpenAIUsesOnlyItsAuthAndOmitsUnsupportedSamplingOverrides() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer openai-key")
            XCTAssertNil(request.value(forHTTPHeaderField: "HTTP-Referer"))
            XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
            let body = try XCTUnwrap(StubURLProtocol.capturedBodies.last)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["model"] as? String, "selected-openai-model")
            XCTAssertNil(json["service_tier"])
            XCTAssertNil(json["temperature"])
            XCTAssertNil(json["reasoning"])
            XCTAssertNil(json["provider"])
            return (200, [:], Data(#"{"choices":[{"message":{"content":"direct text"}}]}"#.utf8))
        }
        let result = try await client.complete(endpoint: .openAI(apiKey: "openai-key"), model: "selected-openai-model",
                                               messages: [.init(role: "user", content: "example")])
        XCTAssertEqual(result, "direct text")
    }

    @MainActor
    func testPriorityAndReasoningStayIndependentAcrossFeaturesOnASharedModel() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let routing = AIRoutingStore(defaults: defaults)
        let box = InMemoryTokenStore.Box()
        let keys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) })
        try keys.save("fixture", account: ProviderAccount.openAIKeychainAccount)
        let selected = FeatureRoute(account: .openAI, model: "gpt-6.2-sol")
        let features = SharedModelKind.llm.features
        for feature in features { routing.setRoute(selected, for: feature) }
        routing.llmSettings.setEffort("medium", for: .meetingNotes, route: selected)
        var events: [AIUsageEvent] = []
        let client = OpenRouterLLMClient(session: session, usageSink: { events.append($0) })
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.host, "api.openai.com")
            return (200, [:], Data(#"{"service_tier":"default","choices":[{"message":{"content":"ok"}}]}"#.utf8))
        }

        for optedIn in features {
            routing.llmSettings.setEnabled(true, for: optedIn, route: selected)
            let restored = AIRoutingStore(defaults: defaults)
            for feature in features {
                let resolver = DirectLLMRouteResolver(feature: feature, routing: restored, keys: keys)
                let route = try await resolver.routeIfEnabled()
                _ = try await client.complete(route: XCTUnwrap(route), messages: [])
                let body = try XCTUnwrap(StubURLProtocol.capturedBodies.last)
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(json["model"] as? String, selected.model)
                XCTAssertEqual(json["reasoning_effort"] as? String, feature == .meetingNotes ? "medium" : nil,
                               feature.rawValue)
                if feature == optedIn {
                    XCTAssertEqual(json["service_tier"] as? String, "priority", feature.rawValue)
                } else {
                    XCTAssertNil(json["service_tier"], feature.rawValue)
                }
                XCTAssertEqual(events.last?.context.feature, feature)
            }
            routing.llmSettings.setEnabled(false, for: optedIn, route: selected)
        }
        for feature in features {
            routing.llmSettings.inherit(.tier, for: feature, route: selected)
        }
        routing.llmSettings.setEnabled(true, for: nil, route: selected)
        routing.llmSettings.setEffort("high", for: nil, route: selected)
        routing.llmSettings.setEnabled(false, for: .meetingNotes, route: selected)
        routing.llmSettings.setEffort(nil, for: .meetingNotes, route: selected)
        let restarted = AIRoutingStore(defaults: defaults)
        for feature in features {
            let resolver = DirectLLMRouteResolver(feature: feature, routing: restarted, keys: keys)
            let route = try await resolver.routeIfEnabled()
            _ = try await client.complete(route: XCTUnwrap(route), messages: [])
            let body = try XCTUnwrap(StubURLProtocol.capturedBodies.last)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["service_tier"] as? String, feature == .meetingNotes ? nil : "priority", feature.rawValue)
            XCTAssertEqual(json["reasoning_effort"] as? String, feature == .meetingNotes ? nil : "high", feature.rawValue)
        }
        XCTAssertEqual(StubURLProtocol.capturedBodies.count, features.count * (features.count + 1))
        XCTAssertEqual(events.count, StubURLProtocol.capturedBodies.count)
    }

    func testSmartKeepsPriorityWhenRetryingWithoutReasoningEffort() async throws {
        StubURLProtocol.handler = { _ in
            let body = try XCTUnwrap(StubURLProtocol.capturedBodies.last)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["service_tier"] as? String, "priority")
            if StubURLProtocol.capturedBodies.count == 1 {
                XCTAssertEqual(json["reasoning_effort"] as? String, "low")
                return (400, [:], Data())
            }
            XCTAssertNil(json["reasoning_effort"])
            return (200, [:], Data(#"{"choices":[{"message":{"content":"clean"}}]}"#.utf8))
        }
        let smart = OpenRouterLLMClient(session: session, profile: .smart, reasoningRefusals: SmartReasoningRefusals())
        _ = try await smart.complete(endpoint: .openAI(apiKey: "test", priority: true), model: "gpt-6.2-sol", messages: [])
        XCTAssertEqual(StubURLProtocol.capturedBodies.count, 2)
    }

    func testOpenRouterOnlyUsesPriorityWithAnAutomaticProvider() async throws {
        StubURLProtocol.handler = { _ in
            (200, [:], Data(#"{"choices":[{"message":{"content":"clean"}}]}"#.utf8))
        }
        for pin in [nil, "vendor/pinned"] {
            let endpoint = OpenAICompatibleLLMEndpoint.openRouter(apiKey: "test", provider: pin, priority: true)
            _ = try await client.complete(endpoint: endpoint, model: "vendor/model", messages: [])
            let body = try XCTUnwrap(StubURLProtocol.capturedBodies.last)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            if let pin {
                XCTAssertNil(json["service_tier"])
                let provider = try XCTUnwrap(json["provider"] as? [String: Any])
                XCTAssertEqual(provider["order"] as? [String], [pin])
                XCTAssertEqual(provider["allow_fallbacks"] as? Bool, false)
            } else {
                XCTAssertEqual(json["service_tier"] as? String, "priority")
                XCTAssertNil(json["provider"])
            }
        }
    }

    func testDirectAnthropicUsesMessagesAndSeparatesSystemInstructions() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "anthropic-key")
            XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "HTTP-Referer"))
            let body = try XCTUnwrap(StubURLProtocol.capturedBodies.last)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["model"] as? String, "selected-claude-model")
            XCTAssertNil(json["service_tier"])
            XCTAssertEqual(json["system"] as? String, "instruction")
            XCTAssertEqual(json["max_tokens"] as? Int, 8192)
            XCTAssertEqual(json["messages"] as? [[String: String]], [["role": "user", "content": "example"]])
            XCTAssertNil(json["provider"])
            return (200, [:], Data(#"{"content":[{"type":"thinking","thinking":"ignored"},{"type":"text","text":"direct answer"}],"stop_reason":"end_turn"}"#.utf8))
        }
        let result = try await client.complete(endpoint: .anthropic(apiKey: "anthropic-key"), model: "selected-claude-model",
                                               messages: [.init(role: "system", content: "instruction"), .init(role: "user", content: "example")])
        XCTAssertEqual(result, "direct answer")
    }

    func testDirectAnthropicRejectsEmptyAndTruncatedReplies() async throws {
        for (body, expected) in [
            (#"{"content":[],"stop_reason":"end_turn"}"#, OpenRouterLLMError.emptyContent),
            (#"{"content":[{"type":"text","text":"partial"}],"stop_reason":"max_tokens"}"#, .outputLimitReached),
        ] {
            StubURLProtocol.handler = { _ in (200, [:], Data(body.utf8)) }
            do {
                _ = try await client.complete(endpoint: .anthropic(apiKey: "key"), model: "selected",
                                                messages: [.init(role: "user", content: "example")])
                XCTFail("Expected incomplete output to fail")
            } catch let failure as ModelFailure {
                XCTAssertEqual(expected, .outputLimitReached)
                XCTAssertEqual(failure, ModelFailure(.incomplete, preview: "partial"))
                XCTAssertFalse(failure.description.contains("partial"))
            } catch { XCTAssertEqual(error as? OpenRouterLLMError, expected) }
        }
    }

    func testAnthropicInputOverflowDoesNotMarkTheModelUnsupported() async throws {
        StubURLProtocol.handler = { _ in
            (400, [:], Data(#"{"error":{"type":"invalid_request_error","message":"prompt is too long"}}"#.utf8))
        }
        do {
            _ = try await client.complete(endpoint: .anthropic(apiKey: "key"), model: "selected",
                                            messages: [.init(role: "user", content: "example")])
            XCTFail("Expected rejected input")
        } catch let error as OpenRouterLLMError {
            XCTAssertEqual(error, .inputRejected)
            XCTAssertFalse(error.isModelRefusal)
        }
    }

    func testCustomEndpointSendsChatCompletionWithoutOpenRouterHeadersOrKey() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "http://localhost:8000/v1/chat/completions")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "HTTP-Referer"))
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Title"))
            let body = try XCTUnwrap(StubURLProtocol.capturedBodies.last)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["model"] as? String, "llama/local")
            XCTAssertNil(json["service_tier"])
            let response = Data(#"{"choices":[{"message":{"content":"local clean text"}}]}"#.utf8)
            return (200, [:], response)
        }

        let endpoint = OpenAICompatibleLLMEndpoint.custom(
            baseURL: URL(string: "http://localhost:8000/v1")!,
            apiKey: nil
        )

        let result = try await client.complete(
            endpoint: endpoint,
            model: "llama/local",
            messages: [OpenRouterChatMessage(role: "system", content: "prompt")]
        )

        XCTAssertEqual(result, "local clean text")
    }
    func testDictationDiscoversLowestSupportedEffortAndCachesCatalog() async throws {
        var catalogCalls = 0
        var completionCalls = 0
        StubURLProtocol.handler = { request in
            if request.url?.lastPathComponent == "models" {
                catalogCalls += 1
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return (200, [:], Data(#"{"data":[{"id":"google/gemini-3.8-flash","reasoning":{"mandatory":true,"supported_efforts":["high","medium","low"]}}]}"#.utf8))
            }
            completionCalls += 1
            let json = try JSONSerialization.jsonObject(with: XCTUnwrap(StubURLProtocol.capturedBodies.last)) as! [String: Any]
            let reasoning = try XCTUnwrap(json["reasoning"] as? [String: Any])
            XCTAssertEqual(reasoning["effort"] as? String, "low")
            XCTAssertNil(reasoning["enabled"])
            XCTAssertEqual(json["model"] as? String, "google/gemini-3.8-flash")
            let provider = try XCTUnwrap(json["provider"] as? [String: String])
            XCTAssertEqual(provider, ["sort": "throughput"])
            return (200, [:], Data(#"{"id":"gen-test","usage":{"completion_tokens":25,"completion_tokens_details":{"reasoning_tokens":10}},"choices":[{"message":{"content":"clean"}}]}"#.utf8))
        }
        let dictation = OpenRouterLLMClient(session: session, profile: .dictation)
        for _ in 0..<2 {
            let value = try await dictation.complete(apiKey: "test", model: "google/gemini-3.8-flash", messages: [])
            XCTAssertEqual(value, "clean")
        }
        XCTAssertEqual(catalogCalls, 1)
        XCTAssertEqual(completionCalls, 2)
    }

    func testDictationCustomEndpointNeverDiscoversOrSendsReasoning() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.lastPathComponent, "completions")
            let json = try JSONSerialization.jsonObject(with: XCTUnwrap(StubURLProtocol.capturedBodies.last)) as! [String: Any]
            XCTAssertNil(json["reasoning"])
            XCTAssertNil(json["provider"])
            return (200, [:], Data(#"{"choices":[{"message":{"content":"clean"}}]}"#.utf8))
        }
        let dictation = OpenRouterLLMClient(session: session, profile: .dictation)
        _ = try await dictation.complete(endpoint: .custom(baseURL: URL(string: "http://localhost/v1")!, apiKey: nil), model: "local", messages: [])
    }

    func testUnavailableCatalogDoesNotLoseDictationOrInventUnsupportedEffort() async throws {
        StubURLProtocol.handler = { request in
            if request.url?.lastPathComponent == "models" { return (503, [:], Data()) }
            let json = try JSONSerialization.jsonObject(with: XCTUnwrap(StubURLProtocol.capturedBodies.last)) as! [String: Any]
            XCTAssertNil(json["reasoning"])
            XCTAssertEqual(json["provider"] as? [String: String], ["sort": "throughput"])
            return (200, [:], Data(#"{"choices":[{"message":{"content":"clean"}}]}"#.utf8))
        }
        let dictation = OpenRouterLLMClient(session: session, profile: .dictation)
        let value = try await dictation.complete(apiKey: "test", model: "unknown", messages: [])
        XCTAssertEqual(value, "clean")
    }

    func testReasoningPolicyDistinguishesMandatoryOptionalAndUnknownModels() {
        XCTAssertEqual(OpenRouterReasoningCapabilities(mandatory: true, supportedEfforts: ["high", "minimal", "low"]).dictationSetting?.effort, "minimal")
        XCTAssertEqual(OpenRouterReasoningCapabilities(mandatory: false, supportedEfforts: ["high", "low"]).dictationSetting?.enabled, false)
        XCTAssertNil(OpenRouterReasoningCapabilities(mandatory: nil, supportedEfforts: nil).dictationSetting)
        XCTAssertNil(OpenRouterReasoningCapabilities(mandatory: true, supportedEfforts: ["none"]).dictationSetting)
    }

    func testNotConfiguredPointsToAPIAndModels() {
        XCTAssertEqual(OpenRouterLLMError.notConfigured.description, "No LLM is chosen in Settings > Keys & models.")
    }
}

extension OpenRouterLLMClientTests {
    func testStrictReplyIsLimitedToTheCustomEditRepairAndStillValidatesQuotes() async throws {
        let server = ProviderAccount.server(UUID())
        let custom = OpenAICompatibleLLMEndpoint.custom(baseURL: URL(string: "https://fixture.invalid/v1")!, apiKey: nil)
        let object = #"{"addition":"","edits":[["15:00","18:00"]],"action":"edit"}"#
        let response = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": object]]]])
        StubURLProtocol.handler = { _ in (200, [:], response) }
        let client = OpenRouterLLMClient(session: session, usageSink: { _ in })
        func send(_ endpoint: OpenAICompatibleLLMEndpoint, _ feature: AIFeature,
                  _ account: ProviderAccount, repair: Bool) async throws -> String {
            let route = DirectLLMRoute(endpoint: endpoint, model: "test",
                                       usageContext: .init(feature: feature, account: account, model: "test"))
            return try await DropEditRepair.$active.withValue(repair) {
                try await client.complete(route: route, messages: [])
            }
        }
        let normal = try await send(custom, .dropEdit, server, repair: false)
        let smart = try await send(custom, .dropSmartCleanup, server, repair: true)
        let router = try await send(.openRouter(apiKey: "test"), .dropEdit, .openRouter, repair: true)
        let direct = try await send(.openAI(apiKey: "test"), .dropEdit, .openAI, repair: true)
        XCTAssertEqual([normal, smart, router, direct], Array(repeating: object, count: 4))
        for body in StubURLProtocol.capturedBodies {
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertNil(json["response_format"])
        }

        let reply = try await send(custom, .dropEdit, server, repair: true)
        let body = try XCTUnwrap(StubURLProtocol.capturedBodies.last)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let format = try XCTUnwrap(json["response_format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        let contract = try XCTUnwrap(format["json_schema"] as? [String: Any])
        XCTAssertEqual(contract["strict"] as? Bool, true)
        let schema = try XCTUnwrap(contract["schema"] as? [String: Any])
        XCTAssertEqual(schema["required"] as? [String], ["action", "edits", "addition"])
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        let fields = try XCTUnwrap(schema["properties"] as? [String: [String: Any]])
        XCTAssertEqual(fields["action"]?["enum"] as? [String], ["edit", "append", "both", "none", "wait"])
        let pairs = try XCTUnwrap(fields["edits"]?["items"] as? [String: Any])
        XCTAssertEqual(pairs["minItems"] as? Int, 2)
        XCTAssertEqual(pairs["maxItems"] as? Int, 2)
        let request = DropEditRequest(previous: "Meet at 15:00", speech: "At six instead", mode: .fast,
                                      outputLanguage: nil, formatting: .plain, live: true, recordingEnded: true)
        let edit = try await request.decode(reply, fillerTerms: [])
        XCTAssertEqual(edit.text, "Meet at 18:00")
        do {
            _ = try await request.decode(reply.replacingOccurrences(of: "15:00", with: "12:00"), fillerTerms: [])
            XCTFail("The schema must not bypass the exact quote check")
        } catch DropEditRequest.Failure.invalid(.missingAnchor) {}
    }

    func testEditRepairOnlyConvertsCompleteObjectsWithUniqueFields() throws {
        let endpoint = OpenAICompatibleLLMEndpoint.custom(baseURL: URL(string: "https://fixture.invalid/v1")!, apiKey: nil)
        let context = AIUsageContext(feature: .dropEdit, account: .server(UUID()), model: "test")
        let format = try XCTUnwrap(DropEditRepair.$active.withValue(true) {
            AIUsageTaskScope.$context.withValue(context) { DropEditResponseFormat(endpoint: endpoint) }
        })
        let quoted = #"{"action":"append","edits":[],"addition":"Say \"action\": yes: \\"}"#
        let tuple = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(format.tuple(from: quoted).utf8)) as? [Any])
        XCTAssertEqual(tuple[2] as? String, "Say \"action\": yes: \\")
        for raw in [
            #"["append",[],"hi"]"#,
            #"{"action":"edit","action":"append","edits":[],"addition":"hi"}"#,
            #"{"action":"edit","edits":[],"ed\u0069ts":[["yes","no"]],"addition":""}"#,
            #"{"action":"edit","edits":[],"addition":"","other":"extra"}"#,
            #"{"action":"edit","edits":[["only one"]],"addition":""}"#,
            #"{"action":"edit","edits":["rewrite","text"],"addition":""}"#,
            #"{"action":"edit","edits":[],"addition":"" "#,
        ] {
            XCTAssertEqual(format.tuple(from: raw), raw)
        }
    }

    func testUnsupportedEditSchemaDoesNotTriggerAnotherSend() async throws {
        let endpoint = OpenAICompatibleLLMEndpoint.custom(baseURL: URL(string: "https://fixture.invalid/v1")!, apiKey: nil)
        let route = DirectLLMRoute(endpoint: endpoint, model: "test",
                                   usageContext: .init(feature: .dropEdit, account: .server(UUID()), model: "test"))
        StubURLProtocol.handler = { _ in (400, [:], Data()) }
        do {
            _ = try await DropEditRepair.$active.withValue(true) {
                try await client.complete(route: route, messages: [])
            }
            XCTFail("Expected the server's refusal")
        } catch OpenRouterLLMError.unexpectedStatus(400, _) {}
        XCTAssertEqual(StubURLProtocol.capturedRequests.count, 1)
    }
}
