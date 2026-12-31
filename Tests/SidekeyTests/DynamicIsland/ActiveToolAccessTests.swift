import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class ActiveToolAccessTests: XCTestCase {
    // Events go only to this offscreen panel. No key posting, microphone
    // sessions, model calls, connection requests or real app activations.
    func testReadingToolsDoesNotStealTheKeyboardOrLaunchAnotherRecording() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: [.notes, .calendar, .tasks, .meetingRecord], persist: false)
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(),
                                        dropProviderBrand: { nil }, agentProviderBrand: { nil })
        let state = AppState()
        let panel = EdgeFanPanel(flow: flow, store: store, appState: state)
        defer { panel.hideFan(); panel.close() }
        var actions: [EdgeFanTarget] = []
        panel.onAction = { actions.append($0) }
        let screen = CGRect(x: -20000, y: -20000, width: 1200, height: 800)
        func click(_ rect: CGRect) throws {
            XCTAssertFalse(rect.isEmpty)
            let point = CGPoint(x: rect.midX, y: rect.midY)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
            }
        }
        for side in [IslandPosition.left, .right, .bottom, .top] {
            let edge = EdgeAnchor(side: side, fraction: 0.5)
            for mode in [VoiceOrbMode.dropVoice, .dropProcessing, .agentVoice, .agentProcessing] {
                let status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false,
                                           voice: mode)
                panel.present(anchor: edge, visible: screen, status: status)
                let ring = edge.inputLayout(in: screen).ring
                let point = CGPoint(x: ring.midX, y: ring.midY)
                for tool in [HoverTool.notes, .calendar, .tasks] {
                    XCTAssertTrue(panel.route(point))
                    if tool == .notes { try click(panel.currentLayout.input.ring) }
                    else { panel.openFan(at: point) }
                    XCTAssertTrue(panel.isExpanded)
                    XCTAssertFalse(panel.canBecomeKey || panel.isKeyWindow || state.edgeSearchActive)
                    try click(panel.currentLayout.rect(.tool(.meetingRecord), open: true))
                    XCTAssertTrue(panel.isExpanded)
                    try click(panel.currentLayout.rect(.tool(tool), open: true))
                    XCTAssertEqual(actions, [.tool(tool)])
                    actions.removeAll()
                    XCTAssertFalse(panel.isExpanded)
                }
                panel.openFan(at: point)
                XCTAssertTrue(panel.isExpanded)
                XCTAssertFalse(panel.canBecomeKey || state.edgeSearchActive)
                panel.openFromShortcut()
                XCTAssertTrue(panel.isExpanded && state.edgeSearchActive)
                panel.openFromShortcut()
                XCTAssertFalse(panel.isExpanded || panel.canBecomeKey || state.edgeSearchActive)
                XCTAssertTrue(actions.isEmpty)
                panel.openFromShortcut()
                XCTAssertTrue(panel.isExpanded && state.edgeSearchActive)
                var approval = status
                approval.hasRequest = true
                panel.present(anchor: edge, visible: screen, status: approval)
                panel.openFromShortcut()
                XCTAssertFalse(panel.isExpanded || state.edgeSearchActive)
                panel.hideFan()
                XCTAssertFalse(state.edgeSearchActive)
            }
        }
    }

    func testCommandsSurviveDictationAndAgentReplyOnEveryEdge() async throws {
        // Calendar's view refreshes on appearance. Never use a connected account.
        try XCTSkipUnless(CalendarConnections.shared.accounts.isEmpty && !CalendarConnections.shared.appleEnabled)
        for side in [IslandPosition.left, .right, .top, .bottom] {
            try await exercise(edge: EdgeAnchor(side: side, fraction: 0.5))
        }
    }

    /// The × beside a finished answer closes it. The light stays Edge: it
    /// opens tools and Settings, and only it can be dragged.
    func testTheAnswerCloseNeverOpensToolsAndTheLightNeverClosesTheAnswer() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: [.notes, .calendar], persist: false)
        let panel = EdgeFanPanel(flow: IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil }),
                                 store: store, appState: AppState(), placement: EdgeFanPreferences(defaults: defaults))
        defer { panel.hideFan(); panel.close() }
        var actions: [EdgeFanTarget] = []
        panel.onAction = { actions.append($0) }
        func send(_ type: NSEvent.EventType, at point: CGPoint) throws {
            panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        func center(_ target: EdgeFanTarget) -> CGPoint {
            let rect = panel.currentLayout.rect(target, open: false)
            return CGPoint(x: rect.midX, y: rect.midY)
        }
        let screen = CGRect(x: -20000, y: -20000, width: 1200, height: 800)
        for side in [IslandPosition.left, .right, .bottom, .top] {
            let edge = EdgeAnchor(side: side, fraction: 0.93)
            var status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false,
                                       closesAnswer: true, showsAnswerEscape: true)
            panel.present(anchor: edge, visible: screen, status: status)
            for target in [EdgeFanTarget.closeAnswer, .orb] {
                XCTAssertTrue(panel.route(panel.convertPoint(toScreen: center(target))))
                XCTAssertFalse(panel.ignoresMouseEvents)
                try send(.leftMouseDown, at: center(target))
                try send(.leftMouseUp, at: center(target))
                XCTAssertEqual(actions, [target], "\(side)")
                XCTAssertFalse(panel.isExpanded)
                actions.removeAll()
            }
            // A slip off the × cancels the press. It does not move Edge.
            let away = CGPoint(x: panel.frame.width / 2, y: panel.frame.height / 2)
            try send(.leftMouseDown, at: center(.closeAnswer))
            try send(.leftMouseDragged, at: away)
            try send(.leftMouseUp, at: away)
            XCTAssertTrue(actions.isEmpty)
            XCTAssertNil(panel.dragAnchor)
            XCTAssertEqual(panel.currentAnchor, edge)
            // A question takes the light. The answer can still be closed.
            status.hasRequest = true
            panel.present(anchor: edge, visible: screen, status: status)
            XCTAssertFalse(panel.route(panel.convertPoint(toScreen: center(.orb))))
            XCTAssertTrue(panel.ignoresMouseEvents)
            try send(.leftMouseDown, at: center(.closeAnswer))
            try send(.leftMouseUp, at: center(.closeAnswer))
            XCTAssertEqual(actions, [.closeAnswer])
            actions.removeAll()
        }
    }

    /// Give the Agent a task, let the key go and carry on. The ring folds into
    /// the chip, which keeps the Agent's colors until the result, also after a
    /// dictation and a tool. While the key is held the ring stays.
    // WHY: .project-docs/decisions/2026-12-30-edge-light-priorities.md
    func testAReleasedTaskFoldsIntoTheLightUntilItsAnswer() async throws {
        let state = AppState()
        let response = AskResponseStore()
        let flow = IslandAgentFlowStore(responseStore: response, dropProviderBrand: { nil },
                                        dropCleanupBrand: { nil }, agentProviderBrand: { nil })
        let bridge = IslandHoverHitBridge()
        var presentation: EdgePresentation?
        let view = IslandView(compactHeight: 38, edge: EdgeAnchor(side: .left, fraction: 0.93),
                              onEdgeChange: { presentation = $0 }, appState: state, hoverHitBridge: bridge,
                              actions: .noOp, agentFlow: flow, cancelAgentFlow: {})
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 940, height: 690),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(130))
            host.layoutSubtreeIfNeeded()
        }
        func answer(_ text: String) async throws {
            let id = UUID().uuidString
            response.reset(keepingLiveCards: true)
            await response.consume(AsyncStream { stream in
                stream.yield(.started(turnId: id, requestId: id, sessionId: "live"))
                stream.yield(.finalAnswer(text: text))
                stream.yield(.done(sources: []))
                stream.finish()
            })
            XCTAssertNotNil(response.saveLiveAnswer(session: "live", closing: []))
        }
        func work() {
            state.agentPhase = .executing
            flow.agentPhaseChanged(.executing, liveVoice: true)
        }
        // A typed task keeps the × as its Stop.
        try await answer("The earlier result")
        state.agentPhase = .executing
        flow.agentPhaseChanged(.executing)
        try await settle()
        XCTAssertNil(presentation?.fan?.voice)
        XCTAssertEqual(presentation?.fan?.closesAnswer, true)
        XCTAssertEqual(presentation?.fan?.light, .working)
        state.agentPhase = .idle
        flow.agentPhaseChanged(.idle)
        try await settle()
        XCTAssertEqual(presentation?.fan?.light, .idle)
        response.reset()
        flow.refreshFromResponseStore()
        for earlierAnswer in [false, true] {
            if earlierAnswer { try await answer("The earlier result") }
            func glows(_ moment: String) {
                let fan = presentation?.fan
                XCTAssertNil(fan?.voice, moment)
                XCTAssertEqual(fan?.showsFullRing, false, moment)
                XCTAssertEqual(fan?.light, .working, moment)
                XCTAssertNil(fan?.secondLight, moment)
                XCTAssertEqual(fan?.acceptsTools, true, moment)
                XCTAssertEqual(presentation?.showsRow, false, moment)
                XCTAssertEqual(flow.answerPanelVisible, earlierAnswer, moment)
                // Only the earlier answer has something to close. Escape
                // would stop the task, so it is not shown under that ×.
                XCTAssertEqual(presentation?.showsIsland, earlierAnswer, moment)
                XCTAssertEqual(fan?.closesAnswer, earlierAnswer, moment)
                XCTAssertEqual(fan?.showsAnswerEscape, false, moment)
            }
            work()
            state.agentLiveListening = true
            flow.liveHoldChanged(true)
            try await settle()
            XCTAssertEqual(presentation?.fan?.voice, .agentVoice, "The ring stays while the key is held")
            state.agentLiveListening = false
            flow.liveHoldChanged(false)
            try await settle()
            glows("released")
            state.agentUsingMac = true
            try await settle()
            XCTAssertEqual(presentation?.fan?.light, .computerUse)
            XCTAssertEqual(presentation?.fan?.showsFullRing, false)
            state.agentPhase = .transcribing
            flow.agentPhaseChanged(.transcribing, liveVoice: true)
            try await settle()
            XCTAssertEqual(presentation?.fan?.light, .working, "The last words are still on their way")
            work()
            // A meeting keeps its half of the light, also when it is paused.
            state.updateMeetingRecordingState(audioLevel: 0.4, duration: 12, paused: false)
            try await settle()
            XCTAssertEqual(presentation?.fan?.light, .recording)
            XCTAssertEqual(presentation?.fan?.secondLight, .computerUse)
            state.agentUsingMac = false
            state.updateMeetingRecordingState(audioLevel: 0, duration: 12, paused: true)
            try await settle()
            XCTAssertEqual(presentation?.fan?.light, .paused)
            XCTAssertEqual(presentation?.fan?.secondLight, .working)
            state.clearMeetingRecordingState()
            try await settle()
            glows("after the meeting")
            state.phase = .recording
            flow.dropPhaseChanged(.recording)
            try await settle()
            XCTAssertEqual(presentation?.fan?.voice, .dropVoice, "A dictation shows itself while it lasts")
            XCTAssertEqual(presentation?.fan?.hasRequest, false)
            state.phase = .idle
            flow.dropPhaseChanged(.idle)
            try await settle()
            glows("after a dictation")
            bridge.edgeActions.send(.tool(.clipboard))
            try await settle()
            XCTAssertEqual(presentation?.fan?.drawerOpen, true)
            XCTAssertEqual(presentation?.fan?.activity, .agentProcessing, "The open ring carries the work")
            bridge.dismissals.send()
            try await settle()
            glows("after a tool")
            try await answer("Found it")
            state.agentPhase = .idle
            flow.agentPhaseChanged(.idle)
            try await settle()
            XCTAssertTrue(flow.answerPanelVisible)
            XCTAssertNil(presentation?.fan?.voice)
            XCTAssertEqual(presentation?.fan?.closesAnswer, true)
            XCTAssertEqual(presentation?.fan?.showsFullRing, false, "Edge rests beside the answer and its ×")
            XCTAssertEqual(presentation?.fan?.light, .idle)

            // A follow-up action must not silently disappear behind a saved reply.
            work()
            response.reset(keepingLiveCards: true)
            await response.consume(AsyncStream { stream in
                stream.yield(.started(turnId: "copy", requestId: "copy", sessionId: "live"))
                stream.yield(.actionCompleted)
                stream.yield(.done(sources: []))
                stream.finish()
            })
            response.saveLiveAnswer(session: "live", closing: [])
            state.agentPhase = .idle
            flow.agentPhaseChanged(.idle)
            flow.refreshFromResponseStore()
            flow.showActionCompletion()
            try await settle()
            XCTAssertEqual(presentation?.fan?.closesAnswer, true)
            XCTAssertEqual(presentation?.feedback.actionCompleted, true)
            XCTAssertNotNil(presentation?.feedback.size)
            XCTAssertTrue(flow.answerPanelVisible)
            XCTAssertEqual(flow.wing, .answerControls)
            response.reset()
            flow.refreshFromResponseStore()
            XCTAssertFalse(flow.showsActionCompletion)
            try await settle()
        }
    }

    func testRenderActiveMenus() throws {
        guard let directory = FeaturesFixture.renderDirectory else { return }
        let area = CGRect(x: 0, y: 0, width: 430, height: 420)
        let state = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(),
                                        dropProviderBrand: { nil }, agentProviderBrand: { nil })
        for level: Float in [0.2, 0.42, 0.9, 0.6, 0.4, 0.5] { state.pushAudioLevel(level) }
        for side in [IslandPosition.left, .right] {
            let model = EdgeFanModel()
            let edge = EdgeAnchor(side: side, fraction: 0.5)
            model.status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false,
                                         voice: side == .left ? .agentVoice : .dropVoice)
            model.layout = EdgeFanLayout(anchor: edge, slots: [.notes, .calendar, .tasks, .meetingRecord, .settings], in: area)
            model.expanded = true
            let frame = edge.fanFrame(in: area, size: model.layout.size)
            let surface = ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(red: 0.11, green: 0.16, blue: 0.24),
                                        Color(red: 0.07, green: 0.09, blue: 0.14)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                EdgeFanView(model: model, flow: flow, meeting: state)
                    .position(x: frame.midX, y: area.height - frame.midY)
            }
            try FeaturesFixture.render(surface, size: area.size, dark: true,
                to: directory.appendingPathComponent("active-\(side.rawValue).png"))
        }
    }

    private func exercise(edge: EdgeAnchor) async throws {
        let tasks = TodoHoverModel.shared
        let previousDraft = tasks.draft
        defer { tasks.draft = previousDraft; tasks.end(); CalendarHoverModel.shared.end() }
        let state = AppState()
        let response = AskResponseStore()
        let flow = IslandAgentFlowStore(responseStore: response, dropProviderBrand: { nil },
                                        dropCleanupBrand: { nil }, agentProviderBrand: { nil })
        let bridge = IslandHoverHitBridge()
        var presentation: EdgePresentation?
        var notes = 0, cancels = 0
        var actions = IslandActions.noOp
        actions.openMeetings = { notes += 1 }
        actions.toggleMeetingRecord = { XCTFail("Record must not start a second capture") }
        let view = IslandView(compactHeight: 38, edge: edge, onEdgeChange: { presentation = $0 },
            appState: state, hoverHitBridge: bridge, actions: actions,
            agentFlow: flow, cancelAgentFlow: { cancels += 1 })
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 940, height: 690),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(130))
            host.layoutSubtreeIfNeeded()
        }
        func checkPanel(_ tool: HoverTool) {
            XCTAssertTrue(bridge.dispatchEnabled)
            XCTAssertNotNil(bridge.drawerFrame(in: window))
            XCTAssertEqual(presentation?.fan?.command, tool)
            XCTAssertEqual(presentation?.showsIsland, true)
            XCTAssertEqual(presentation?.showsRow, false)
            if state.phase.dropInFlight || state.agentPhase != .idle {
                XCTAssertNotNil(presentation?.fan?.activity)
            }
        }
        try await settle()
        state.phase = .recording
        flow.dropPhaseChanged(.recording)
        flow.dropTranscriptUpdated("Schedule a call")
        try await settle()
        XCTAssertEqual(presentation?.fan?.working, true)
        bridge.edgeActions.send(.tool(.meetingRecord))
        bridge.edgeActions.send(.tool(.notes))
        XCTAssertEqual(notes, 1)
        bridge.edgeActions.send(.tool(.calendar))
        try await settle()
        checkPanel(.calendar)
        state.dropTargetsHoverEditor = true
        state.programmaticHoverExpansion = true
        state.programmaticHoverPanelRequest = .init(panel: .tasks, token: 9)
        try await settle()
        checkPanel(.calendar)
        state.dropTargetsHoverEditor = false
        XCTAssertEqual(flow.dropFace.wing, .recording(transcript: "Schedule a call"))
        for phase in [AppPhase.transcribing, .finishing, .verifying, .inserting] {
            state.phase = phase
            flow.dropPhaseChanged(phase)
            try await settle()
            checkPanel(.calendar)
        }
        bridge.edgeActions.send(.orb)
        try await settle()
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertEqual(state.phase, .inserting)
        state.phase = .idle
        flow.dropPhaseChanged(.idle)
        state.agentPhase = .voiceRecording
        flow.agentPhaseChanged(.voiceRecording)
        try await settle()
        bridge.edgeActions.send(.tool(.notes))
        XCTAssertEqual(notes, 2)
        bridge.edgeActions.send(.tool(.tasks))
        try await settle()
        checkPanel(.tasks)
        tasks.draft = "Keep this draft"
        for phase in [AgentPhase.transcribing, .executing] {
            state.agentPhase = phase
            flow.agentPhaseChanged(phase)
            try await settle()
            checkPanel(.tasks)
        }
        await response.consume(AsyncStream { stream in
            stream.yield(.summaryDelta(text: "The call is scheduled."))
            stream.finish()
        })
        flow.refreshFromResponseStore()
        state.agentPhase = .idle
        flow.agentPhaseChanged(.idle)
        try await settle()
        checkPanel(.tasks)
        XCTAssertTrue(flow.answerPanelVisible)
        XCTAssertEqual(tasks.draft, "Keep this draft")
        bridge.dismissals.send()
        try await settle()
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertEqual(cancels, 0)
        XCTAssertEqual(presentation?.fan?.closesAnswer, true)
        bridge.edgeActions.send(.closeAnswer)
        XCTAssertEqual(cancels, 1)
        XCTAssertFalse(window.isKeyWindow || window.isVisible)
    }
}
