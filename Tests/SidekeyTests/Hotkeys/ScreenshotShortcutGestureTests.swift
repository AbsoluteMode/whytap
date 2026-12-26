import Carbon.HIToolbox
import XCTest
@testable import Sidekey

final class ScreenshotShortcutGestureTests: XCTestCase {
    func testCarbonPressStartsImmediatelyAndCannotRepeatWithoutRelease() {
        var gesture = ScreenshotShortcutGesture()
        var requests: [ScreenshotShortcutGesture.Request] = []
        var now: TimeInterval = 20
        let monitor = CarbonHotkeyMonitor(
            keyCode: UInt32(kVK_ANSI_F), modifiers: CarbonHotkeyMonitor.optionModifier,
            hotKeyIDValue: CarbonHotkeyMonitor.toolHotKeyIDBase,
            onHotkey: {
                let request = gesture.request(fromShortcut: true, captureActive: !requests.isEmpty,
                                              at: now, interval: 0.5)
                if request != .ignore { requests.append(request) }
            },
            onHotkeyReleased: { gesture.release() },
            registerHotKey: { _, _, _, _, _, _ in XCTFail("Test must not register a shortcut"); return -1 },
            unregisterHotKey: { _ in noErr }, installHandler: { _, _, _, _, _, _ in noErr },
            removeHandler: { _ in noErr }, dispatchOnMain: { $0() }
        )
        monitor.handleHotKeyEvent()
        XCTAssertEqual(requests, [.area])
        now += 0.125
        monitor.handleHotKeyEvent()
        XCTAssertEqual(requests, [.area])
        monitor.handleHotKeyReleaseEvent()
        now += 0.125
        monitor.handleHotKeyEvent()
        monitor.handleHotKeyEvent()
        XCTAssertEqual(requests, [.area, .fullDisplay])
        monitor.handleHotKeyReleaseEvent()
        now += 0.125
        monitor.handleHotKeyEvent()
        XCTAssertEqual(requests, [.area, .fullDisplay, .area])
    }

    func testVisiblePromptAcceptsALateSecondPressButNeverAHeldKey() {
        var gesture = ScreenshotShortcutGesture()
        XCTAssertEqual(gesture.request(fromShortcut: true, captureActive: false, at: 1, interval: 0.25), .area)
        XCTAssertEqual(gesture.request(fromShortcut: true, captureActive: true, at: 4, interval: 0.25,
                                       hintVisible: true), .ignore)
        gesture.release()
        XCTAssertEqual(gesture.request(fromShortcut: true, captureActive: true, at: 8, interval: 0.25,
                                       hintVisible: true), .fullDisplay)
        gesture.release()
        XCTAssertEqual(gesture.request(fromShortcut: true, captureActive: false, at: 8.1, interval: 0.25), .area)
    }

    func testSlowSecondPressWithoutAPromptStartsANewPairWithinTheSameSession() {
        var gesture = ScreenshotShortcutGesture()
        XCTAssertEqual(gesture.request(fromShortcut: true, captureActive: false, at: 10, interval: 0.25), .area)
        gesture.release()
        XCTAssertEqual(gesture.request(fromShortcut: true, captureActive: true, at: 10.3, interval: 0.25), .area)
        gesture.release()
        XCTAssertEqual(gesture.request(fromShortcut: true, captureActive: true, at: 10.5, interval: 0.25), .fullDisplay)
    }

    func testClosingOrFailingToStartCaptureSeparatesPresses() {
        var gesture = ScreenshotShortcutGesture()
        for time in [1.0, 1.1, 1.2] {
            XCTAssertEqual(gesture.request(fromShortcut: true, captureActive: false, at: time, interval: 0.5), .area)
            gesture.release()
        }
    }

    func testMenuAndHoverCannotStartOrCompleteADoublePress() {
        var gesture = ScreenshotShortcutGesture()
        XCTAssertEqual(gesture.request(fromShortcut: true, captureActive: false, at: 1, interval: 0.5), .area)
        gesture.release()
        for time in [1.1, 1.2] {
            XCTAssertEqual(gesture.request(fromShortcut: false, captureActive: true, at: time, interval: 0.5), .area)
        }
        XCTAssertEqual(gesture.request(fromShortcut: true, captureActive: true, at: 1.3, interval: 0.5), .area)
    }
}
