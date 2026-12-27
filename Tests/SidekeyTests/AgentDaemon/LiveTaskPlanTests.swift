import XCTest
@testable import Sidekey

// WHY: .project-docs/decisions/2026-12-27-live-computer-use-reliability.md
@MainActor
final class LiveTaskPlanTests: XCTestCase {
    private func call(_ name: String, _ arguments: [String: Any] = [:]) -> NativeAgentToolCall {
        .init(id: name + "-id", name: name, arguments: arguments)
    }
    private func steps(_ rows: [(String, String)]) -> NativeAgentToolCall {
        call(LiveTaskPlan.name, ["steps": rows.map { ["title": $0.0, "state": $0.1] }])
    }

    func testThePlanLeavesTheResponseAndTheOtherCallStaysAlone() {
        var plan = LiveTaskPlan()
        var calls = [steps([("  Найти \n письмо ", "active"), ("Ответить", "active"), ("Закрыть", "pending")]), call("use_computer")]
        let shown = plan.take(from: &calls)
        XCTAssertEqual(calls.map(\.name), ["use_computer"])
        XCTAssertEqual(shown.map(\.0.id), ["task_steps-id"])
        XCTAssertEqual(plan.steps, [.init(title: "Найти письмо", state: .active), .init(title: "Ответить", state: .pending),
                                    .init(title: "Закрыть", state: .pending)])
    }

    func testAMalformedPlanKeepsTheLastOneAndStillGetsAResult() {
        var plan = LiveTaskPlan()
        var good = [steps([("A", "done"), ("B", "active")])]
        _ = plan.take(from: &good)
        let kept = plan.steps
        let many = (1...7).map { ("Step \($0)", "pending") }
        for bad in [steps([("Only one", "active")]), steps(many), steps([("", "active"), ("B", "pending")]),
                    steps([("A", "finished"), ("B", "pending")]), call(LiveTaskPlan.name)] {
            var calls = [bad]
            let shown = plan.take(from: &calls)
            XCTAssertTrue(calls.isEmpty)
            XCTAssertEqual(shown.count, 1)
            XCTAssertTrue(shown[0].1.text.hasPrefix("Not shown"))
            XCTAssertEqual(plan.steps, kept)
        }
    }

    func testStayingSilentShowsNoPlan() {
        var plan = LiveTaskPlan()
        var calls = [steps([("A", "active"), ("B", "pending")]), call(LiveSilence.name, ["reason": "aside"])]
        _ = plan.take(from: &calls)
        XCTAssertTrue(plan.steps.isEmpty)
        XCTAssertEqual(calls.map(\.name), [LiveSilence.name])
    }

    func testOnlyNamedStepsEndAsDone() {
        func ended(_ finished: Any?, verified: Bool) -> [AgentTaskStep.State] {
            var plan = LiveTaskPlan()
            var calls = [steps([("A", "done"), ("B", "active"), ("C", "failed"), ("D", "pending")])]
            _ = plan.take(from: &calls)
            var answer: [String: Any] = ["answer": "x"]
            answer[LiveTaskPlan.finished] = finished
            calls = [call(NativeAgentFinalAnswer.toolName, answer)]
            XCTAssertTrue(plan.take(from: &calls).isEmpty)
            XCTAssertNil(calls[0].arguments[LiveTaskPlan.finished], "The answer's own validator never sees it")
            plan.finish(verified: verified)
            return plan.steps.map(\.state)
        }
        XCTAssertEqual(ended([1, 2, 4], verified: true), [.done, .done, .failed, .done])
        XCTAssertEqual(ended([1, 2, 3, 4, 9], verified: false), [.done, .done, .done, .done])
        XCTAssertEqual(ended([Int](), verified: true), [.done, .pending, .failed, .pending])
        XCTAssertEqual(ended(nil, verified: true), [.done, .done, .failed, .pending])
        XCTAssertEqual(ended(nil, verified: false), [.done, .pending, .failed, .pending])
    }

    func testAnErrorShowsWhereTheWorkStoppedAndANewRequestStartsClean() async {
        let store = AskResponseStore()
        let flow = IslandAgentFlowStore(responseStore: store)
        let running: [AgentTaskStep] = [.init(title: "A", state: .done), .init(title: "B", state: .active), .init(title: "C", state: .pending)]
        func play(_ events: [AgentSSEEvent]) async {
            await store.consume(AsyncStream { sink in
                events.forEach { sink.yield($0) }
                sink.finish()
            })
        }
        await play([.started(turnId: "t", requestId: "t", sessionId: "s"), .taskSteps(running)])
        flow.refreshFromResponseStore()
        XCTAssertTrue(flow.answerPanelVisible, "The plan is visible before any answer")
        XCTAssertEqual(store.taskSteps, running)
        flow.liveHoldChanged(true)
        flow.liveTranscriptUpdated("Добавь ещё один шаг")
        flow.agentPhaseChanged(.executing)
        XCTAssertTrue(flow.answerPanelVisible)
        XCTAssertFalse(flow.answerControlsActive)
        await play([.error(code: "native_agent", message: "Stopped", retryable: true)])
        flow.refreshFromResponseStore()
        XCTAssertEqual(flow.wing, .recording(transcript: "Добавь ещё один шаг"))
        XCTAssertTrue(flow.answerPanelVisible)
        XCTAssertFalse(flow.answerControlsActive)
        flow.liveHoldChanged(false)
        XCTAssertTrue(flow.answerPanelVisible)
        XCTAssertEqual(store.taskSteps.map(\.state), [.done, .failed, .pending])
        store.reset()
        XCTAssertTrue(store.taskSteps.isEmpty)
    }

    func testFinishedPlanFoldsAndVoiceOverNamesEachStep() {
        let done: [AgentTaskStep] = [.init(title: "A", state: .done), .init(title: "B", state: .done)]
        XCTAssertEqual(AgentTaskStepsView.foldedText(done, isCompleted: true), "2 of 2 steps done")
        XCTAssertNil(AgentTaskStepsView.foldedText(done, isCompleted: false))
        XCTAssertNil(AgentTaskStepsView.foldedText([done[0], .init(title: "B", state: .pending)], isCompleted: true))
        XCTAssertEqual(AgentTaskStepsView.accessibilityLabel(.init(title: "B", state: .pending), number: 2, of: 2, isCompleted: true),
                       "Step 2 of 2, not done: B")
    }
}
