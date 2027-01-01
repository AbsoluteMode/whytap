import AppKit
import Combine
import XCTest
@testable import Sidekey

@MainActor
final class WhytapHoverRoutingTests: XCTestCase {
    // Model occlusion without ordering a window on screen. Neither the
    // notification centers nor the taps in these tests are system-wide.
    private final class Panel: NSPanel {
        var showing = true
        var covered = false
        override var isVisible: Bool { showing }
        override var occlusionState: NSWindow.OcclusionState { covered ? [] : .visible }
    }

    private func panel() -> Panel {
        let panel = Panel(contentRect: NSRect(x: -30000, y: -30000, width: 164, height: 84),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        return panel
    }

    private func move(to receiver: Int, under top: Int? = nil) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                         mouseCursorPosition: .zero, mouseButton: .left))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(top ?? receiver))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(receiver))
        return event
    }

    func testOnlyMovementWhoseActualReceiverIsWhytapIsBlocked() throws {
        let windows = WhytapHoverWindows()
        windows.replace(with: [41, 42])
        XCTAssertEqual(WhytapHoverWindows.mask, 1 << CGEventType.mouseMoved.rawValue)
        XCTAssertTrue(windows.blocksCopy(of: .mouseMoved, event: try move(to: 41)))
        XCTAssertTrue(windows.blocksCopy(of: .mouseMoved, event: try move(to: 42, under: 88)))
        XCTAssertFalse(windows.blocksCopy(of: .mouseMoved, event: try move(to: 88, under: 42)))
        XCTAssertFalse(windows.blocksCopy(of: .mouseMoved, event: try move(to: 0, under: 42)))
        let event = try move(to: 41)
        for type: CGEventType in [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown,
                                  .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp,
                                  .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged,
                                  .tapDisabledByTimeout, .tapDisabledByUserInput] {
            XCTAssertFalse(windows.blocksCopy(of: type, event: event), "\(type)")
        }
        windows.replace(with: [])
        XCTAssertFalse(windows.blocksCopy(of: .mouseMoved, event: event))
    }

    func testOneFilterFollowsMultipleWindowsAndEdgePassThrough() throws {
        let edge = panel(), prompt = panel()
        defer { edge.close(); prompt.close() }
        edge.ignoresMouseEvents = true
        let center = NotificationCenter()
        var starts = 0, stops = 0
        var receivers: WhytapHoverWindows?
        let router = WhytapHoverRouting(frontmostPID: { 99901 }) { _, windows in
            starts += 1
            receivers = windows
            return AnyCancellable { stops += 1 }
        }
        router.start(windows: [edge], center: center, workspace: center)
        defer { router.stop() }
        XCTAssertEqual(starts, 0)
        edge.ignoresMouseEvents = false
        let windows = try XCTUnwrap(receivers)
        let overEdge = try move(to: edge.windowNumber)
        let overPrompt = try move(to: prompt.windowNumber)
        XCTAssertTrue(windows.blocksCopy(of: .mouseMoved, event: overEdge))
        XCTAssertFalse(windows.blocksCopy(of: .mouseMoved, event: overPrompt))
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: prompt)
        XCTAssertTrue(windows.blocksCopy(of: .mouseMoved, event: overPrompt))
        edge.ignoresMouseEvents = true
        XCTAssertFalse(windows.blocksCopy(of: .mouseMoved, event: overEdge))
        XCTAssertTrue(windows.blocksCopy(of: .mouseMoved, event: overPrompt))
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(stops, 0)
        prompt.covered = true
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: prompt)
        XCTAssertEqual(stops, 1)
        XCTAssertFalse(windows.blocksCopy(of: .mouseMoved, event: overPrompt))
        prompt.covered = false
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: prompt)
        XCTAssertEqual(starts, 2)
        center.post(name: NSWindow.willCloseNotification, object: prompt)
        XCTAssertEqual(stops, 2)
        XCTAssertFalse(windows.blocksCopy(of: .mouseMoved, event: overPrompt))
        prompt.ignoresMouseEvents = true
        prompt.ignoresMouseEvents = false
        XCTAssertEqual(starts, 2)
    }

    func testForegroundSwitchReleasesPreviousFilterAndNeverTargetsWhytapOrNoApp() async {
        let card = panel()
        defer { card.close() }
        let center = NotificationCenter()
        var pid: pid_t? = 99901
        var changes = [pid_t]()
        let router = WhytapHoverRouting(frontmostPID: { pid }) { target, _ in
            changes.append(target)
            return AnyCancellable { changes.append(-target) }
        }
        func activate(_ next: pid_t?) async {
            pid = next
            center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
        router.start(windows: [card], center: center, workspace: center)
        await activate(99901)
        await activate(99902)
        await activate(getpid())
        await activate(nil)
        await activate(0)
        XCTAssertEqual(changes, [99901, -99901, 99902, -99902])
        await activate(99901)
        router.stop()
        await activate(99902)
        card.ignoresMouseEvents = true
        card.ignoresMouseEvents = false
        XCTAssertEqual(changes, [99901, -99901, 99902, -99902, 99901, -99901])
    }

    func testNoTapWhenHiddenAndAnUnavailableTapDoesNotRetryOnEveryUpdate() {
        let card = panel()
        defer { card.close() }
        card.showing = false
        let center = NotificationCenter()
        var attempts = 0
        let router = WhytapHoverRouting(frontmostPID: { 99901 }) { _, _ in
            attempts += 1
            return nil
        }
        router.start(windows: [card], center: center, workspace: center)
        XCTAssertEqual(attempts, 0)
        card.showing = true
        for _ in 0..<8 { center.post(name: NSWindow.didChangeOcclusionStateNotification, object: card) }
        XCTAssertEqual(attempts, 1)
        XCTAssertFalse(card.ignoresMouseEvents)
        router.stop()
    }
}
