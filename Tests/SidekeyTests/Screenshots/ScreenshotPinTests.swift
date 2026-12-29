import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class ScreenshotPinTests: XCTestCase {
    private func fixture() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 800, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 400))
        return try XCTUnwrap(context.makeImage())
    }

    func testPinKeepsOnlyEditedCropAboveAppsAndRestoresCaptureRouting() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let source = try fixture()
        let ready = expectation(description: "Editor ready")
        let done = expectation(description: "Capture released")
        var activity: [Bool] = []
        let environment = ScreenshotCaptureEnvironment(applicationNotifications: NotificationCenter(),
            workspaceNotifications: NotificationCenter(), frontmostApplication: { nil },
            publishPNG: { _ in XCTFail("Pin must leave the clipboard alone"); return false })
        let coordinator = ScreenshotCoordinator(activityChanged: { active in
            activity.append(active)
            if !active && activity.count == 2 { done.fulfill() }
        }, preparationChanged: { if !$0 && activity.count == 1 { ready.fulfill() } },
            captureOverride: { [(screen, source)] }, captureFailure: { XCTFail($0) }, environment: environment)
        defer { coordinator.cancel(restoreFocus: false); coordinator.pins.forEach { $0.close() } }
        coordinator.start()
        await fulfillment(of: [ready], timeout: 3)
        let editor = try XCTUnwrap(NSApp.windows.compactMap { $0 as? ScreenshotCapturePanel }
            .first { $0.isVisible && $0.contentView is ScreenshotCanvas })
        let canvas = try XCTUnwrap(editor.keyboardCanvas)
        let crop = canvas.bounds.insetBy(dx: canvas.bounds.width / 4, dy: canvas.bounds.height / 4)
        canvas.selection = crop
        canvas.onSelection?()
        canvas.onBlur?(crop.insetBy(dx: crop.width / 4, dy: crop.height / 4), .entireArea)
        let bar = try XCTUnwrap(editor.childWindows?.compactMap { $0.contentView as? ScreenshotToolbar }.first)
        let button = try XCTUnwrap(bar.focusableControls.first { $0.identifier?.rawValue == "command.pin" } as? ScreenshotToolbarButton)
        XCTAssertEqual(button.title, "Pin")
        XCTAssertNotNil(button.image)
        XCTAssertEqual(button.accessibilityLabel(), "Pin")
        XCTAssertNotNil(bar.arrowCluster.buttons[.up]?.menu?.item(withTitle: "Pin"))
        canvas.busy = true
        XCTAssertFalse(button.isEnabled)
        XCTAssertFalse(bar.focusableControls.contains(button))
        coordinator.perform(.pin)
        XCTAssertTrue(coordinator.pins.isEmpty)
        canvas.busy = false
        button.performClick(nil)
        coordinator.perform(.pin)
        await fulfillment(of: [done], timeout: 3)
        XCTAssertEqual(activity, [true, false])
        XCTAssertFalse(editor.isVisible)
        XCTAssertFalse(coordinator.isActive)
        XCTAssertEqual(coordinator.pins.count, 1)
        let pin = try XCTUnwrap(coordinator.pins.first)
        XCTAssertTrue(pin.isVisible)
        XCTAssertFalse(pin.canBecomeKey)
        XCTAssertFalse(pin.canBecomeMain)
        XCTAssertFalse(pin.hidesOnDeactivate)
        XCTAssertEqual(pin.level, .floating)
        XCTAssertTrue(pin.styleMask.contains([.closable, .resizable, .nonactivatingPanel]))
        XCTAssertTrue(pin.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications]))
        XCTAssertTrue(screen.visibleFrame.contains(pin.frame))
        let view = try XCTUnwrap(pin.contentView as? NSImageView)
        XCTAssertTrue(view.acceptsFirstMouse(for: nil))
        let image = try XCTUnwrap(view.image)
        XCTAssertEqual(image.size, crop.size)
        let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(pixels.width, 400)
        XCTAssertEqual(pixels.height, 200)
        let bitmap = NSBitmapImageRep(cgImage: pixels)
        XCTAssertEqual(bitmap.colorAt(x: 200, y: 100)?.usingColorSpace(.deviceRGB)?.redComponent, 0)
        XCTAssertEqual(bitmap.colorAt(x: 10, y: 10)?.usingColorSpace(.deviceRGB)?.redComponent, 1)

        environment.workspaceNotifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        XCTAssertTrue(pin.isVisible)
        coordinator.start()
        coordinator.cancel(restoreFocus: false)
        XCTAssertTrue(pin.isVisible)
        try XCTUnwrap(pin.standardWindowButton(.closeButton)).performClick(nil)
        XCTAssertFalse(pin.isVisible)
        XCTAssertTrue(coordinator.pins.isEmpty)
        XCTAssertNil(pin.contentView)
    }

    func testCancelWhileRenderingCannotReopenAPin() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let source = try fixture()
        let ready = expectation(description: "Capture ready")
        let environment = ScreenshotCaptureEnvironment(applicationNotifications: NotificationCenter(),
            workspaceNotifications: NotificationCenter(), frontmostApplication: { nil },
            publishPNG: { _ in XCTFail("Unexpected export"); return false })
        let coordinator = ScreenshotCoordinator(activityChanged: { _ in },
            preparationChanged: { if !$0 { ready.fulfill() } }, captureOverride: { [(screen, source)] },
            captureFailure: { XCTFail($0) }, environment: environment)
        defer { coordinator.cancel(restoreFocus: false); coordinator.pins.forEach { $0.close() } }
        coordinator.start(fullDisplay: true)
        await fulfillment(of: [ready], timeout: 3)
        let canvas = try XCTUnwrap(NSApp.windows.compactMap { $0.contentView as? ScreenshotCanvas }
            .first { $0.window?.isVisible == true })
        coordinator.perform(.pin)
        XCTAssertTrue(canvas.busy)
        coordinator.perform(.cancel)
        await Task.yield()
        XCTAssertFalse(coordinator.isActive)
        XCTAssertTrue(coordinator.pins.isEmpty)
    }

    func testLongInstructionStartsAtTopAndCanScrollOnSecondaryDisplay() throws {
        _ = NSApplication.shared
        let screen = CGRect(x: -1500, y: -280, width: 1400, height: 900)
        let selection = CGRect(x: -265, y: -2650, width: 400, height: 3600)
        let pin = ScreenshotPinPanel(image: try fixture(), selection: selection, screen: screen, longCapture: true)
        defer { pin.close() }
        let scroll = try XCTUnwrap(pin.contentView as? NSScrollView)
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertTrue(screen.contains(pin.frame))
        XCTAssertEqual(document.frame.size, selection.size)
        XCTAssertEqual(scroll.documentVisibleRect.maxY, selection.height, accuracy: 1)
        XCTAssertEqual(scroll.documentVisibleRect.minX, 0)
        document.scroll(.zero)
        XCTAssertEqual(scroll.documentVisibleRect.minY, 0)
    }

    func testPlainRetinaPinUsesPointSizeAndReleasesOriginalDisplay() throws {
        _ = NSApplication.shared
        weak var original: CGImage?
        let crop = CGRect(x: 80, y: 30, width: 200, height: 120)
        let result = try autoreleasepool {
            let source = try fixture()
            original = source
            return try ScreenshotRenderer.image(source: source, size: CGSize(width: 400, height: 200),
                                                annotations: [], crop: crop, independentStorage: true)
        }
        XCTAssertNil(original)
        XCTAssertEqual(result.width, 400)
        XCTAssertEqual(result.height, 240)
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 850)
        let selection = crop.offsetBy(dx: screen.minX, dy: 0)
        let pin = ScreenshotPinPanel(image: result, selection: selection, screen: screen, longCapture: false)
        defer { pin.close() }
        XCTAssertEqual(pin.contentView?.frame.size, crop.size)
        XCTAssertEqual(pin.frame.minX, selection.minX, accuracy: 1)
        XCTAssertTrue(screen.contains(pin.frame))
        let view = try XCTUnwrap(pin.contentView as? NSImageView)
        XCTAssertEqual(view.imageScaling, .scaleProportionallyUpOrDown)
        XCTAssertEqual(pin.contentAspectRatio.width / pin.contentAspectRatio.height, crop.width / crop.height, accuracy: 0.01)
    }

    func testProtectedPinsAreExcludedFromCaptureOnlyWhileVisible() throws {
        _ = NSApplication.shared
        let screen = CGRect(x: 0, y: 0, width: 1200, height: 800)
        var protected = true
        let pin = ScreenshotPinPanel(image: try fixture(), selection: screen, screen: screen,
                                     longCapture: false, protected: { protected })
        defer { pin.close() }
        XCTAssertEqual(pin.sharingType, .none)
        XCTAssertTrue(ScreenshotCaptureConfiguration.excludedWindowIDs(in: [pin]).isEmpty)
        pin.orderFrontRegardless()
        let id = try XCTUnwrap(CGWindowID(exactly: pin.windowNumber))
        XCTAssertEqual(ScreenshotCaptureConfiguration.excludedWindowIDs(in: [pin]), [id])
        protected = false
        XCTAssertTrue(ScreenshotCaptureConfiguration.excludedWindowIDs(in: [pin]).isEmpty)
        XCTAssertEqual(pin.sharingType, .readOnly)
        protected = true
        XCTAssertEqual(ScreenshotCaptureConfiguration.excludedWindowIDs(in: [pin]), [id])
        XCTAssertEqual(pin.sharingType, .none)
    }
}
