import XCTest
@testable import Sidekey

@MainActor
final class LivePromptCacheTests: XCTestCase {
    private typealias Object = [String: Any]
    private let conversation = UUID()
    private let instructions = "Stable instructions"
    private let refs = "Current object revision"
    private var sessionID: String { conversation.uuidString.lowercased() }

    /// Exercise the final serialized request, including the code path that
    /// adds tool_choice, provider pinning and the actual Live JPEG.
    private func requests(_ provider: OpenCodeModelProvider, _ modelID: String,
                          pin: String? = nil, visual: Bool = true) async throws -> [Object] {
        let display = LocalLiveDisplay(), mic = LiveFixtures()
        var options = AgentRunOptions(model: modelID, openCodeProvider: provider)
        options.openRouterProvider = pin
        display.route = options
        let live = mic.session(screen: display.screen())
        live.start()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        StubURLProtocol.reset()
        defer { live.stop(); session.invalidateAndCancel(); StubURLProtocol.reset() }
        for _ in 0..<300 where live.phase != .listening { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(live.phase, .listening)
        if visual { await display.start(live, first: try display.frame(0.2)) }
        live.beginTyping()
        live.endTyping("Current request")
        options.liveTurn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        let response: Object
        if provider == .openAI {
            response = ["status": "completed", "output": [["type": "message", "content": [["type": "output_text", "text": "Done"]]]]]
        } else if provider == .anthropic {
            response = ["stop_reason": "end_turn", "content": [["type": "text", "text": "Done"]]]
        } else {
            response = ["choices": [["message": ["role":"assistant", "content": "Done"], "finish_reason": "stop"]]]
        }
        let canned = try JSONSerialization.data(withJSONObject: response)
        StubURLProtocol.handler = { _ in (200, ["Content-Type": "application/json"], canned) }
        var model = NativeAgentModel(options: options, key: "unused", system: instructions,
            history: [.init(user: "Prior question", assistant: "Prior reply")], prompt: "Current request",
            http: .init(session: session), usageSink: { _ in }, diagnosticsSink: { _ in })
        model.promptCacheSession = conversation
        model.objectReferences = refs
        for step in 0..<2 {
            if step == 1, visual { await display.send(try display.frame(0.8)) }
            _ = try await model.next(tools: [LiveMacCommand.textUser.definition], structuredCompletion: true)
        }
        XCTAssertEqual(StubURLProtocol.capturedBodies.count, 2)
        let bodies = try StubURLProtocol.capturedBodies.map { bytes in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? Object)
            XCTAssertEqual(bytes, try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes]))
            return body
        }
        let items = provider == .openAI ? "input" : "messages"
        for body in bodies {
            let messages = try XCTUnwrap(body[items] as? [Object])
            let blocks = messages.flatMap { $0["content"] as? [Object] ?? [] }
            XCTAssertEqual(blocks.contains { ["image_url", "input_image", "image"].contains($0["type"] as? String ?? "") }, visual)
            for block in blocks where block["text"] as? String != instructions {
                XCTAssertNil(block["cache_control"])
                XCTAssertNil(block["prompt_cache_breakpoint"])
            }
        }
        return bodies
    }

    private func checkBlocks(_ blocks: [Object], explicit: Bool) {
        XCTAssertEqual(blocks.compactMap { $0["text"] as? String }, [instructions, refs])
        if explicit {
            XCTAssertEqual(blocks.first?["prompt_cache_breakpoint"] as? [String:String], ["mode":"explicit"])
        } else {
            XCTAssertEqual(blocks.first?["cache_control"] as? [String:String], ["type":"ephemeral"])
        }
        XCTAssertNil(blocks.last?["cache_control"])
        XCTAssertNil(blocks.last?["prompt_cache_breakpoint"])
    }

    func testOpenAIKeepsStoreOffAndAvoidsWritingChangingImagesOnSupportedModels() async throws {
        for body in try await requests(.openAI, "gpt-6.2-sol") {
            XCTAssertEqual(body["prompt_cache_key"] as? String, sessionID)
            XCTAssertNil(body["session_id"])
            XCTAssertEqual(body["store"] as? Bool, false)
            XCTAssertNil(body["instructions"])
            XCTAssertEqual(body["prompt_cache_options"] as? [String:String], ["mode":"explicit"])
            let first = try XCTUnwrap((body["input"] as? [Object])?.first)
            XCTAssertEqual(first["role"] as? String, "developer")
            checkBlocks(try XCTUnwrap(first["content"] as? [Object]), explicit: true)
        }
        for body in try await requests(.openAI, "gpt-5.5") {
            XCTAssertEqual(body["prompt_cache_key"] as? String, sessionID)
            XCTAssertEqual(body["instructions"] as? String, instructions + refs)
            XCTAssertNil(body["prompt_cache_options"])
            XCTAssertNil(body["prompt_cache_retention"])
            XCTAssertEqual(body["store"] as? Bool, false)
        }
        for body in try await requests(.openAI, "gpt-6.2-sol-2026-12-01", visual: false) {
            XCTAssertNil(body["prompt_cache_options"])
            XCTAssertNil(body["instructions"])
        }
    }

    func testAnthropicBreaksAfterStableInstructionsFromFirstLiveRequest() async throws {
        for body in try await requests(.anthropic, "claude-sonnet-5-5") {
            checkBlocks(try XCTUnwrap(body["system"] as? [Object]), explicit: false)
            XCTAssertNil(body["cache_control"])
            XCTAssertNil(body["session_id"])
            XCTAssertNil(body["prompt_cache_key"])
        }
    }

    func testOpenRouterKeepsPinnedEndpointAndOnlyUsesCompatibleMarkers() async throws {
        for model in ["anthropic/claude-sonnet-5.5", "qwen/qwen3-coder-plus", "openai/gpt-5.6-sol"] {
            for body in try await requests(.openRouter, model, pin: "fixture") {
                XCTAssertEqual(body["session_id"] as? String, sessionID)
                let route = try XCTUnwrap(body["provider"] as? Object)
                XCTAssertEqual(route["only"] as? [String], ["fixture"])
                XCTAssertEqual(route["allow_fallbacks"] as? Bool, false)
                XCTAssertEqual(route["require_parameters"] as? Bool, true)
                let first = try XCTUnwrap((body["messages"] as? [Object])?.first)
                let explicit = model.hasPrefix("openai/")
                checkBlocks(try XCTUnwrap(first["content"] as? [Object]), explicit: explicit)
                XCTAssertEqual(body["prompt_cache_options"] != nil, explicit)
            }
        }
        for body in try await requests(.openRouter, "vendor/unknown") {
            XCTAssertEqual(body["session_id"] as? String, sessionID)
            XCTAssertEqual((body["messages"] as? [Object])?.first?["content"] as? String, instructions + refs)
            XCTAssertNil(body["prompt_cache_options"])
            XCTAssertNil(body["cache_control"])
        }
    }

    func testReportedHitsAndWritesAreSeparateFromMissingUsage() {
        for key in ["prompt_tokens_details", "input_tokens_details"] {
            let counts = NativeAgentDiagnostics.Usage([key: ["cached_tokens": 64, "cache_write_tokens": 23]])
            XCTAssertEqual(counts?.cacheRead, 64)
            XCTAssertEqual(counts?.cacheWrite, 23)
        }
        let claude = NativeAgentDiagnostics.Usage(["cache_read_input_tokens": 31, "cache_creation_input_tokens": 0])
        XCTAssertEqual(claude?.cacheRead, 31)
        XCTAssertEqual(claude?.cacheWrite, 0)
        XCTAssertNil(NativeAgentDiagnostics.Usage(["input_tokens": 50])?.cacheWrite)
    }
}
