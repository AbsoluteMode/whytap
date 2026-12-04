import XCTest
@testable import Sidekey

/// The feature registry and the account identity types behind Keys & models.
/// Feature raw values and account storage IDs are persisted (route keys and
/// values in `AIRoutingStore`), so these tests pin the exact strings.
final class AIFeatureTests: XCTestCase {

    private let serverID = UUID(uuidString: "5B2F3C1E-9A4D-4E7B-8C21-0D6F7A8B9C10")!
    private let serverStorageID = "server:5b2f3c1e-9a4d-4e7b-8c21-0d6f7a8b9c10"

    // MARK: - Registry

    func test_features_follow_the_spec_table() {
        XCTAssertEqual(AIFeature.activeCases, [.dropFast, .dropSmart, .dropSmartCleanup, .meetings, .meetingNotes, .agentVoice, .voiceSearch, .translation])
        XCTAssertEqual(AIFeature.activeCases.map(\.title), ["Drop Fast", "Drop Smart", "Drop Smart cleanup", "Meetings", "Meeting notes", "Agent voice", "Voice search", "Translation"])
        XCTAssertEqual(AIFeature.activeCases.map(\.mode.label), ["real-time", "real-time", "LLM", "recorded", "LLM", "real-time", "real-time", "LLM"])
        // Subtitles run only on Audio translate: no route of their own.
        XCTAssertFalse(AIFeature.subtitlesAudio.isActive)
        XCTAssertFalse(AIFeature.subtitlesTranslation.isActive)
        // The Agent answers through the user's Claude Code or Codex: its text
        // route is kept for a rollback build but no longer used or offered.
        XCTAssertFalse(AIFeature.agent.isActive)
        XCTAssertNil(AIFeature.agent.modelUse(on: .openRouter))
        XCTAssertEqual(AIFeature.drop(.fast), .dropFast)
        XCTAssertEqual(AIFeature.drop(.smart), .dropSmart)
    }

    func test_feature_raw_values_are_the_persisted_route_keys() {
        XCTAssertEqual(
            AIFeature.allCases.map(\.rawValue),
            ["dropFast", "dropSmart", "dropSmartCleanup", "dropSmartDecision", "meetings", "meetingNotes", "agent", "agentVoice", "meetingAssistant", "meetingAssistantAudio", "voiceSearch", "translation", "subtitlesAudio", "subtitlesTranslation"]
        )
    }

    func test_provider_kinds_carry_their_ui_names() {
        XCTAssertEqual(AIProviderKind.allCases, [.soniox, .deepgram, .elevenLabs, .openRouter, .openAI, .anthropic, .google, .openAICompatible, .onDevice])
        XCTAssertEqual(
            AIProviderKind.allCases.map(\.displayName),
            ["Soniox", "Deepgram", "ElevenLabs", "OpenRouter", "OpenAI", "Anthropic", "Gemini", "OpenAI-compatible server", "On this Mac"]
        )
    }

    // MARK: - Feature x provider table

    /// One row of the spec table: the features that share it and what each
    /// provider column holds (`nil` — the provider cannot serve the feature).
    private struct TableRow {
        let features: [AIFeature]
        let soniox, deepgram, elevenLabs, openRouter, anthropic, openAICompatible: ModelUse?

        func use(on kind: AIProviderKind) -> ModelUse? {
            switch kind {
            case .soniox: return soniox
            case .deepgram: return deepgram
            case .elevenLabs: return elevenLabs
            case .openRouter: return openRouter
            // OpenAI: the text cells of OpenRouter, plus live speech on the
            // shared key; no meetings model.
            // WHY: .project-docs/decisions/2026-11-22-openai-speech-provider.md
            case .openAI:
                let live: Set<AIFeature> = [.dropFast, .dropSmart, .agentVoice, .voiceSearch]
                return features.allSatisfy(live.contains) ? .realtimeSTT : openRouter
            case .anthropic: return anthropic
            // Key only (Voice translation): no feature, every row.
            // WHY: .project-docs/decisions/2026-12-01-gemini-provider-key.md
            case .google: return nil
            case .openAICompatible: return openAICompatible
            // Every speech feature, meetings and subtitles included; no text.
            case .onDevice:
                let speech: Set<AIFeature> = [.dropFast, .dropSmart, .agentVoice, .voiceSearch, .meetings]
                return features.allSatisfy(speech.contains) ? .realtimeSTT : nil
            }
        }
    }

    func test_model_use_matches_the_provider_table() {
        let rows = [
            TableRow(
                features: [.dropFast, .dropSmart, .agentVoice, .voiceSearch],
                soniox: .realtimeSTT, deepgram: .realtimeSTT, elevenLabs: .realtimeSTT,
                openRouter: nil, anthropic: nil, openAICompatible: .realtimeSTT
            ),
            TableRow(
                features: [.meetings],
                soniox: .asyncSTT, deepgram: .asyncSTT, elevenLabs: .asyncSTT,
                openRouter: nil, anthropic: nil, openAICompatible: .realtimeSTT
            ),
            TableRow(
                features: [.dropSmartCleanup, .meetingNotes, .translation],
                soniox: nil, deepgram: nil, elevenLabs: nil,
                openRouter: .chat, anthropic: .chat, openAICompatible: .chat
            ),
        ]
        // Every feature sits in exactly one row, so the loop below visits all
        // 8 active features x 8 providers = 64 cells.
        XCTAssertEqual(
            rows.flatMap(\.features).map(\.rawValue).sorted(),
            AIFeature.activeCases.map(\.rawValue).sorted()
        )

        var visited = 0
        for row in rows {
            for feature in row.features {
                for kind in AIProviderKind.allCases {
                    XCTAssertEqual(
                        feature.modelUse(on: kind), row.use(on: kind),
                        "\(feature.rawValue) on \(kind.rawValue)"
                    )
                    visited += 1
                }
            }
        }
        // 8 table features x 9 provider kinds (Gemini included).
        XCTAssertEqual(visited, 72)
    }

    func test_direct_llm_providers_serve_text_modes_and_openai_also_live_speech() {
        for kind in [AIProviderKind.openAI, .anthropic] {
            for feature in AIFeature.activeCases {
                let expected: ModelUse? = feature.mode == .llm ? .chat
                    : (feature.mode == .llmWithTools ? .chatWithTools
                       : (kind == .openAI && feature.mode == .decision ? .decision
                          : (kind == .openAI && feature.mode == .realtime ? .realtimeSTT : nil)))
                XCTAssertEqual(feature.modelUse(on: kind), expected, feature.rawValue)
            }
        }
    }

    // MARK: - ProviderAccount

    func test_account_maps_to_its_provider_kind_and_storage_id() {
        let expected: [(account: ProviderAccount, kind: AIProviderKind, storageID: String)] = [
            (.soniox, .soniox, "soniox"),
            (.deepgram, .deepgram, "deepgram"),
            (.elevenLabs, .elevenLabs, "elevenLabs"),
            (.openRouter, .openRouter, "openRouter"),
            (.openAI, .openAI, "openAI"),
            (.anthropic, .anthropic, "anthropic"),
            (.server(serverID), .openAICompatible, serverStorageID),
        ]
        for entry in expected {
            XCTAssertEqual(entry.account.kind, entry.kind)
            XCTAssertEqual(entry.account.storageID, entry.storageID)
            XCTAssertEqual(ProviderAccount(storageID: entry.storageID), entry.account)
        }
    }

    func test_unknown_storage_ids_do_not_parse() {
        let unknown = [
            "", " ", "Soniox", "DEEPGRAM", "elevenlabs", "openrouter", "openAICompatible",
            "server", "server:", "servers:5b2f3c1e-9a4d-4e7b-8c21-0d6f7a8b9c10",
            "server:not-a-uuid", "server:5b2f3c1e9a4d4e7b8c210d6f7a8b9c10",
            " \(serverStorageID)", "\(serverStorageID) ",
            // One account, one spelling: the storage ID uses a lower-case UUID.
            "server:5B2F3C1E-9A4D-4E7B-8C21-0D6F7A8B9C10",
        ]
        for raw in unknown {
            XCTAssertNil(ProviderAccount(storageID: raw), "\"\(raw)\" must not parse")
        }
    }

    func test_account_encodes_as_one_storage_id_string() throws {
        let data = try JSONEncoder().encode([ProviderAccount.soniox, .openRouter, .server(serverID)])
        XCTAssertEqual(
            String(decoding: data, as: UTF8.self),
            #"["soniox","openRouter","\#(serverStorageID)"]"#
        )
    }

    func test_account_decodes_from_a_storage_id_string() throws {
        let json = #"["deepgram","\#(serverStorageID)"]"#
        let accounts = try JSONDecoder().decode([ProviderAccount].self, from: Data(json.utf8))
        XCTAssertEqual(accounts, [.deepgram, .server(serverID)])
    }

    func test_decoding_an_unknown_account_is_a_decoding_error() {
        for json in [#"["whisper"]"#, #"["server:not-a-uuid"]"#, #"[7]"#, #"[{"soniox":{}}]"#] {
            XCTAssertThrowsError(
                try JSONDecoder().decode([ProviderAccount].self, from: Data(json.utf8)), json
            ) { error in
                XCTAssertTrue(error is DecodingError, "\(json) threw \(error)")
            }
        }
    }

    // MARK: - ServerEndpoint

    func test_server_endpoint_round_trips_through_json() throws {
        let server = ServerEndpoint(
            id: serverID, name: "Home GPU", baseURL: "http://gpu.local:8000/v1",
            keyAccount: "byok.selfHosted.api_key"
        )
        let decoded = try JSONDecoder().decode(ServerEndpoint.self, from: JSONEncoder().encode(server))
        XCTAssertEqual(decoded, server)
        XCTAssertEqual(decoded.id, serverID)
    }
}
