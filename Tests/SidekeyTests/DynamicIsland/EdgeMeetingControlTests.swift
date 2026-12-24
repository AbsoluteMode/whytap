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
        let controller = MeetingPillController(buffer: Buffer())
        let meeting = UUID()
        var stops = 0
        let panel = EdgeMeetingControlPanel(protected: true) {
            stops += 1
            controller.stopRecording()
        }
        let target = CGRect(origin: CGPoint(x: -20000, y: -20000), size: EdgeRecordingReadout.size)
        let button = CGPoint(x: EdgeRecordingReadout.button.midX, y: EdgeRecordingReadout.button.midY)
        let time = CGPoint(x: 58, y: 16)

        func mouse(_ type: NSEvent.EventType, _ location: CGPoint) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
        }
        defer { panel.dismiss(); panel.close(); controller.hide() }
        controller.show(.recording(meetingId: meeting, audioLevel: 0.6, duration: 51))
        panel.present(elapsed: "00:51", paused: false, at: target)
        XCTAssertEqual(panel.frame, target)
        XCTAssertFalse(panel.canBecomeKey || panel.canBecomeMain || panel.isKeyWindow)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertEqual(panel.sharingType, .none)
        // The guard moves the panel and disables real clicks. Send only local test events.
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(panel))
        for point in [time, .zero, CGPoint(x: 34, y: 16), CGPoint(x: 19, y: 30)] {
            try mouse(.leftMouseDown, point)
            try mouse(.leftMouseUp, point)
            try mouse(.leftMouseDown, point)
            try mouse(.leftMouseUp, button)
        }
        try mouse(.leftMouseDown, button)
        XCTAssertTrue(panel.state.pressed)
        try mouse(.leftMouseDragged, time)
        XCTAssertFalse(panel.state.pressed)
        try mouse(.leftMouseUp, time)
        try mouse(.leftMouseDown, button)
        panel.present(elapsed: "00:52", paused: false, at: target.offsetBy(dx: 10, dy: 20))
        try mouse(.leftMouseUp, button)
        XCTAssertEqual(stops, 0)
        controller.pause()
        panel.present(elapsed: "00:52", paused: true, at: target)
        XCTAssertTrue(panel.state.paused)
        controller.resume()
        panel.present(elapsed: "00:53", paused: false, at: target)
        XCTAssertFalse(panel.state.paused)
        try mouse(.leftMouseDown, button)
        panel.present(elapsed: "00:54", paused: false, at: target)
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
        panel.present(elapsed: "01:01", paused: true, at: target)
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
                    let button = CGPoint(x: control.minX + EdgeRecordingReadout.button.midX, y: control.midY)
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

    func testVerticalMeterUsesBothEndsAndPreservesTheCentreAndOtherEdges() throws {
        let middle = (0..<8).map { EdgeMeetingMeter.barCenter($0, count: 8, vertical: false) }
        let vertical = (0..<10).map { EdgeMeetingMeter.barCenter($0, count: 10, vertical: true) }
        XCTAssertEqual(Array(vertical[1...8]), middle)
        XCTAssertEqual(vertical.first, -EdgeFanLayout.lightLength / 2 + 1)
        XCTAssertEqual(vertical.last, EdgeFanLayout.lightLength / 2 - 1)
        XCTAssertEqual(vertical, vertical.reversed().map { -$0 })

        let state = AppState()
        for _ in 0..<10 { state.updateMeetingRecordingState(audioLevel: 1, duration: 51, paused: false) }
        for side in [IslandPosition.left, .right] {
            let view = EdgeMeetingMeter(meeting: state, paused: false, side: side).background(.black)
            let image = try FeaturesFixture.render(view, size: CGSize(width: 30, height: 30), dark: true, settle: 0.06)
            let x = image.pixelsWide * (side == .right ? 11 : 19) / 30
            for y in [0, image.pixelsHigh - 1] {
                let signal = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let outside = try XCTUnwrap(image.colorAt(x: image.pixelsWide - x, y: y)?.usingColorSpace(.sRGB))
                XCTAssertGreaterThan(signal.redComponent, 0.85)
                XCTAssertLessThan(outside.redComponent, 0.1)
            }
        }
    }
}
