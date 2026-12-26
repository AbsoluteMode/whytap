import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class ScreenshotLongPreviewTests: XCTestCase {
    private func withPreview(width: Int, height: Int,
                             _ check: (ScreenshotLongPreview, ScreenshotCanvas, ScreenshotCapturePanel) throws -> Void) throws {
        _ = NSApplication.shared
        let size = CGSize(width: 640, height: 480)
        let context = try XCTUnwrap(CGContext(data: nil, width: width * 2, height: height * 2,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let canvas = ScreenshotCanvas(image: try XCTUnwrap(context.makeImage()),
                                      size: CGSize(width: width, height: height), isLongCapture: true)
        canvas.selection = canvas.bounds
        let preview = ScreenshotLongPreview(canvas: canvas, size: size)
        let panel = ScreenshotCapturePanel(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.keyboardCanvas = canvas
        panel.contentView = preview
        defer { panel.contentView = nil; panel.close() }
        preview.layoutForToolbar(topInset: 80)
        preview.layoutSubtreeIfNeeded()
        XCTAssertTrue(panel.makeFirstResponder(canvas))
        try check(preview, canvas, panel)
        XCTAssertFalse(panel.isVisible)
    }

    func testNarrowCaptureStartsAtTopAndKeepsScrollPositionWhenToolSettingsOpen() throws {
        try withPreview(width: 300, height: 1_400) { preview, canvas, panel in
            let viewport = try XCTUnwrap(canvas.enclosingScrollView)
            XCTAssertEqual(viewport.accessibilityLabel(), "Scrolling screenshot")
            XCTAssertEqual(canvas.visibleRect, CGRect(x: 0, y: 1_000, width: 300, height: 400))
            XCTAssertEqual(canvas.convert(canvas.bounds, to: preview).midX, preview.bounds.midX)
            XCTAssertEqual(canvas.convert(canvas.bounds, to: preview).maxY, preview.bounds.maxY - 80)
            canvas.scroll(CGPoint(x: 0, y: 520))
            let top = canvas.visibleRect.maxY
            preview.layoutForToolbar(topInset: 125)
            XCTAssertEqual(canvas.visibleRect.maxY, top)
            XCTAssertEqual(canvas.visibleRect.height, 355)
            XCTAssertTrue(panel.firstResponder === canvas)
            XCTAssertFalse(canvas.canStartScrolling)
            XCTAssertEqual(canvas.selection, canvas.bounds)
            canvas.scroll(.zero)
            preview.layoutForToolbar(topInset: 165)
            XCTAssertEqual(canvas.visibleRect.minY, 0)
        }
    }

    func testFullWidthCapturePreservesCoordinatesAndExportsTheWholeEditedImage() throws {
        try withPreview(width: 640, height: 1_200) { _, canvas, panel in
            XCTAssertEqual(canvas.visibleRect.width, 640)
            XCTAssertEqual(canvas.bounds.size, canvas.documentSize)
            canvas.scroll(CGPoint(x: 0, y: 270))
            canvas.selectTool(.arrow)
            @MainActor func event(_ type: NSEvent.EventType, _ location: CGPoint) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            canvas.mouseDown(with: try event(.leftMouseDown, CGPoint(x: 20, y: 30)))
            canvas.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 610, y: 240)))
            let arrow = try XCTUnwrap(canvas.annotations.first)
            XCTAssertEqual(arrow.points.first, CGPoint(x: 20, y: 300))
            XCTAssertEqual(arrow.points.last, CGPoint(x: 610, y: 510))
            canvas.scroll(.zero)
            let image = try ScreenshotRenderer.image(source: canvas.source, size: canvas.documentSize,
                                                       annotations: canvas.annotations, crop: canvas.selection)
            XCTAssertEqual(image.width, 1_280)
            XCTAssertEqual(image.height, 2_400)
            var commands: [ScreenshotCommand] = []
            canvas.onCommand = { commands.append($0) }
            panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)))
            XCTAssertEqual(commands, [.copy])
        }
    }

    func testCaptureShorterThanViewportFitsWithoutUpscaling() throws {
        try withPreview(width: 240, height: 200) { preview, canvas, _ in
            XCTAssertEqual(canvas.visibleRect, canvas.bounds)
            XCTAssertEqual(canvas.convert(canvas.bounds, to: preview), CGRect(x: 200, y: 200, width: 240, height: 200))
        }
    }
}
