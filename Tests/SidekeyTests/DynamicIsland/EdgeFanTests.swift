import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeFanTests: XCTestCase {
    let area = CGRect(x: -1480, y: -430, width: 1440, height: 812)
    let sides: [IslandPosition] = [.left, .right, .top, .bottom]
    let slots: [HoverTool] = [.clipboard, .notes, .inputLang, .tasks, .monitor, .settings]

    func testPreferenceIsOptInAndSurvivesReopening() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = NotificationCenter()
        let settings = EdgeFanPreferences(defaults: defaults, center: center)
        XCTAssertNil(settings.edge)
        let changed = expectation(forNotification: IslandScreenResolver.selectionDidChangeNotification,
                                  object: nil, notificationCenter: center)
        settings.set(.bottom, fraction: 0.25)
        wait(for: [changed], timeout: 0.5)
        let restored = EdgeFanPreferences(defaults: defaults, center: center)
        XCTAssertEqual(restored.edge, EdgeAnchor(side: .bottom, fraction: 0.25))
        restored.set(.notch)
        XCTAssertNil(restored.edge)
        restored.set(.left, fraction: -12)
        XCTAssertEqual(restored.fraction, 0)
    }

    func testDragChoosesNearestWorkAreaBoundary() {
        for side in sides {
            let p = CGPoint(x: side.horizontal ? area.midX : side == .left ? area.minX : area.maxX,
                            y: side.horizontal ? (side == .bottom ? area.minY : area.maxY) : area.midY)
            XCTAssertEqual(EdgeAnchor.nearest(to: p, in: area), EdgeAnchor(side: side, fraction: 0.5))
        }
    }

    func testParkedOrbIsHalfHiddenAndNeverDrawsOnAnotherDisplay() {
        for side in sides {
            for fraction: CGFloat in [0, 0.28, 0.8, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let layout = EdgeFanLayout(anchor: edge, slots: slots)
                let frame = edge.fanFrame(in: area)
                XCTAssertTrue(area.contains(frame))
                let bounds = CGRect(origin: .zero, size: layout.size)
                let visible = bounds.intersection(layout.rect(.orb, open: false))
                XCTAssertEqual(visible.width * visible.height, 17 * 34)
                let point = CGPoint(x: visible.midX, y: visible.midY)
                XCTAssertEqual(layout.target(at: point, open: false), .orb)
                XCTAssertEqual(layout.target(at: point, open: true), .orb)
                XCTAssertNil(layout.target(at: CGPoint(x: bounds.midX, y: bounds.midY), open: false))
            }
        }
    }

    func testAllButtonsStaySeparateAndGapsAreTransparent() {
        for side in sides {
            let edge = EdgeAnchor(side: side, fraction: 0.47)
            for count in 1...slots.count {
                let layout = EdgeFanLayout(anchor: edge, slots: Array(slots.prefix(count)), recording: count == 6)
                let bounds = CGRect(origin: .zero, size: layout.size)
                XCTAssertEqual(Array(layout.tools.prefix(5)), Array(slots.prefix(min(count, 5))))
                for button in layout.targets {
                    let rect = layout.rect(button, open: true)
                    XCTAssertTrue(bounds.contains(rect))
                    XCTAssertEqual(layout.target(at: CGPoint(x: rect.midX, y: rect.midY), open: true), button)
                    XCTAssertNil(layout.target(at: rect.origin, open: true))
                    for other in layout.targets where button != other {
                        XCTAssertFalse(rect.intersects(layout.rect(other, open: true)))
                    }
                }
            }
        }
    }

    func testRecordingKeepsStopInReachWithoutModifyingSlots() {
        let edge = EdgeAnchor(side: .top, fraction: 0.6)
        let layout = EdgeFanLayout(anchor: edge, slots: slots, recording: true)
        XCTAssertEqual(layout.tools, [.clipboard, .notes, .inputLang, .tasks, .monitor, .meetingRecord])
        XCTAssertEqual(EdgeFanLayout(anchor: edge, slots: slots).tools, Array(slots.prefix(5)))
        let pinned = [HoverTool.meetingRecord] + slots
        XCTAssertEqual(EdgeFanLayout(anchor: edge, slots: pinned, recording: true).tools, Array(pinned.prefix(5)))
    }

    func testAgentWingAndAdjacentAnswerFitAndMatchDrawerHitArea() {
        for side in sides {
            for fraction: CGFloat in [0, 0.48, 0.55, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                var screen = IslandScreenResolver.fallbackDescriptor
                screen.edge = edge
                let visible = screen.visibleFrame
                let pill = IslandFrameLayout.islandFrame(on: screen)
                let wing = IslandFrameLayout.agentWingExtension(faceWidth: IslandFrameLayout.agentWingComposingWidth)
                let full = CGRect(x: pill.minX + edge.wingOffset(wing), y: pill.minY,
                                  width: pill.width + wing, height: pill.height)
                XCTAssertTrue(visible.contains(full))
                let controls = IslandFrameLayout.agentWingExtension(faceWidth: IslandFrameLayout.agentWingAnswerControlsWidth)
                let drawer = pill.offsetBy(dx: edge.wingOffset(controls), dy: -100)
                let answer = CGRect(x: drawer.maxX - EdgeAnchor.answerWidth + edge.answerOffset(compactWidth: drawer.width),
                                    y: pill.minY - IslandFrameLayout.agentWingGap - IslandFrameLayout.agentAnswerZoneHeight,
                                    width: EdgeAnchor.answerWidth, height: IslandFrameLayout.agentAnswerZoneHeight)
                XCTAssertTrue(visible.contains(answer))
                XCTAssertFalse(answer.intersects(drawer))
                XCTAssertEqual(min(abs(drawer.minX - answer.maxX), abs(answer.minX - drawer.maxX)), 8)
                let row = EdgePresentation(fan: nil, showsIsland: true, wide: false, leading: edge.opensRight)
                XCTAssertEqual(row.row(in: pill).width, IslandFrameLayout.leftSideWidth + IslandFrameLayout.rightSideWidth)
                XCTAssertTrue(pill.contains(row.row(in: pill)))
            }
        }
    }

    func testHostedIslandOpensToolsAndKeepsAnswerAndRecording() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState()
        let response = AskResponseStore()
        let flow = IslandAgentFlowStore(responseStore: response, dropProviderBrand: { nil })
        let bridge = IslandHoverHitBridge()
        let prefs = DisplayPreferences(defaults: defaults)
        prefs.hideIslandHoverWidgets = false
        let edge = EdgeAnchor(side: .right, fraction: 0.5)
        var current: EdgePresentation?
        var opens = 0, stops = 0
        var actions = IslandActions.noOp
        actions.openSettings = { opens += 1 }
        actions.stopMeetingRecording = { stops += 1 }
        let view = IslandView(compactHeight: 38, edge: edge, onEdgeChange: { current = $0 },
                              appState: state, hoverHitBridge: bridge, actions: actions,
                              agentFlow: flow, displayPreferences: prefs,
                              hoverLayout: HoverLayoutStore(defaults: defaults))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 910, height: 671),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(260))
            host.layoutSubtreeIfNeeded()
        }
        try await settle()
        XCTAssertNotNil(current?.fan)
        XCTAssertEqual(current?.showsIsland, false)
        bridge.edgeActions.send(.tool(.settings))
        XCTAssertEqual(opens, 1)
        state.phase = .recording
        flow.dropPhaseChanged(.recording)
        try await settle()
        XCTAssertEqual(current?.fan?.voice, .dropVoice)
        state.phase = .idle
        flow.dropPhaseChanged(.idle)
        state.updateMeetingRecordingState(audioLevel: 0.2, duration: 123, paused: false)
        try await settle()
        XCTAssertEqual(current?.fan?.recording, true)
        bridge.edgeActions.send(.tool(.meetingRecord))
        XCTAssertEqual(stops, 1)
        bridge.edgeActions.send(.orb)
        try await settle()
        XCTAssertTrue(bridge.dispatchEnabled)
        XCTAssertTrue(state.meetingRecordingActive)
        XCTAssertNil(current?.fan)
        bridge.dismissals.send(())
        try await settle()
        XCTAssertEqual(current?.fan?.recording, true)
        state.clearMeetingRecordingState()
        flow.agentPhaseChanged(.executing)
        await response.consume(AsyncStream { stream in
            stream.yield(.summaryDelta(text: "The train leaves at five."))
            stream.finish()
        })
        flow.refreshFromResponseStore()
        try await settle()
        XCTAssertTrue(flow.answerPanelVisible)
        XCTAssertNotNil(current?.fan)
        bridge.edgeActions.send(.tool(.clipboard))
        try await settle()
        XCTAssertTrue(bridge.dispatchEnabled)
        XCTAssertTrue(flow.answerPanelVisible)
        XCTAssertNil(current?.fan)
        if let output = ProcessInfo.processInfo.environment["WHYTAP_EDGE_RENDER_DIR"] {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await Task.sleep(for: .milliseconds(400))
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: directory.appendingPathComponent("fan-pair.png"))
        }
        bridge.dismissals.send(())
        try await settle()
        XCTAssertNotNil(current?.fan)
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertFalse(window.isVisible)
    }

    func testRenderFanOffscreen() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_EDGE_RENDER_DIR"] else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        IslandHoverGlass.drawsLegacyPathForReview = true
        defer { IslandHoverGlass.drawsLegacyPathForReview = false }
        for (index, side) in (sides + [.right, .left]).enumerated() {
            let model = EdgeFanModel()
            let recording = side == .right
            model.layout = EdgeFanLayout(anchor: EdgeAnchor(side: side, fraction: 0.5),
                                         slots: slots, recording: recording)
            model.status = EdgeFanStatus(permitsHover: true, recording: recording, dimmed: false)
            model.expanded = index < 4
            if model.expanded { model.hovered = .tool(.notes) }
            let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
            if index == 5 {
                try await Task.sleep(for: .milliseconds(50))
                model.status.voice = .dropVoice
                flow.dropPhaseChanged(.recording)
                flow.dropTranscriptUpdated("Take the train at five")
            }
            let view = EdgeFanView(model: model, flow: flow)
                .background(Color(nsColor: .systemGray))
            let host = NSHostingView(rootView: view)
            let size = model.layout.size
            host.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: size.width, height: size.height),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: directory.appendingPathComponent("fan-\(index).png"))
            XCTAssertFalse(window.isVisible)
            window.contentView = nil
            window.close()
        }
    }
}
