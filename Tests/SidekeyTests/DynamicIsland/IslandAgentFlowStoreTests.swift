import Combine
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class IslandAgentFlowStoreTests: XCTestCase {
    override func setUp() {
        super.setUp()
        // The store observes `AppState.shared.$phase` for the drop wing; reset
        // the singleton so a prior test's drop phase can't leak in.
        AppState.shared.phase = .idle
        AppState.shared.dropDeliveryFailureMessage = nil
    }

    override func tearDown() {
        AppState.shared.phase = .idle
        AppState.shared.dropDeliveryFailureMessage = nil
        super.tearDown()
    }

    private func makeStore(
        dropProviderBrand: @escaping () -> TranscriptionProviderBrand? = { nil },
        dropCleanupBrand: @escaping () -> TranscriptionProviderBrand? = { nil },
        agentProviderBrand: @escaping () -> TranscriptionProviderBrand? = { nil }
    ) -> (IslandAgentFlowStore, AskResponseStore) {
        let response = AskResponseStore()
        let store = IslandAgentFlowStore(
            responseStore: response,
            dropProviderBrand: dropProviderBrand,
            dropCleanupBrand: dropCleanupBrand,
            agentProviderBrand: agentProviderBrand
        )
        return (store, response)
    }

    /// Drains one main-queue turn so `DispatchQueue.main`-scheduled Combine
    /// deliveries (the production `$phase` mirror) land before assertions.
    private func drainMain() async {
        await withCheckedContinuation { cont in
            DispatchQueue.main.async { cont.resume() }
        }
    }

    func testManualCompletionMarkUsesCompactWingUntilTimeoutOrInterruption() async throws {
        let (flow, response) = makeStore()
        flow.agentPhaseChanged(.executing)
        let (stream, events) = AsyncStream<AgentSSEEvent>.makeStream()
        events.yield(.narrationDelta(text: "Working"))
        for length in 1...AgentActionReceipt.marker.count {
            events.yield(.answerPreview(text: String(AgentActionReceipt.marker.prefix(length))))
        }
        events.yield(.actionCompleted)
        events.yield(.done(sources: []))
        events.finish()
        var previews: [String] = []
        let observation = response.$streamingText.sink { if !$0.isEmpty { previews.append($0) } }
        await response.consume(stream)
        observation.cancel()
        XCTAssertTrue(previews.isEmpty)
        flow.agentPhaseChanged(.idle)
        flow.refreshFromResponseStore()
        XCTAssertEqual(flow.wing, .hidden, "An action receipt alone must stay silent")
        flow.showActionCompletion(autoDismissDelay: .milliseconds(50))
        flow.refreshFromResponseStore()
        XCTAssertEqual(flow.wing, .actionCompleted)
        XCTAssertEqual(flow.wingFaceWidth, IslandFrameLayout.agentWingInCapsuleWidth)
        XCTAssertTrue(flow.showsPassiveResult)
        XCTAssertFalse(flow.answerPanelVisible)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(flow.wing, .hidden)
        XCTAssertFalse(flow.showsPassiveResult)
        flow.showActionCompletion()
        flow.dropPhaseChanged(.recording)
        XCTAssertEqual(flow.wing, .recording(transcript: ""))
        flow.dropPhaseChanged(.idle)
        XCTAssertEqual(flow.wing, .hidden)
        flow.showActionCompletion()
        flow.agentPhaseChanged(.textInputActive)
        XCTAssertEqual(flow.wing, .composing)
        flow.agentPhaseChanged(.idle)
        XCTAssertEqual(flow.wing, .hidden)
        response.reset()
        XCTAssertFalse(response.actionCompleted)
    }

    func testCompletedActionWingRendersAtCompactWidth() throws {
        let width = IslandFrameLayout.agentWingInCapsuleWidth
        let height = IslandFrameLayout.defaultCompactHeight
        let wing = IslandAgentWingView(wing: .actionCompleted, faceWidth: width,
                                      activityLabel: "", height: height, onComposingFocusChange: { _ in })
        let renderer = ImageRenderer(content: wing.background(Color.black))
        renderer.scale = 2
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        XCTAssertEqual(bitmap.pixelsWide, Int(2 * width))
        XCTAssertEqual(bitmap.pixelsHigh, Int(2 * height))
        var ink = 0
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                   color.greenComponent > 0.4, color.greenComponent > color.redComponent { ink += 1 }
            }
        }
        XCTAssertGreaterThan(ink, 40)
        // The completion signal is independent of permission, but its final
        // check must match the one used by Case and Agent approval, pixel for pixel.
        let approval = ActionResultMark(.decision(.init(allow: true, elapsed: ApprovalFeedback.drawn)))
            .frame(width: width, height: height)
            .background(Color.black)
        let reference = ImageRenderer(content: approval)
        reference.scale = renderer.scale
        let expected = try XCTUnwrap(reference.cgImage?.dataProvider?.data) as Data
        XCTAssertEqual(try XCTUnwrap(renderer.cgImage?.dataProvider?.data) as Data, expected)
        if let path = ProcessInfo.processInfo.environment["WHYTAP_CHECK_RENDER_PATH"] {
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
        }
    }

    func testApprovalCannotStandInForSuccessOrHideIt() async {
        for allow in [true, false] {
            let (flow, response) = makeStore()
            flow.agentPhaseChanged(.executing)
            let (stream, events) = AsyncStream<AgentSSEEvent>.makeStream()
            events.yield(.permissionRequest(id: "c", toolName: "Bash", summary: "open", inputJSON: "{}"))
            events.yield(.actionCompleted)
            events.yield(.done(sources: []))
            events.finish()
            await response.consume(stream, onPermissionRequest: { prompt in
                response.respond(to: prompt, allow: allow)
                XCTAssertFalse(response.actionCompleted)
            })
            flow.agentPhaseChanged(.idle)
            flow.showActionCompletion()
            flow.refreshFromResponseStore()
            XCTAssertEqual(flow.wing == .actionCompleted, allow)
            XCTAssertEqual(response.approvalFeedback == nil, allow)
            response.reset()
        }
    }

    func testDecisionsFitOneSlotOnlyAfterTheAgentReturnsToIdle() async throws {
        for allow in [true, false] {
            let (flow, response) = makeStore()
            flow.agentPhaseChanged(.executing)
            await response.consume(AsyncStream { stream in
                stream.yield(.permissionRequest(id: "test", toolName: "Example", summary: "", inputJSON: "{}"))
                stream.finish()
            })
            flow.refreshFromResponseStore()
            XCTAssertFalse(flow.showsPassiveResult)
            response.respond(to: try XCTUnwrap(response.actionablePermission), allow: allow)
            XCTAssertFalse(flow.showsPassiveResult, "Preserve the active Agent indicator")
            XCTAssertEqual(flow.visibleWingWidth, IslandFrameLayout.agentWingAnswerControlsWidth)
            await response.consume(AsyncStream { stream in
                stream.yield(.done(sources: []))
                stream.finish()
            })
            flow.agentPhaseChanged(.idle)
            flow.refreshFromResponseStore()
            XCTAssertEqual(flow.wing, .answerControls)
            XCTAssertTrue(flow.showsPassiveResult)
            XCTAssertEqual(flow.visibleWingWidth, IslandFrameLayout.agentWingInCapsuleWidth)
            XCTAssertFalse(response.actionCompleted, "Approval alone is not action completion")

            flow.dropPhaseChanged(.recording)
            XCTAssertFalse(flow.showsPassiveResult)
            flow.dropPhaseChanged(.idle)
            response.reset()
            flow.refreshFromResponseStore()
            XCTAssertFalse(flow.showsPassiveResult)
        }
    }

    func testEmptyTurnFailureAndRequestedAnswerDoNotGetCheck() async {
        for events: [AgentSSEEvent] in [
            [.done(sources: [])], [.actionCompleted],
            [.actionCompleted, .finalAnswer(text: "42"), .done(sources: [])],
            [.actionCompleted, .error(code: "failed", message: "Failed", retryable: false), .done(sources: [])]
        ] {
            let (flow, response) = makeStore()
            await response.consume(AsyncStream { continuation in
                for event in events { continuation.yield(event) }
                continuation.finish()
            })
            flow.refreshFromResponseStore()
            flow.showActionCompletion()
            XCTAssertFalse(response.actionCompleted)
            XCTAssertEqual(flow.answerPanelVisible, events.count == 3)
            XCTAssertNotEqual(flow.wing, .actionCompleted)
        }
    }

    /// Production regression: the drop wing must clear once `AppState.phase`
    /// returns to `.idle` via the `$phase` mirror (not a direct
    /// `dropPhaseChanged`), even with a trailing direct `dropTranscriptUpdated`.
    /// Repro for "short phrase pasted, island keeps spinning thinking…" on prod,
    /// where the accessory app is backgrounded right after the paste and the
    /// `RunLoop.main`-scheduled `.idle` never gets delivered.
    func test_dropWingClearsAfterIdleViaPhaseMirror_withLateTranscript() async {
        let (store, _) = makeStore()
        AppState.shared.phase = .verifying
        await drainMain()
        XCTAssertEqual(store.wing, .acting)
        AppState.shared.phase = .inserting
        await drainMain()
        XCTAssertEqual(store.wing, .hidden)
        XCTAssertTrue(store.isActive)

        store.dropTranscriptUpdated("привет, как дела?")  // trailing STT partial
        XCTAssertEqual(store.wing, .hidden)
        AppState.shared.phase = .idle                       // drop finished
        await drainMain()

        XCTAssertEqual(store.wing, .hidden)
        XCTAssertFalse(store.isActive)
    }

    // `streamingText` / `currentToolLabel` / `status` on AskResponseStore are
    // `@Published private(set)` — they can only be mutated through the public
    // API (`consume` / `markLocalStatus`). These helpers drive that API to
    // reach the states the flow store derives from, without touching the
    // store's access control.
    private func stream(_ events: [AgentSSEEvent]) -> AsyncStream<AgentSSEEvent> {
        AsyncStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }

    func testIdleByDefault() {
        let (store, _) = makeStore()
        XCTAssertEqual(store.wing, .hidden)
        XCTAssertFalse(store.answerPanelVisible)
    }

    func testOnlyADropIntoTheOpenDrawerKeepsItsEditorMounted() {
        let (store, _) = makeStore()
        for phase: AppPhase in [.transcribing, .recording, .finishing, .verifying, .inserting] {
            store.dropPhaseChanged(phase)
            XCTAssertFalse(store.blocksHoverDrawer(dropTargetsDrawer: true))
            XCTAssertTrue(store.blocksHoverDrawer(dropTargetsDrawer: false))
        }
        store.dropPhaseChanged(.deliveryFailed)
        XCTAssertTrue(store.blocksHoverDrawer(dropTargetsDrawer: true))
        store.dropPhaseChanged(.recording)
        store.agentPhaseChanged(.voiceRecording)
        XCTAssertTrue(store.blocksHoverDrawer(dropTargetsDrawer: true))
    }

    func testSmartFailureShowsItsOwnMessageAndClearsOnNewTake() async {
        let (store, _) = makeStore()
        AppState.shared.dropDeliveryFailureMessage = "Smart failed (503)"
        AppState.shared.phase = .deliveryFailed
        await drainMain()
        XCTAssertEqual(store.wing, .deliveryFailed(message: "Smart failed (503)"))

        AppState.shared.dropDeliveryFailureMessage = nil
        AppState.shared.phase = .recording
        await drainMain()
        XCTAssertEqual(store.wing, .recording(transcript: ""))
    }

    func testVoiceRecordingShowsWingWithTranscript() {
        let (store, _) = makeStore()
        store.agentPhaseChanged(.voiceRecording)
        store.transcriptUpdated("привет мир")
        XCTAssertEqual(store.wing, .recording(transcript: "привет мир"))
    }

    /// Agent voice wing gets the same transient-empty latch as the drop wing —
    /// no collapse on an EL pause — while staying LIVE (a shorter re-segmented
    /// snapshot is shown, never frozen on a peak). Display-only; the agent query
    /// uses the session's resolved result.
    func testAgentTranscriptLatchesEmptyButStaysLiveOnShorter() {
        let (store, _) = makeStore()
        store.agentPhaseChanged(.voiceRecording)
        store.transcriptUpdated("привет мир как")
        XCTAssertEqual(store.wing, .recording(transcript: "привет мир как"))

        store.transcriptUpdated("")            // EL pause: empty — latched, no collapse
        XCTAssertEqual(
            store.wing,
            .recording(transcript: "привет мир как"),
            "empty pause-update must not collapse the agent wing"
        )

        store.transcriptUpdated("шесть")       // re-segment: shorter — stays live
        XCTAssertEqual(
            store.wing,
            .recording(transcript: "шесть"),
            "agent wing must stay live on a shorter update — not freeze"
        )
    }

    func testTextInputShowsComposingWing() {
        let (store, _) = makeStore()
        store.agentPhaseChanged(.textInputActive)
        XCTAssertEqual(store.wing, .composing)
    }

    func testComposingTextMirrorsTypedTextWhileComposing() {
        let (store, _) = makeStore()
        store.agentPhaseChanged(.textInputActive)
        store.composingTextChanged("hello wor")
        XCTAssertEqual(store.wing, .composing)
        // Drives `IslandAgentWingView.composingFaceWidth`, growing the capsule
        // with what is typed.
        XCTAssertEqual(store.composingText, "hello wor")
    }

    func testComposingTextClearedWhenComposerCloses() {
        let (store, _) = makeStore()
        store.agentPhaseChanged(.textInputActive)
        store.composingTextChanged("draft query")
        XCTAssertEqual(store.composingText, "draft query")
        // Leaving text-input (submit / cancel) must collapse the capsule back to
        // its placeholder floor — i.e. empty composing text.
        store.agentPhaseChanged(.idle)
        XCTAssertEqual(store.composingText, "")
    }

    func testExecutingShowsActingSlotUntilAnswerContent() async {
        let (store, response) = makeStore()
        store.agentPhaseChanged(.voiceRecording)
        store.querySubmitted("найди PR")
        XCTAssertEqual(store.queryText, "найди PR")
        store.agentPhaseChanged(.executing)
        if case .acting = store.wing {} else { XCTFail("expected acting, got \(store.wing)") }
        XCTAssertFalse(store.answerPanelVisible)

        // First content: a streaming delta lands (sets status=.thinking and
        // streamingText). No `done`, so the turn is still in flight.
        await response.consume(stream([.summaryDelta(text: "Нашёл")]))
        store.refreshFromResponseStore()
        XCTAssertTrue(store.answerPanelVisible)
        XCTAssertEqual(store.wing, .answerControls) // окно раскрыто -> крыло = [Esc] [✕]
    }

    func testToolReplacesEarlyPreviewWithProgress() async {
        let (store, response) = makeStore()
        store.agentPhaseChanged(.executing)
        await response.consume(stream([.answerPreview(text: "Checking")]))
        store.refreshFromResponseStore()
        XCTAssertTrue(store.answerPanelVisible)
        await response.consume(stream([.toolExecuting(tool: "web", label: "Searching")]))
        store.refreshFromResponseStore()
        XCTAssertFalse(store.answerPanelVisible)
        XCTAssertEqual(store.wing, .acting)
    }

    func testReturnToIdleClearsQueryText() {
        let (store, _) = makeStore()
        store.querySubmitted("найди PR")
        XCTAssertEqual(store.queryText, "найди PR")
        store.agentPhaseChanged(.idle)
        XCTAssertEqual(store.queryText, "")
    }

    func testPermissionPromptOpensAnswerPanelEarly() {
        let (store, response) = makeStore()
        store.agentPhaseChanged(.executing)
        response.pendingPermission = PermissionPrompt(
            id: "1", toolName: "bash", summary: "run ls", inputJSON: "{}"
        )
        store.refreshFromResponseStore()
        XCTAssertTrue(store.answerPanelVisible)
        XCTAssertEqual(store.wing, .answerControls)

        // после решения окно остаётся
        response.pendingPermission = nil
        store.refreshFromResponseStore()
        XCTAssertTrue(store.answerPanelVisible)
    }

    func testReturnToIdleHidesEverythingAndClearsTranscript() {
        let (store, _) = makeStore()
        store.agentPhaseChanged(.voiceRecording)
        store.transcriptUpdated("раз")
        store.agentPhaseChanged(.idle)
        XCTAssertEqual(store.wing, .hidden)
        XCTAssertFalse(store.answerPanelVisible)
        store.agentPhaseChanged(.voiceRecording)
        XCTAssertEqual(store.wing, .recording(transcript: "")) // транскрипт прошлого цикла не протекает
    }

    func testInternalToolLabelsNeverReachTheWing() async {
        let (store, response) = makeStore()
        store.agentPhaseChanged(.executing)
        await response.consume(stream([.toolExecuting(tool: "web", label: "ищу в интернете")]))
        store.refreshFromResponseStore()
        XCTAssertTrue(store.activityLabel.isEmpty)
        XCTAssertFalse(store.answerPanelVisible)
    }

    func testSttFailureShowsTransientNoticeThenCollapses() async throws {
        let (store, _) = makeStore()
        store.agentPhaseChanged(.voiceRecording)
        store.sttFailed(message: "не расслышал", autoDismissDelay: .milliseconds(20))
        XCTAssertEqual(store.wing, .failed(message: "не расслышал"))
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(store.wing, .hidden)
    }

    func testTransientFailureSurvivesBackgroundRefreshAndIdleTail() {
        let (store, _) = makeStore()
        store.agentPhaseChanged(.voiceRecording)
        store.sttFailed(message: "не расслышал", autoDismissDelay: .seconds(60))
        // background response-store noise must not blink the notice away
        store.refreshFromResponseStore()
        XCTAssertEqual(store.wing, .failed(message: "не расслышал"))
        // the trailing idle from the cancel path must not either
        store.agentPhaseChanged(.idle)
        XCTAssertEqual(store.wing, .failed(message: "не расслышал"))
        // but starting a new cycle dismisses it early
        store.agentPhaseChanged(.voiceRecording)
        XCTAssertEqual(store.wing, .recording(transcript: ""))
    }

    // MARK: - Drop flow wing (hold-Space dictation)

    func testDropRecordingShowsListeningWingWithTranscript() {
        let (store, _) = makeStore()
        store.dropPhaseChanged(.recording)
        XCTAssertEqual(store.wing, .recording(transcript: ""))   // "listening…"
        store.dropTranscriptUpdated("привет мир")
        XCTAssertEqual(store.wing, .recording(transcript: "привет мир"))
    }

    /// ElevenLabs (segment-based) emits an empty partial on a speech pause: it
    /// commits the segment and resets its partial buffer until the next
    /// utterance. The drop wing must NOT collapse back to "listening…"/empty
    /// mid-turn on that transient empty — latch the last non-empty transcript
    /// until the turn ends (`.idle` clears it). Repro for the EL "right wing
    /// flickers / collapses on every pause" report.
    func testDropTranscriptLatchesThroughEmptyPauseUpdate() {
        let (store, _) = makeStore()
        store.dropPhaseChanged(.recording)
        store.dropTranscriptUpdated("привет мир")
        XCTAssertEqual(store.wing, .recording(transcript: "привет мир"))

        store.dropTranscriptUpdated("")   // EL pause: empty partial
        XCTAssertEqual(
            store.wing,
            .recording(transcript: "привет мир"),
            "empty pause-update must not collapse the wing to listening…"
        )

        store.dropTranscriptUpdated("привет мир, как дела")   // speech resumes
        XCTAssertEqual(store.wing, .recording(transcript: "привет мир, как дела"))
    }

    /// Regression for the long-dictation FREEZE: a prior length-gated latch
    /// (`count > current`) froze the wing once the snapshot stopped strictly
    /// growing — ElevenLabs re-segments and revises the tail on long speech, so
    /// the running length dips, and the gate then ignored everything below the
    /// peak forever. The wing must stay LIVE: a shorter, re-segmented snapshot
    /// is shown (only a transient empty is latched through).
    func testDropTranscriptStaysLiveOnShorterReSegment() {
        let (store, _) = makeStore()
        store.dropPhaseChanged(.recording)
        store.dropTranscriptUpdated("один два три четыре пять")   // long running text
        XCTAssertEqual(store.wing, .recording(transcript: "один два три четыре пять"))

        store.dropTranscriptUpdated("шесть")   // provider re-segments: SHORTER, new content
        XCTAssertEqual(
            store.wing,
            .recording(transcript: "шесть"),
            "wing must stay live on a shorter re-segmented update — not freeze on the peak line"
        )

        store.dropTranscriptUpdated("")        // transient empty pause: latched (no collapse)
        XCTAssertEqual(store.wing, .recording(transcript: "шесть"))
    }

    func testDropGrowsWithTheRevealThenKeepsItsWidthAcrossRevisionsAndPauses() {
        for brand in ["Soniox", "ElevenLabs"] {
            let (store, _) = makeStore(dropProviderBrand: {
                TranscriptionProviderBrand(assetName: brand.lowercased(), label: brand)
            })
            store.dropPhaseChanged(.transcribing)
            let listeningWidth = store.wingFaceWidth
            XCTAssertLessThan(listeningWidth, IslandFrameLayout.agentWingRecordingWidth)
            store.dropPhaseChanged(.recording)
            store.dropTranscriptUpdated("  \n")
            XCTAssertEqual(store.wing, .recording(transcript: ""))
            XCTAssertEqual(store.wingFaceWidth, listeningWidth)

            let delivered = String(repeating: "текст ", count: 80)
            store.dropTranscriptUpdated(delivered)
            XCTAssertEqual(store.wingFaceWidth, listeningWidth)

            store.recordingTextWidthChanged(72, transcript: delivered)
            let firstWidth = store.wingFaceWidth
            XCTAssertGreaterThan(firstWidth, listeningWidth)
            store.recordingTextWidthChanged(110, transcript: delivered)
            let secondWidth = store.wingFaceWidth
            XCTAssertGreaterThan(secondWidth, firstWidth)
            XCTAssertLessThan(secondWidth, IslandFrameLayout.agentWingRecordingWidth)

            store.dropTranscriptUpdated("короче")
            store.recordingTextWidthChanged(45, transcript: "короче")
            store.recordingTextWidthChanged(300, transcript: delivered)
            XCTAssertEqual(store.wingFaceWidth, secondWidth)

            let beforePause = store.wing
            store.dropTranscriptUpdated("")
            store.dropTranscriptUpdated(" ")
            XCTAssertEqual(store.wing, beforePause)
            XCTAssertEqual(store.wingFaceWidth, secondWidth)

            store.dropTranscriptUpdated(delivered)
            store.recordingTextWidthChanged(300, transcript: delivered)
            XCTAssertEqual(store.wingFaceWidth, IslandFrameLayout.agentWingRecordingWidth)

            store.dropPhaseChanged(.idle)
            XCTAssertEqual(store.wingFaceWidth, 0)
            store.dropPhaseChanged(.recording)
            XCTAssertEqual(store.wingFaceWidth, listeningWidth)
        }
    }

    func testAgentVoiceAlsoGrowsWithItsRevealedText() {
        let (store, _) = makeStore(agentProviderBrand: { nil })
        store.agentPhaseChanged(.voiceRecording)
        let listeningWidth = store.wingFaceWidth
        XCTAssertLessThan(listeningWidth, IslandFrameLayout.agentWingRecordingWidth)

        let text = "one two three four five"
        store.transcriptUpdated(text)
        XCTAssertEqual(store.wingFaceWidth, listeningWidth)
        store.recordingTextWidthChanged(90, transcript: text)
        XCTAssertGreaterThan(store.wingFaceWidth, listeningWidth)
        XCTAssertLessThan(store.wingFaceWidth, IslandFrameLayout.agentWingRecordingWidth)

        store.agentPhaseChanged(.idle)
        XCTAssertEqual(store.wingFaceWidth, 0)
        store.agentPhaseChanged(.voiceRecording)
        XCTAssertEqual(store.wingFaceWidth, listeningWidth)
    }

    func testDropRecordingExposesCurrentProviderBrand() {
        let brand = TranscriptionProviderBrand(assetName: "deepgram", label: "Deepgram")
        let (store, _) = makeStore(dropProviderBrand: { brand })

        store.dropPhaseChanged(.recording)

        XCTAssertEqual(store.recordingProviderBrand, brand)
    }

    func testDropRecordingPublishesWingAndProviderBrandTogether() {
        let brand = TranscriptionProviderBrand(assetName: "deepgram", label: "Deepgram")
        let (store, _) = makeStore(dropProviderBrand: { brand })
        var publishCount = 0
        let cancellable = store.objectWillChange.sink { publishCount += 1 }
        defer { cancellable.cancel() }

        store.dropPhaseChanged(.recording)

        XCTAssertEqual(store.wing, .recording(transcript: ""))
        XCTAssertEqual(store.recordingProviderBrand, brand)
        XCTAssertEqual(publishCount, 1)
    }

    func testAgentRecordingDoesNotExposeDropProviderBrand() {
        // The drop brand must never leak into an agent voice turn: with only a
        // drop brand injected (no agent brand), agent recording shows nil.
        let brand = TranscriptionProviderBrand(assetName: "soniox", label: "Soniox")
        let (store, _) = makeStore(dropProviderBrand: { brand })

        store.agentPhaseChanged(.voiceRecording)

        XCTAssertNil(store.recordingProviderBrand)
    }

    func testHeldLiveTranscriptDoesNotAddAProviderOrAnEmptyStrip() {
        let (store, _) = makeStore(agentProviderBrand: { .agent(.codex) })
        store.agentPhaseChanged(.voiceRecording)
        store.liveHoldChanged(true)
        XCTAssertTrue(store.liveTranscriptIsEmpty)
        XCTAssertNil(store.recordingProviderBrand)
        store.liveTranscriptUpdated("Another sentence")
        XCTAssertFalse(store.liveTranscriptIsEmpty)
        XCTAssertNil(store.recordingProviderBrand)
        XCTAssertEqual(store.wing, .recording(transcript: "Another sentence"))
        store.liveHoldChanged(false)
        XCTAssertFalse(store.liveTranscriptIsEmpty)
        XCTAssertEqual(store.recordingProviderBrand?.assetName, "codex")
    }

    func testAgentVoiceRecordingExposesAgentProviderBrandCodex() {
        let (store, _) = makeStore(
            agentProviderBrand: { TranscriptionProviderBrand.agent(.codex) }
        )

        store.agentPhaseChanged(.voiceRecording)

        XCTAssertEqual(store.recordingProviderBrand?.assetName, "codex")
    }

    func testAgentVoiceRecordingExposesAgentProviderBrandClaude() {
        let (store, _) = makeStore(
            agentProviderBrand: { TranscriptionProviderBrand.agent(.claude) }
        )

        store.agentPhaseChanged(.voiceRecording)

        XCTAssertEqual(store.recordingProviderBrand?.assetName, "claude-code")
    }

    func testGoogleVoiceRecordingExposesGoogleBrand() {
        // Reproduces the production `AppDelegate.makeGoogleCallbacks().onHoldStart`
        // ordering: drive the phase to `.voiceRecording` FIRST, then set the
        // Google flag. The agent-brand closure must be ignored once the source
        // is Google.
        let (store, _) = makeStore(
            agentProviderBrand: { TranscriptionProviderBrand.agent(.codex) }
        )

        store.agentPhaseChanged(.voiceRecording)
        store.setActiveSourceIsGoogle(true)

        XCTAssertEqual(store.recordingProviderBrand, TranscriptionProviderBrand.google)
        XCTAssertEqual(store.recordingProviderBrand?.assetName, "google")
    }

    func testAgentVoiceBrandClearsBackToAgentWhenGoogleFlagDrops() {
        // A turn that briefly had the Google flag set must fall back to the
        // agent brand if the flag is cleared while still recording (defensive:
        // the source is re-resolved on every Google-flag change).
        let (store, _) = makeStore(
            agentProviderBrand: { TranscriptionProviderBrand.agent(.claude) }
        )

        store.agentPhaseChanged(.voiceRecording)
        store.setActiveSourceIsGoogle(true)
        XCTAssertEqual(store.recordingProviderBrand?.assetName, "google")

        store.setActiveSourceIsGoogle(false)
        XCTAssertEqual(store.recordingProviderBrand?.assetName, "claude-code")
    }

    func testIdleExposesNoProviderBrand() {
        let (store, _) = makeStore(
            dropProviderBrand: { TranscriptionProviderBrand.agent(.codex) },
            agentProviderBrand: { TranscriptionProviderBrand.agent(.codex) }
        )

        store.agentPhaseChanged(.idle)

        XCTAssertNil(store.recordingProviderBrand)
    }

    func testDropProviderBrandClearsOutsideListeningWing() {
        let brand = TranscriptionProviderBrand(assetName: "openai", label: "OpenAI")
        let (store, _) = makeStore(dropProviderBrand: { brand })

        store.dropPhaseChanged(.recording)
        XCTAssertEqual(store.recordingProviderBrand, brand)
        store.dropPhaseChanged(.verifying)
        XCTAssertNil(store.recordingProviderBrand)
        store.dropPhaseChanged(.idle)
        XCTAssertNil(store.recordingProviderBrand)
    }

    func testDropProviderBrandClearsOnSttFailure() {
        let brand = TranscriptionProviderBrand(assetName: "elevenlabs", label: "ElevenLabs")
        let (store, _) = makeStore(dropProviderBrand: { brand })

        store.dropPhaseChanged(.recording)
        XCTAssertEqual(store.recordingProviderBrand, brand)
        store.sttFailed(message: "не расслышал", autoDismissDelay: .seconds(60))

        XCTAssertNil(store.recordingProviderBrand)
    }

    func testDropTranscribingStaysListeningNotThinking() {
        let (store, _) = makeStore()
        // `.transcribing` brackets recording (session setup + the brief stop
        // moment) — it stays the listening frame, never a premature "thinking…".
        store.dropPhaseChanged(.transcribing)
        XCTAssertEqual(store.wing, .recording(transcript: ""))
    }

    func testDropSmartPostProcessShowsThinkingSlot() {
        let (store, _) = makeStore()
        store.dropPhaseChanged(.recording)
        store.dropTranscriptUpdated("готовый текст")
        // Drop's LLM cleanup runs in `.verifying`.
        store.dropPhaseChanged(.verifying)
        if case .acting = store.wing {} else { XCTFail("expected acting, got \(store.wing)") }
        XCTAssertEqual(store.activityLabel, "thinking…")
        store.dropPhaseChanged(.inserting)
        XCTAssertEqual(store.wing, .hidden)
        XCTAssertEqual(store.wingFaceWidth, 0)
        XCTAssertTrue(store.activityLabel.isEmpty)
    }

    func testDropSmartPostProcessExposesCleanupBrand() {
        let sttBrand = TranscriptionProviderBrand(assetName: "soniox", label: "Soniox")
        let cleanupBrand = TranscriptionProviderBrand.openRouter
        let (store, _) = makeStore(
            dropProviderBrand: { sttBrand },
            dropCleanupBrand: { cleanupBrand }
        )

        store.dropPhaseChanged(.recording)
        XCTAssertEqual(store.recordingProviderBrand, sttBrand)

        store.dropPhaseChanged(.verifying)
        if case .acting = store.wing {} else { XCTFail("expected acting, got \(store.wing)") }
        XCTAssertEqual(store.recordingProviderBrand, cleanupBrand)

        store.dropPhaseChanged(.inserting)
        XCTAssertEqual(store.wing, .hidden)
        XCTAssertNil(store.recordingProviderBrand)

        store.dropPhaseChanged(.idle)
        XCTAssertNil(store.recordingProviderBrand)
    }

    func testFastPasteNeverExposesConfiguredCleanupProvider() {
        var cleanupBrandReads = 0
        let (store, _) = makeStore(dropCleanupBrand: {
            cleanupBrandReads += 1
            return .openRouter
        })
        store.dropPhaseChanged(.recording)
        store.dropPhaseChanged(.inserting)
        XCTAssertEqual(store.wing, .hidden)
        XCTAssertEqual(store.wingFaceWidth, 0)
        XCTAssertTrue(store.activityLabel.isEmpty)
        XCTAssertNil(store.recordingProviderBrand)
        XCTAssertEqual(cleanupBrandReads, 0)
    }

    func testDropIdleHidesWingAndClearsTranscript() {
        let (store, _) = makeStore()
        store.dropPhaseChanged(.recording)
        store.dropTranscriptUpdated("раз")
        store.dropPhaseChanged(.idle)
        XCTAssertEqual(store.wing, .hidden)
        // a new dictation must not leak the prior transcript
        store.dropPhaseChanged(.recording)
        XCTAssertEqual(store.wing, .recording(transcript: ""))
    }

    func testAgentWingTakesPriorityOverDrop() {
        let (store, _) = makeStore()
        // The two never really coincide (different hotkeys + phases) but the
        // priority must be deterministic: an active agent flow owns the wing
        // even if a drop phase is live.
        store.dropPhaseChanged(.recording)
        store.agentPhaseChanged(.executing)
        if case .acting = store.wing {} else { XCTFail("expected agent acting, got \(store.wing)") }
        store.agentPhaseChanged(.voiceRecording)
        store.transcriptUpdated("agent words")
        XCTAssertEqual(store.wing, .recording(transcript: "agent words"))
    }

    // MARK: - agentActing ownership marker
    // Drop & agent share one wing; `.acting` arises for BOTH. Keep a separate
    // ownership marker so consumers never have to infer agent ownership from
    // `wing == .acting` alone.

    func testDropFinishingDoesNotMarkAgentActing() {
        let (store, _) = makeStore()
        store.dropPhaseChanged(.finishing)
        if case .acting = store.wing {} else {
            XCTFail("precondition: degraded Drop is .acting, got \(store.wing)")
        }
        XCTAssertFalse(store.agentActing, "Drop .finishing must not be marked as agent-owned")
    }

    func testDropVerifyingDoesNotMarkAgentActing() {
        let (store, _) = makeStore()
        store.dropPhaseChanged(.verifying)
        if case .acting = store.wing {} else {
            XCTFail("precondition: smart-cleaner Drop is .acting, got \(store.wing)")
        }
        XCTAssertFalse(store.agentActing, "Drop .verifying must not be marked as agent-owned")
    }

    func testAgentExecutingMarksAgentActing() {
        let (store, _) = makeStore()
        store.agentPhaseChanged(.executing)
        if case .acting = store.wing {} else {
            XCTFail("precondition: agent executing is .acting, got \(store.wing)")
        }
        XCTAssertTrue(store.agentActing, "Agent execution .acting is marked as agent-owned")
    }

    func testIdleClearsAgentActing() {
        let (store, _) = makeStore()
        store.agentPhaseChanged(.executing)
        XCTAssertTrue(store.agentActing, "precondition: agent acting")
        store.agentPhaseChanged(.idle)
        store.dropPhaseChanged(.idle)
        XCTAssertFalse(store.agentActing, "returning to idle clears agentActing")
    }
}
