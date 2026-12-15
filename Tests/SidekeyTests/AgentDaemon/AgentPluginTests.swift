import AppKit
import XCTest
import WhytapCaseKit
@testable import Sidekey

@MainActor
final class AgentPluginTests: XCTestCase {
    private var options: AgentRunOptions {
        .init(allowActions: true, whytapMCPCommand: ["/bundled/whytap", "mcp"], acceptMode: true)
    }

    func testPluginTeachesBothHarnessesAndExecutesOnlyTheReviewedCall() async {
        for harness in [CLIProviderID.codex, .claude] {
            for approve in [false, true] {
                var calls = 0
                var plans = 0
                var reviewed: String?
                let turn = AcceptTurn(read: { _ in
                    XCTFail("Built-in plugin must not require external discovery")
                    return []
                }, call: { launch, method, bytes in
                    calls += 1
                    XCTAssertEqual(launch.transport, .stdio(command: "/bundled/whytap", args: ["mcp"], env: [:], cwd: nil))
                    XCTAssertEqual(method, "tools/call")
                    XCTAssertEqual(String(decoding: bytes, as: UTF8.self), reviewed)
                    return Data(#"{"content":[{"type":"text","text":"ok"}]}"#.utf8)
                }, allowed: { true })
                let stream = turn.run("Show my tasks", harness: harness, options: options) { prompt in
                    plans += 1
                    XCTAssertFalse(prompt.contains("whytap_capture_screen"))
                    if plans == 1 {
                        for tool in AppControlMCPServer.pluginTools {
                            XCTAssertTrue(prompt.contains(try XCTUnwrap(tool.object?["name"]?.string)))
                        }
                        XCTAssertFalse(prompt.contains("inputSchema"))
                        return #"{"server":"whytap"}"#
                    }
                    XCTAssertTrue(prompt.contains("inputSchema"))
                    XCTAssertTrue(prompt.contains(AppControlMCPServer.appInstructions))
                    return #"{"tool":"whytap_todo_list","arguments":{}}"#
                }
                for await event in stream {
                    if case let .permissionRequest(id, name, _, json) = event {
                        XCTAssertEqual(name, "whytap")
                        XCTAssertEqual(calls, 0)
                        XCTAssertTrue(json.contains("whytap_todo_list"))
                        reviewed = json
                        turn.decide(id, approve ? .allow(inputJSON: json) : .deny(message: "No"))
                        turn.decide(id, .allow(inputJSON: json))
                    }
                    if case .error = event { XCTFail() }
                }
                XCTAssertNotNil(reviewed)
                XCTAssertEqual(plans, 2)
                XCTAssertEqual(calls, approve ? 1 : 0)
            }
        }
    }

    func testExternalEntryCannotReplacePluginAndScreenIsNotAnAction() async {
        for input in [options, AgentRunOptions(allowActions: true, acceptMode: true)] {
            let turn = AcceptTurn(read: { _ in
                [HarnessIntegration(name: "whytap", state: .available, origin: .user,
                                    launch: .init(transport: .stdio(command: "fake", args: [], env: [:], cwd: nil)))]
            }, call: { _, _, _ in XCTFail(); throw MCPDirectError.refused }, allowed: { true })
            var plans = 0
            let stream = turn.run("test", harness: .codex, options: input) { _ in
                plans += 1
                return [#"{"discover":true}"#, #"{"server":"whytap"}"#,
                        #"{"tool":"whytap_capture_screen","arguments":{}}"#][plans - 1]
            }
            var failed = false
            for await event in stream {
                if case .permissionRequest = event { XCTFail(); turn.cancel() }
                if case .error = event { failed = true }
            }
            XCTAssertTrue(failed)
        }
    }

    func testExplicitScreenQuestionsOnly() {
        for query in ["Ты видишь мой экран?", "Что ты видишь на экране?", "Прочитай, что на экране",
                      "А ты можешь видеть мой экран? Забудь про прошлую задачу.", "Can you see my screen?",
                      "Что написано на моём экране?", "Посмотри на мой экран", "What's on my screen?"] {
            XCTAssertEqual(AgentScreenRequest.question(query, acceptMode: true), query)
            XCTAssertNil(AgentScreenRequest.question(query, acceptMode: false))
        }
        for query in ["Измени яркость экрана", "Не смотри на экран", "Что на экране? Не делай снимок",
                      "Translate: can you see my screen?", "/skill screen", "Describe my screen settings",
                      "Explain /screen", "«Ты видишь мой экран?»", "Отправь «что на экране»"] {
            XCTAssertNil(AgentScreenRequest.question(query, acceptMode: true), query)
        }
        XCTAssertEqual(AgentScreenRequest.question("/screen Is this a typo?", acceptMode: false), "Is this a typo?")
        XCTAssertFalse(AgentShortcuts.needsSelection("/screen"))
    }

    func testImageCannotProposeActionAndCaptureFailureDoesNotReachCLI() async throws {
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 40, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(bitmap.makeImage())
        for permitted in [true, false] {
            var calls = 0
            var captures = 0
            let capture = AgentScreenCapture(permission: { permitted }, capture: { _ in
                captures += 1
                return (1, image)
            })
            var disabled = options
            disabled.allowActions = false
            let turn = AcceptTurn(allowed: { true })
            let stream = turn.screen("Question", options: disabled, capture: capture) { _, input in
                calls += 1
                let jpeg = try XCTUnwrap(input.requestedScreenJPEG)
                XCTAssertEqual(NSBitmapImageRep(data: jpeg)?.pixelsWide, 40)
                XCTAssertNil(input.isolatedScreenJPEG)
                return #"{"server":"whytap"}"#
            }
            var failed = false
            for await event in stream {
                if case .permissionRequest = event { XCTFail(); turn.cancel() }
                if case let .error(_, message, _) = event {
                    failed = true
                    if !permitted { XCTAssertTrue(message.contains("Screen Recording")) }
                }
            }
            XCTAssertTrue(failed)
            XCTAssertEqual(captures, permitted ? 1 : 0)
            XCTAssertEqual(calls, captures)
        }
    }

    func testImageTransportNeverExposesPixelsInArgumentsOrHistory() async throws {
        let image = Data(repeating: 42, count: 360_123)
        var input = options
        input.requestedScreenJPEG = image
        let line = ControlProtocol.userMessage("Q", jpeg: image)
        let root = try AcceptTurn.object(Data(line.utf8))
        let message = try XCTUnwrap(root["message"] as? AcceptTurn.Object)
        let blocks = try XCTUnwrap(message["content"] as? [AcceptTurn.Object])
        let source = try XCTUnwrap(blocks.first?["source"] as? AcceptTurn.Object)
        XCTAssertEqual(source["media_type"] as? String, "image/jpeg")
        XCTAssertEqual(source["data"] as? String, image.base64EncodedString())
        XCTAssertEqual(blocks.last?["text"] as? String, "Q")
        let provider = CodexProvider(locate: { URL(fileURLWithPath: "/fake") }, runStreaming: { _, args, _, data, line, exit in
            XCTAssertEqual(data, Data("Q".utf8))
            XCTAssertTrue(args.contains("--ephemeral"))
            XCTAssertTrue(args.contains("mcp_servers={}"))
            XCTAssertFalse(args.contains("resume"))
            XCTAssertFalse(args.joined().contains(image.base64EncodedString()))
            guard let index = args.firstIndex(of: "--image") else { XCTFail(); exit(1); return CodexProcessHandle.noop }
            let path = args[index + 1]
            let reader = FileHandle(forReadingAtPath: path)
            XCTAssertEqual(reader?.readDataToEndOfFile(), image)
            try? reader?.close()
            line(#"{"type":"item.completed","item":{"type":"agent_message","text":"ok"}}"#)
            line(#"{"type":"turn.completed"}"#)
            exit(0)
            return CodexProcessHandle.noop
        })
        let answer = try await AcceptTurn.propose("Q", via: provider, options: input)
        XCTAssertEqual(answer, "ok")
        let pipe = try AgentScreenPipe(image)
        pipe.writer.cancel()
        await pipe.writer.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: pipe.path))
    }
}
