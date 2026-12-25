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

    func testCommandsSurviveDictationAndAgentReplyOnEitherEdgeAndNotch() async throws {
        // Calendar's view refreshes on appearance. Never use a connected account.
        try XCTSkipUnless(CalendarConnections.shared.accounts.isEmpty && !CalendarConnections.shared.appleEnabled)
        for side in [IslandPosition.left, .right, nil] {
            try await exercise(edge: side.map { EdgeAnchor(side: $0, fraction: 0.5) })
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

    private func exercise(edge: EdgeAnchor?) async throws {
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
            if edge != nil {
                XCTAssertEqual(presentation?.fan?.command, tool)
                XCTAssertEqual(presentation?.showsIsland, true)
                XCTAssertEqual(presentation?.showsRow, false)
                if state.phase.dropInFlight || state.agentPhase != .idle {
                    XCTAssertNotNil(presentation?.fan?.drawerActivity)
                }
            }
        }
        try await settle()
        state.phase = .recording
        flow.dropPhaseChanged(.recording)
        flow.dropTranscriptUpdated("Schedule a call")
        try await settle()
        if edge != nil {
            XCTAssertEqual(presentation?.fan?.working, true)
            bridge.edgeActions.send(.tool(.meetingRecord))
            bridge.edgeActions.send(.tool(.notes))
            XCTAssertEqual(notes, 1)
            bridge.edgeActions.send(.tool(.calendar))
        } else {
            state.programmaticHoverExpansion = true
            state.programmaticHoverPanelRequest = .init(panel: .calendar, token: 1)
        }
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
        if edge != nil { bridge.edgeActions.send(.orb) } else { bridge.dismissals.send() }
        try await settle()
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertEqual(state.phase, .inserting)
        state.phase = .idle
        flow.dropPhaseChanged(.idle)
        state.agentPhase = .voiceRecording
        flow.agentPhaseChanged(.voiceRecording)
        try await settle()
        if edge != nil {
            bridge.edgeActions.send(.tool(.notes))
            XCTAssertEqual(notes, 2)
            bridge.edgeActions.send(.tool(.tasks))
        } else {
            state.programmaticHoverExpansion = true
            state.programmaticHoverPanelRequest = .init(panel: .tasks, token: 2)
        }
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
        if edge != nil {
            XCTAssertEqual(presentation?.fan?.closesAnswer, true)
            bridge.edgeActions.send(.closeAnswer)
            XCTAssertEqual(cancels, 1)
        }
        XCTAssertFalse(window.isKeyWindow || window.isVisible)
    }
}
