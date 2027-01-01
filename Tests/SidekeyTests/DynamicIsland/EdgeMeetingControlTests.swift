import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeMeetingControlTests: XCTestCase {
    private final class Buffer: MeetingPillBufferAttaching, Sendable {
        func start() async {}
        func snapshot() async -> Data { Data() }
        func gc() async {}
    }

    func testStopRequiresOneCompleteClickAndNeverTogglesOrTakesFocus() throws {
        try checkStop(from: .left, movingTo: .right)
        try checkStop(from: .right, movingTo: .left)
        // The horizontal edges share the same button rectangle.
        try checkStop(from: .top, movingTo: .bottom)
        try checkStop(from: .bottom, movingTo: .top)
    }

    private func checkStop(from side: IslandPosition, movingTo next: IslandPosition) throws {
        let controller = MeetingPillController(buffer: Buffer())
        let meeting = UUID()
        var stops = 0
        let panel = EdgeMeetingControlPanel(protected: true, meter: AppState.shared.meetingMeter) {
            stops += 1
            controller.stopRecording()
        }
        let target = CGRect(origin: CGPoint(x: -20000, y: -20000), size: EdgeRecordingReadout.size)
        let rect = EdgeRecordingReadout.button(for: side)
        let button = CGPoint(x: rect.midX, y: rect.midY)
        let time = CGPoint(x: target.width - rect.midX, y: rect.midY)

        func mouse(_ type: NSEvent.EventType, _ location: CGPoint) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
        }
        defer { panel.dismiss(); panel.close(); controller.hide() }
        controller.show(.recording(meetingId: meeting, audioLevel: 0.6, duration: 51))
        panel.present(elapsed: "00:51", paused: false, at: target, from: side)
        XCTAssertEqual(panel.frame, target)
        XCTAssertEqual(panel.state.side, side)
        XCTAssertFalse(panel.canBecomeKey || panel.canBecomeMain || panel.isKeyWindow)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertEqual(panel.sharingType, .none)
        // The guard moves the panel and disables real clicks. Send only local test events.
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(panel))
        for point in [time, .zero, CGPoint(x: rect.minX - 1, y: rect.midY),
                      CGPoint(x: rect.maxX + 1, y: rect.midY), CGPoint(x: rect.midX, y: rect.maxY + 1)] {
            try mouse(.leftMouseDown, point)
            XCTAssertFalse(panel.state.pressed)
            try mouse(.leftMouseUp, point)
            try mouse(.leftMouseDown, point)
            try mouse(.leftMouseUp, button)
        }
        try mouse(.leftMouseDown, button)
        XCTAssertTrue(panel.state.pressed)
        try mouse(.leftMouseDragged, time)
        XCTAssertFalse(panel.state.pressed)
        try mouse(.leftMouseUp, time)

        // A release over the new Stop button must not complete a press on the old edge.
        let stationary = panel.frame
        try mouse(.leftMouseDown, button)
        XCTAssertTrue(panel.state.pressed)
        panel.present(elapsed: "00:51", paused: false, at: stationary, from: next)
        XCTAssertEqual(panel.frame, stationary)
        XCTAssertEqual(panel.state.side, next)
        XCTAssertFalse(panel.state.pressed)
        let moved = EdgeRecordingReadout.button(for: next)
        try mouse(.leftMouseUp, CGPoint(x: moved.midX, y: moved.midY))
        XCTAssertEqual(stops, 0)

        panel.present(elapsed: "00:51", paused: false, at: stationary, from: side)
        try mouse(.leftMouseDown, button)
        panel.present(elapsed: "00:52", paused: false, at: target.offsetBy(dx: 10, dy: 20), from: side)
        try mouse(.leftMouseUp, button)
        XCTAssertEqual(stops, 0)
        controller.pause()
        panel.present(elapsed: "00:52", paused: true, at: target, from: side)
        XCTAssertTrue(panel.state.paused)
        controller.resume()
        panel.present(elapsed: "00:53", paused: false, at: target, from: side)
        XCTAssertFalse(panel.state.paused)
        try mouse(.leftMouseDown, button)
        panel.present(elapsed: "00:54", paused: false, at: target, from: side)
        XCTAssertEqual(panel.state.elapsed, "00:54")
        XCTAssertTrue(panel.state.pressed)
        try mouse(.leftMouseUp, button)
        XCTAssertEqual(controller.state, .hidden)
        XCTAssertEqual(stops, 1)
        XCTAssertFalse(panel.state.enabled)
        try mouse(.leftMouseDown, button)
        try mouse(.leftMouseUp, button)
        panel.state.stop()
        XCTAssertEqual(stops, 1)
        panel.dismiss()
        XCTAssertFalse(panel.isVisible)
        controller.show(.paused(meetingId: UUID(), audioLevel: 0, duration: 61))
        panel.present(elapsed: "01:01", paused: true, at: target, from: side)
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(panel))
        panel.state.stop() // The button's accessibility action uses the same guard.
        XCTAssertEqual(controller.state, .hidden)
        XCTAssertEqual(stops, 2)
        XCTAssertFalse(panel.isKeyWindow)
    }

    func testPointerApproachToStopPreservesTheCurrentFanState() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: [.clipboard, .calendar, .meetingRecord, .notes, .tasks])
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        let panel = EdgeFanPanel(flow: flow, store: store, appState: AppState())
        defer { panel.hideFan(); panel.close() }
        let area = CGRect(x: -30000, y: -30000, width: 1440, height: 900)
        let status = EdgeFanStatus(permitsHover: true, recording: true, dimmed: false)
        for side in [IslandPosition.left, .right] {
            for fraction: CGFloat in [0, 0.5, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                panel.present(anchor: edge, visible: area, status: status)
                for expanded in [false, true] {
                    if expanded { panel.openFan(at: edge.orbCenter(in: area)) }
                    XCTAssertEqual(panel.isExpanded, expanded)
                    let layout = EdgePopupLayout(anchor: edge, expanded: expanded,
                                                 expandedBounds: expanded ? panel.menuBounds : nil)
                    let result = EdgeReadoutPlacement(EdgeFeedback(elapsed: "00:51"), layout: layout, area: area)
                    let control = try XCTUnwrap(result.meeting)
                    let button = CGPoint(x: control.minX + EdgeRecordingReadout.button(for: side).midX, y: control.midY)
                    let search = panel.convertToScreen(panel.currentLayout.rect(.search, open: true))
                    let start = expanded ? CGPoint(x: search.midX, y: search.midY)
                                         : CGPoint(x: area.midX, y: button.y)
                    panel.companionFrames = { (nil, control) }
                    for step in 0...100 {
                        let t = CGFloat(step) / 100
                        let cursor = CGPoint(x: start.x + t * (button.x - start.x),
                                             y: start.y + t * (button.y - start.y))
                        let active = panel.route(cursor)
                        if active != expanded || panel.isExpanded != expanded {
                            XCTFail("Fan changed at step \(step) on \(side), \(fraction), expanded \(expanded), \(cursor), \(layout), \(control)")
                            break
                        }
                    }
                    XCTAssertTrue(panel.ignoresMouseEvents)
                }
                panel.hideFan()
            }
        }
    }

    func testSideControlsStayClearOfSearchNotificationsAndOtherStatuses() throws {
        let area = CGRect(x: -20000, y: -20000, width: 1280, height: 800)
        for side in [IslandPosition.left, .right] {
            for position: CGFloat in [0, 0.18, 0.5, 0.76, 1] {
                let edge = EdgeAnchor(side: side, fraction: position)
                var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area, safeAreaTopInset: 0,
                                                    auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
                screen.edge = edge
                let fan = EdgeFanLayout(anchor: edge, slots: [.clipboard, .calendar, .meetingRecord, .notes, .tasks],
                    recording: true, in: area, search: EdgeFanSearch(savedOffset: 0))
                let frame = edge.fanFrame(in: area, size: fan.size)
                let bounds = fan.menuBounds.offsetBy(dx: frame.minX, dy: frame.minY)
                for expanded in [false, true] {
                    let layout = EdgePopupLayout(anchor: edge, expanded: expanded, voice: false,
                                                 expandedBounds: expanded ? bounds : nil)
                    let feedback = EdgeFeedback(mode: .smart, keyboard: .init(label: "EN", undoable: true, token: 1),
                                                elapsed: "00:51", paused: true)
                    let result = EdgeReadoutPlacement(feedback, layout: layout, area: area)
                    let control = try XCTUnwrap(result.meeting)
                    let card = IslandFrameLayout.notificationPanelFrame(on: screen, pillWidth: 272, companions: result.reserved)
                    for notification: CGRect? in [nil, card] {
                        let mode = try XCTUnwrap(result.status(in: area, avoiding: notification))
                        XCTAssertEqual(control.size, CGSize(width: 90, height: 32))
                        XCTAssertNil(result.transient.elapsed)
                        XCTAssertTrue(area.contains(control))
                        XCTAssertFalse(mode.intersects(control))
                        if let notification { XCTAssertFalse(notification.intersects(control)) }
                        if expanded { XCTAssertFalse(bounds.intersects(control)) }
                        let cleared = EdgeReadoutPlacement(EdgeFeedback(), layout: layout, area: area)
                        XCTAssertNil(cleared.meeting)
                        XCTAssertNil(cleared.status(in: area, avoiding: notification))
                    }
                }
            }
        }
    }

    func testStopSymbolIsCenteredInItsHitTargetOnEveryEdge() throws {
        let state = EdgeMeetingControlState()
        state.enabled = true
        state.elapsed = "12:48"
        let meter = MeetingRecordingMeter()
        for side in [IslandPosition.left, .right, .top, .bottom] {
            state.side = side
            let button = EdgeRecordingReadout.button(for: side)
            XCTAssertEqual(button, CGRect(x: side == .left ? 3 : 59, y: 3, width: 28, height: 26))
            let size = EdgeRecordingReadout.size
            let view = EdgeRecordingReadout(state: state, meter: meter)
            let image = try FeaturesFixture.render(view, size: size, dark: true, settle: 0.06)
            let scale = CGFloat(image.pixelsWide) / size.width
            // With no audio, only the Stop glyph should be red.
            var symbol = CGRect.null
            for y in 0..<image.pixelsHigh {
                for x in 0..<image.pixelsWide {
                    guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          c.redComponent > 0.8, c.greenComponent < 0.6, c.blueComponent < 0.6 else { continue }
                    symbol = symbol.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            XCTAssertFalse(symbol.isNull, side.rawValue)
            XCTAssertEqual(symbol.midX / scale, button.midX, accuracy: 1, side.rawValue)
            XCTAssertEqual(size.height - symbol.midY / scale, button.midY, accuracy: 1, side.rawValue)
        }
    }
}
