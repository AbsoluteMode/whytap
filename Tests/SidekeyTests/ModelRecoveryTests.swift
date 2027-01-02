import XCTest
import SwiftUI
@testable import Sidekey

@MainActor
final class ModelRecoveryTests: XCTestCase {
    func testStatusAndStructuredReasonAcrossProviders() {
        for (code, kind) in [(401, ModelFailure.Kind.key), (402, .billing), (403, .access),
                             (404, .model), (429, .rate), (503, .unavailable)] {
            let llm = OpenRouterLLMError.unexpectedStatus(code, "private words")
            let audio = ProviderBatchTranscriptionError.httpStatus(code)
            XCTAssertEqual(ModelFailure(error: llm).kind, kind)
            XCTAssertEqual(ModelFailure(error: audio).kind, kind)
            XCTAssertFalse(ModelFailure(error: llm).description.contains("private"))
        }
        XCTAssertEqual(ModelFailure.http(401, object: ["detail": ["status": "quota_exceeded"]]).kind, .billing)
        XCTAssertEqual(ModelFailure.http(401, object: ["detail": ["status": "missing_permissions"]]).kind, .access)
        let quota = ModelFailure.http(429, object: ["error": ["code": "insufficient_quota"]], retryAfter: "8")
        XCTAssertEqual(quota.kind, .billing)
        XCTAssertNil(quota.retryAt)
        let busy = ModelFailure.http(429, retryAfter: "8", now: .init(timeIntervalSince1970: 1000))
        XCTAssertEqual(busy.retryAt?.timeIntervalSince1970, 1008)
        XCTAssertNil(ModelFailure.http(429, retryAfter: "-2").retryAt)
        XCTAssertEqual(ModelFailure(error: URLError(.notConnectedToInternet)).kind, .offline)
        XCTAssertEqual(ModelFailure(error: OnDeviceSpeechError.modelLoadFailed).kind, .local)
    }

    func testAudioAdvancesOnceThenRetriesOnlySmartAndKeepsOutput() async {
        let item = ModelRecovery(.dropSmart, failure: ModelFailure(.offline))
        let audio = Data([1, 2, 3, 4])
        item.audio = audio
        var speech = 0, smart = 0
        item.operation = { job in
            try await job.resumeText(recognize: { data in
                speech += 1
                XCTAssertEqual(data, audio)
                if speech == 1 { throw URLError(.timedOut) }
                return "spoken words"
            }, cleanup: { raw in
                smart += 1
                XCTAssertEqual(raw, "spoken words")
                if smart == 1 { throw ModelFailure(.incomplete, preview: "spoken") }
                return "Spoken words."
            })
        }
        _ = await item.retry()
        XCTAssertEqual(item.audio, audio)
        XCTAssertNil(item.original)
        _ = await item.retry()
        XCTAssertNil(item.audio)
        XCTAssertEqual(item.original, "spoken words")
        XCTAssertEqual(item.failure.preview, "spoken")
        _ = await item.retry()
        _ = await item.retry()
        XCTAssertEqual(item.result, "Spoken words.")
        XCTAssertEqual(speech, 2)
        XCTAssertEqual(smart, 2)
    }

    func testCloseNewTakeAndRetryKeepBothInputs() async {
        let center = ModelRecoveryCenter()
        let a = ModelRecovery(.dropSmartCleanup, failure: .init(.billing), original: "one")
        let b = ModelRecovery(.dropFast, failure: .init(.offline))
        b.audio = Data([1,2])
        center.offer(a)
        center.collapsed = true
        center.pause(true)
        center.offer(b)
        center.pause(false)
        XCTAssertEqual(center.visible?.audio, Data([1,2]))
        center.next()
        XCTAssertEqual(center.selectedIndex, 1)
        XCTAssertEqual(center.visible?.original, "one")
        center.remove(a, discard: true)
        XCTAssertTrue(center.visible === b)
    }

    func testNoReplayDuringRateLimitDuplicateClickOrUnconfirmedSend() async {
        var count = 0
        let job = ModelRecovery(.agent, failure: ModelFailure(.unconfirmed)) { _ in count += 1; return "oops" }
        _ = await job.retry()
        XCTAssertEqual(count, 0)
        let gate = Date()
        job.failure = ModelFailure(.rate, retryAt: gate)
        _ = await job.retry(now: gate.addingTimeInterval(-1))
        XCTAssertEqual(count, 0)
        job.operation = { item in
            count += 1
            _ = await item.retry(now: gate)
            return "done"
        }
        _ = await job.retry(now: gate)
        XCTAssertEqual(count, 1)
    }

    func testTranslationPreservesResultAndBlocksKeyboardRetryUntilDeadline() async {
        var calls = 0
        let model = TextTranslationModel(makeService: {
            calls += 1
            if calls > 1 { throw ModelFailure.http(429, retryAfter: "60") }
            return FixtureTranslator()
        })
        model.input = "hello"
        await model.translate()?.value
        let translated = model.result
        XCTAssertFalse(translated.isEmpty)
        await model.translate()?.value
        XCTAssertEqual(model.input, "hello")
        XCTAssertEqual(model.result, translated)
        XCTAssertEqual(model.issue?.failure?.kind, .rate)
        XCTAssertNil(model.translate())
        XCTAssertEqual(calls, 2)
    }

    func testAgentRetryKeepsToolOutputAndOnlyRepeatsTheFailedRequest() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.reset() }
        StubURLProtocol.reset()
        var calls = 0
        StubURLProtocol.handler = { _ in
            calls += 1
            if calls == 1 { return (503, [:], Data()) }
            return (200, [:], Data(#"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"done"}}]}"#.utf8))
        }
        var model = NativeAgentModel(options: .init(model: "fixture/agent"), key: "stub",
            system: "system", history: [], prompt: "request", http: .init(session: session), usageSink: { _ in })
        model.messages.append(["role": "tool", "tool_call_id": "fixture", "content": "saved evidence"])
        var decisions = 0
        let result = try await model.nextRecovering(tools: [], structuredCompletion: false, allowed: true,
            confirm: { item in
                XCTAssertEqual(item.failure.kind, .unavailable)
                decisions += 1
                return decisions == 1
            }, readKey: { "stub" })
        XCTAssertEqual(result.0, "done")
        XCTAssertEqual(decisions, 1)
        XCTAssertEqual(calls, 2)
        let bodies = try StubURLProtocol.capturedBodies.map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? NSDictionary)
        }
        XCTAssertEqual(bodies.count, 2)
        XCTAssertEqual(bodies.first, bodies.last)
        XCTAssertTrue(bodies.last?.description.contains("saved evidence") == true)
    }

    func testCancellingPendingAgentStepCannotRestartIt() async {
        let center = ModelRecoveryCenter()
        let item = ModelRecovery(.agent, failure: .init(.unavailable))
        let task = Task { await center.waitForRetry(item) }
        for _ in 0..<100 where center.items.isEmpty { await Task.yield() }
        XCTAssertTrue(center.visible === item)
        task.cancel()
        let requested = await task.value
        XCTAssertFalse(requested)
        XCTAssertTrue(center.items.isEmpty)
    }

    func testModelRetryNeverMovesToBillingPageOrAnotherEditor() {
        typealias Target = AutoPasteEngine.RememberedTarget
        var matches = true
        let original = Target(pid: 10, name: "Editor", returnedField: .init { matches })
        XCTAssertEqual(DropPasteRetry.verifiedRecipient(original: original, current: original), original)
        XCTAssertNil(DropPasteRetry.verifiedRecipient(original: original, current: Target(pid: 11, name: "Billing")))
        XCTAssertNil(DropPasteRetry.verifiedRecipient(original: original, current: nil))
        matches = false
        XCTAssertNil(DropPasteRetry.verifiedRecipient(original: original, current: original))
        XCTAssertNil(DropPasteRetry.verifiedRecipient(original: Target(pid: 10, name: "Editor"), current: original))
    }

    func testOpeningSettingsCannotSilentlyMoveTextToAnotherAccount() throws {
        let suite = "ModelRecovery-\(UUID())"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let routing = AIRoutingStore(defaults: prefs)
        routing.setRoute(.init(account: .openAI, model: "first"), for: .dropSmartCleanup)
        let before = RecoveryDestination(.dropSmartCleanup, routing: routing)
        routing.setRoute(.init(account: .openRouter, model: "other"), for: .dropSmartCleanup)
        let after = RecoveryDestination(.dropSmartCleanup, routing: routing)
        let item = ModelRecovery(.dropSmartCleanup, failure: .init(.billing), original: "kept")
        item.setupOpened = true
        XCTAssertThrowsError(try item.checkCleanup(before, current: after))
        XCTAssertEqual(item.action, "Use model")
        XCTAssertNoThrow(try item.checkCleanup(before, current: after))
        XCTAssertThrowsError(try item.checkCleanup(before, current: before))
    }

    func testDetachedAudioKeepsTheOriginalRoute() {
        let take = DropTake()
        let speech = FeatureRoute(account: .elevenLabs, model: "speech")
        take.begin(mode: .smart, route: speech)
        let kept = take.detachedRecording()
        take.begin(mode: .fast, route: .init(account: .openAI, model: "other"))
        XCTAssertEqual(kept.route, speech)
        XCTAssertEqual(kept.feature, .dropSmart)
        XCTAssertEqual(kept.outputMode, .smart)
    }

    func testNativeRecoveryFacesWithoutShowingAWindow() throws {
        let center = ModelRecoveryCenter()
        let item = ModelRecovery(.dropSmartCleanup, failure: .init(.billing), original: "The original sentence.", account: .openAI)
        item.operation = { _ in nil }
        center.offer(item)
        let host = RecoveryHostingView(rootView: RecoveryStack(center: center))
        XCTAssertTrue(host.acceptsFirstMouse(for: nil))
        let panel = NSPanel(contentRect: NSRect(x: -20000, y: -20000, width: 360, height: 320),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        var heights: [String: CGFloat] = [:]
        for name in ["billing", "truncated", "review", "offline", "collapsed", "rate", "local", "lumi", "mail", "paste"] {
            if name == "truncated" { item.failure = .init(.incomplete, preview: "The orig…") }
            if name == "review" { item.reviewing = true }
            if name == "offline" {
                item.failure = .init(.offline); item.reviewing = false
                item.original = nil; item.audio = Data([1,2])
            }
            if name == "collapsed" { center.collapsed = true }
            if name == "rate" {
                center.collapsed = false
                item.audio = nil
                item.original = "Change Friday to Monday."
                item.feature = .dropEdit
                item.caption = "The last confirmed edit stays in place."
                item.failure = .init(.rate, retryAt: Date().addingTimeInterval(18))
            }
            if name == "local" {
                item.original = nil
                item.feature = .dropFast
                item.account = .thisMac
                item.audio = Data([1, 2])
                item.caption = nil
                item.failure = .init(.local)
            }
            if name == "lumi" {
                item.original = "Какие встречи у меня завтра?"
                item.audio = nil
                item.feature = .agent
                item.account = .openAI
                item.lumi = true
                item.russian = true
                item.caption = "Вопрос сохранён. Можно повторить только запрос к модели."
                item.failure = .init(.billing)
            }
            if name == "mail" { center.checkSentMail() }
            if name == "paste" {
                let paste = ModelRecovery(.dropFast, failure: .init(.insertion), original: "done")
                paste.caption = "Focus the destination field and retry the paste, or copy the text."
                paste.action = "Retry paste"
                paste.operation = { _ in nil }
                center.offer(paste)
            }
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.015))
                panel.setContentSize(host.intrinsicContentSize)
            }
            XCTAssertGreaterThan(host.bounds.width, 100)
            XCTAssertLessThan(host.bounds.width, 400)
            XCTAssertGreaterThan(host.bounds.height, 20)
            XCTAssertLessThan(host.bounds.height, 450)
            heights[name] = host.bounds.height
            XCTAssertFalse(panel.isVisible)
            if let path = ProcessInfo.processInfo.environment["WHYTAP_RECOVERY_RENDER_DIR"] {
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
            }
        }
        XCTAssertGreaterThan(try XCTUnwrap(heights["review"]), try XCTUnwrap(heights["billing"]))
        XCTAssertLessThan(try XCTUnwrap(heights["collapsed"]), try XCTUnwrap(heights["billing"]))
    }
}
