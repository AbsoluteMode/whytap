import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class AIUsageCalendarPopoverTests: XCTestCase {
    func testCostsCalendarClosesWithoutAnimationBeforeUpdatingFilter() async throws {
        let today = Calendar.current.startOfDay(for: Date())
        let earlier = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -2, to: today))
        var writes: [Date] = []
        let date = Binding(get: { writes.last ?? earlier }, set: { writes.append($0) })
        let host = NSHostingView(rootView: AIUsageDateControl(title: "From", date: date, latest: today)
            .frame(width: 340, height: 80))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 340, height: 80),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        var shown: NSPopover?
        let observation = NotificationCenter.default.publisher(for: NSPopover.didShowNotification)
            .compactMap { $0.object as? NSPopover }
            .filter { $0.contentViewController is NSHostingController<AIUsageDateCalendar> }
            .sink { shown = $0 }
        defer { observation.cancel(); shown?.close(); window.orderOut(nil); window.close() }
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        func open() async throws -> NSPopover {
            shown = nil
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 190, y: 40), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
                await nextTurn()
            }
            let deadline = ContinuousClock.now + .seconds(2)
            while shown == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let popover = try XCTUnwrap(shown)
            XCTAssertFalse(popover.animates)
            XCTAssertEqual(popover.behavior, .transient)
            return popover
        }

        let first = try await open()
        let calendar = try XCTUnwrap(first.contentViewController as? NSHostingController<AIUsageDateCalendar>)
        calendar.rootView.date = today
        calendar.rootView.close()
        XCTAssertFalse(first.isShown)
        XCTAssertTrue(writes.isEmpty)
        await nextTurn()
        XCTAssertEqual(writes, [today])

        let second = try await open()
        second.performClose(nil)
        await nextTurn()
        XCTAssertFalse(second.isShown)
        XCTAssertEqual(writes, [today])
    }

    private func nextTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
