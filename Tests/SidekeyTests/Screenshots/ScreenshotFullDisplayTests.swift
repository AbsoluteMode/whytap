import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class ScreenshotFullDisplayTests: XCTestCase {
    private func image() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 640, height: 416, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 416))
        return try XCTUnwrap(context.makeImage())
    }

    func testSecondPressBeforeOrAfterCaptureSelectsOnceAllowsEditingAndReturnCopiesAllPixels() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let source = try image()
        for early in [true, false] {
            let ready = expectation(description: "Capture ready")
            let copied = expectation(description: "Copied once")
            var output: [Data] = []
            var captures = 0
            let environment = ScreenshotCaptureEnvironment(applicationNotifications: NotificationCenter(),
                workspaceNotifications: NotificationCenter(), frontmostApplication: { nil },
                publishPNG: { bytes in output.append(bytes); copied.fulfill(); return true })
            let coordinator = ScreenshotCoordinator(activityChanged: { _ in },
                preparationChanged: { if !$0 { ready.fulfill() } },
                captureOverride: { captures += 1; return [(screen, source)] },
                captureFailure: { XCTFail($0) }, environment: environment)
            defer { coordinator.cancel(restoreFocus: false) }
            coordinator.start()
            if early { coordinator.start(fullDisplay: true) }
            await fulfillment(of: [ready], timeout: 3)
            let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? ScreenshotCapturePanel }
                .first(where: { $0.contentView is ScreenshotCanvas && $0.isVisible }))
            let canvas = try XCTUnwrap(panel.keyboardCanvas)
            if !early {
                XCTAssertTrue(canvas.selection.isEmpty)
                coordinator.start(fullDisplay: true)
            }
            XCTAssertEqual(captures, 1)
            XCTAssertEqual(canvas.selection, canvas.bounds)
            XCTAssertTrue(panel.childWindows?.contains(where: { $0.contentView is ScreenshotToolbar && $0.isVisible }) == true)
            XCTAssertTrue(output.isEmpty)
            XCTAssertEqual(canvas.blurMode, .entireArea)
            canvas.onBlur?(canvas.bounds.insetBy(dx: canvas.bounds.width / 3, dy: canvas.bounds.height / 3), .entireArea)
            XCTAssertEqual(canvas.annotations.count, 1)
            XCTAssertFalse(canvas.busy)
            coordinator.start(fullDisplay: true)
            XCTAssertEqual(canvas.annotations.count, 1)
            let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
            XCTAssertTrue(panel.performKeyEquivalent(with: key))
            await fulfillment(of: [copied], timeout: 3)
            XCTAssertEqual(output.count, 1)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(output.first)))
            XCTAssertEqual(bitmap.pixelsWide, source.width)
            XCTAssertEqual(bitmap.pixelsHigh, source.height)
            XCTAssertEqual(bitmap.colorAt(x: 320, y: 208)?.usingColorSpace(.deviceRGB)?.redComponent, 0)
            XCTAssertEqual(bitmap.colorAt(x: 1, y: 1)?.usingColorSpace(.deviceRGB)?.redComponent, 1)
            XCTAssertFalse(coordinator.isActive)
        }
    }

    func testDisplaySelectionHonorsPointerOnNegativeOriginAndNeverOverridesADrag() throws {
        _ = NSApplication.shared
        let panels = try [-720, 0].map { x in
            let frame = CGRect(x: x, y: 0, width: 720, height: 400)
            let panel = ScreenshotCapturePanel(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
            let canvas = ScreenshotCanvas(image: try image(), size: frame.size)
            panel.isReleasedWhenClosed = false
            panel.setFrame(frame, display: false)
            panel.contentView = canvas
            panel.keyboardCanvas = canvas
            return panel
        }
        defer { for panel in panels { panel.contentView = nil; panel.close() } }
        let left = CGPoint(x: -270, y: 50)
        XCTAssertTrue(ScreenshotCoordinator.displayPanel(in: panels, at: left) === panels[0])
        XCTAssertTrue(ScreenshotCoordinator.displayPanel(in: panels, at: CGPoint(x: 25, y: 50)) === panels[1])
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 20, y: 20),
            modifierFlags: [], timestamp: 0, windowNumber: panels[1].windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        panels[1].keyboardCanvas?.mouseDown(with: down)
        XCTAssertNil(ScreenshotCoordinator.displayPanel(in: panels, at: left))
    }
}
