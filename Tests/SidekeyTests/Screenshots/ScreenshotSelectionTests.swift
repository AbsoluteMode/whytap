import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class ScreenshotSelectionTests: XCTestCase {
    func testToolbarStaysAboveSelectionAfterMovingAndResizingAtDisplayEdge() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let source = try image()
        let ready = expectation(description: "Capture ready")
        let environment = ScreenshotCaptureEnvironment(applicationNotifications: NotificationCenter(),
            workspaceNotifications: NotificationCenter(), frontmostApplication: { nil },
            publishPNG: { _ in XCTFail("Selection changes must not publish"); return false })
        let coordinator = ScreenshotCoordinator(activityChanged: { _ in },
            preparationChanged: { if !$0 { ready.fulfill() } },
            captureOverride: { [(screen, source)] }, captureFailure: { XCTFail($0) }, environment: environment)
        defer { coordinator.cancel(restoreFocus: false) }
        coordinator.start()
        await fulfillment(of: [ready], timeout: 3)
        let window = try XCTUnwrap(NSApp.windows.compactMap { $0 as? ScreenshotCapturePanel }
            .first { $0.contentView is ScreenshotCanvas && $0.isVisible })
        let canvas = try XCTUnwrap(window.keyboardCanvas)
        let start = CGPoint(x: 80, y: 100)
        try drag(canvas, window: window, from: start, to: start)
        XCTAssertFalse(canvas.canUndo)
        XCTAssertTrue(canvas.isAwaitingSelection)
        try drag(canvas, window: window, from: start, to: CGPoint(x: 360, y: 340))
        let bar = try XCTUnwrap(window.childWindows?.first { $0.contentView is ScreenshotToolbar })
        func checkToolbar(line: UInt = #line) {
            XCTAssertTrue(canvas.canExportSelection, line: line)
            XCTAssertTrue(bar.isVisible, line: line)
            XCTAssertTrue(bar.parent === window, line: line)
            XCTAssertGreaterThan(bar.level.rawValue, window.level.rawValue, line: line)
            XCTAssertTrue(window.frame.contains(bar.frame), line: line)
        }
        XCTAssertGreaterThan(ScreenshotHoverHint.level.rawValue, bar.level.rawValue)
        checkToolbar()
        // Simulate a panel that is still marked visible but no longer ordered with the canvas.
        window.removeChildWindow(bar)
        XCTAssertTrue(bar.isVisible)
        try drag(canvas, window: window, from: CGPoint(x: 150, y: 150), to: CGPoint(x: 170, y: 60))
        checkToolbar()
        XCTAssertEqual(canvas.selection.origin, CGPoint(x: 100, y: 10))
        XCTAssertGreaterThan(bar.frame.minY, window.convertToScreen(canvas.selection).maxY)
        bar.orderOut(nil)
        try drag(canvas, window: window, from: canvas.selection.origin, to: CGPoint(x: 50, y: bar.frame.height + 30))
        checkToolbar()
        XCTAssertLessThan(bar.frame.maxY, window.convertToScreen(canvas.selection).minY)
        let crop = canvas.selection
        try drag(canvas, window: window, from: CGPoint(x: crop.maxX, y: crop.midY),
                 to: CGPoint(x: crop.maxX + 30, y: crop.midY))
        XCTAssertEqual(canvas.selection, crop)
        checkToolbar()
        canvas.selectTool(.pen)
        let settings = try XCTUnwrap((bar.contentView as? ScreenshotToolbar)?.toolSettings.window)
        XCTAssertTrue(settings.parent === bar)
        XCTAssertTrue(settings.isVisible)
        XCTAssertGreaterThan(settings.level.rawValue, window.level.rawValue)
        canvas.selectTool(.select)
        XCTAssertFalse(settings.isVisible)
        canvas.undo() // Resize
        canvas.undo() // Move
        canvas.undo() // Initial selection
        XCTAssertTrue(canvas.isAwaitingSelection)
        XCTAssertFalse(bar.isVisible)
        canvas.redo()
        checkToolbar()
    }

    func testInvalidReplacementAndCollapsedCornerKeepCropAndRedo() throws {
        try withCanvas { canvas, window, crop in
            canvas.undo()
            let outside = CGPoint(x: 5, y: 105)
            for (start, end) in [(outside, outside), (outside, CGPoint(x: 6, y: 200)),
                                 (crop.origin, CGPoint(x: crop.maxX, y: 50))] {
                try drag(canvas, window: window, from: start, to: end)
                XCTAssertEqual(canvas.selection, crop)
                XCTAssertFalse(canvas.canUndo)
                XCTAssertTrue(canvas.canRedo)
            }
            canvas.redo()
            XCTAssertEqual(canvas.annotations.count, 1)
        }
    }

    func testClickingExistingRedactionPreservesCropAndDeleteRemovesOnlyRedaction() throws {
        let canvas = ScreenshotCanvas(image: try image(), size: CGSize(width: 800, height: 400))
        let window = ScreenshotCapturePanel(contentRect: CGRect(x: -20_000, y: -20_000, width: 800, height: 400),
            styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { window.contentView = nil; window.close() }
        let crop = CGRect(x: 20, y: 20, width: 740, height: 360)
        canvas.selection = crop
        canvas.commit(ScreenshotAnnotation(tool: .blur,
            points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200)]))
        canvas.selectTool(.select)
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: 200, y: 150),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try mouse(.leftMouseDown))
        XCTAssertEqual(canvas.message, "Redaction selected · Delete to remove, or ⌘Z to undo")
        canvas.mouseUp(with: try mouse(.leftMouseUp))
        XCTAssertEqual(canvas.selection, crop, "Selecting a redaction must not clear the crop or hide the export toolbar")
        XCTAssertEqual(canvas.annotations.count, 1)
        let delete = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}",
            isARepeat: false, keyCode: 51))
        canvas.keyDown(with: delete)
        XCTAssertTrue(canvas.annotations.isEmpty)
        XCTAssertEqual(canvas.selection, crop)
        canvas.undo()
        XCTAssertEqual(canvas.annotations.count, 1); XCTAssertEqual(canvas.selection, crop)
        canvas.redo()
        XCTAssertTrue(canvas.annotations.isEmpty); XCTAssertEqual(canvas.selection, crop)
        XCTAssertFalse(window.isVisible)
    }

    func testSelectingMaskOverTextKeepsCoveredLabelClosed() throws {
        try withCanvas { canvas, window, _ in
            canvas.undo()
            canvas.commit(ScreenshotAnnotation(tool: .text, points: [CGPoint(x: 180, y: 140)], text: "Secret"))
            canvas.commit(ScreenshotAnnotation(tool: .blur, points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200)]))
            try drag(canvas, window: window, from: CGPoint(x: 190, y: 145), to: CGPoint(x: 190, y: 145))
            XCTAssertNil(canvas.textEditor)
            XCTAssertTrue(canvas.message.hasPrefix("Redaction selected"))
        }
    }

    func testDraggingRedactionLeavesMaskAndCropFixedAndAddsNoUndoStep() throws {
        try withCanvas { canvas, window, crop in
            let annotation = try XCTUnwrap(canvas.annotations.first)
            try drag(canvas, window: window, from: CGPoint(x: 200, y: 150), to: CGPoint(x: 650, y: 340))
            XCTAssertEqual(canvas.selection, crop)
            XCTAssertEqual(canvas.annotations[0].id, annotation.id)
            XCTAssertEqual(canvas.annotations[0].points, annotation.points)
            XCTAssertEqual(canvas.annotations[0].redactions, annotation.redactions)
            let exported = try ScreenshotRenderer.image(source: canvas.source, size: canvas.documentSize,
                                                         annotations: canvas.annotations, crop: canvas.selection)
            XCTAssertEqual(exported.width, 740); XCTAssertEqual(exported.height, 360)
            // The first Undo must remove the actual redaction, not undo a selection-only drag.
            canvas.undo(); XCTAssertTrue(canvas.annotations.isEmpty); XCTAssertEqual(canvas.selection, crop)
            canvas.redo(); XCTAssertEqual(canvas.annotations.count, 1); XCTAssertEqual(canvas.selection, crop)
            XCTAssertEqual(canvas.annotations[0].points, annotation.points)
        }
    }

    func testSelectingRedactionPreservesPendingRedoAndNormalAnnotationMovement() throws {
        try withCanvas { canvas, window, crop in
            let rectangle = ScreenshotAnnotation(tool: .rectangle, points: [CGPoint(x: 400, y: 100), CGPoint(x: 500, y: 200)])
            canvas.commit(rectangle); canvas.undo()
            XCTAssertTrue(canvas.canRedo)
            try drag(canvas, window: window, from: CGPoint(x: 200, y: 150), to: CGPoint(x: 200, y: 150))
            XCTAssertTrue(canvas.canRedo)
            canvas.redo(); XCTAssertEqual(canvas.annotations.count, 2); XCTAssertEqual(canvas.selection, crop)
            try drag(canvas, window: window, from: CGPoint(x: 450, y: 150), to: CGPoint(x: 480, y: 160))
            XCTAssertEqual(canvas.selection, crop)
            XCTAssertEqual(canvas.annotations[1].points, [CGPoint(x: 430, y: 110), CGPoint(x: 530, y: 210)])
            canvas.undo(); XCTAssertEqual(canvas.annotations[1].points, rectangle.points)
        }
    }

    func testCropMoveResizeAndReplacementStillWorkAfterSelectingRedaction() throws {
        try withCanvas { canvas, window, crop in
            let redactionPoints = try XCTUnwrap(canvas.annotations.first).points
            try drag(canvas, window: window, from: CGPoint(x: 200, y: 150), to: CGPoint(x: 200, y: 150))
            try drag(canvas, window: window, from: CGPoint(x: 700, y: 300), to: CGPoint(x: 710, y: 305))
            XCTAssertEqual(canvas.selection, crop.offsetBy(dx: 10, dy: 5))
            canvas.undo(); XCTAssertEqual(canvas.selection, crop)
            try drag(canvas, window: window, from: crop.origin, to: CGPoint(x: 30, y: 30))
            XCTAssertEqual(canvas.selection, CGRect(x: 30, y: 30, width: 730, height: 350))
            canvas.undo(); XCTAssertEqual(canvas.selection, crop)
            canvas.redo(); XCTAssertEqual(canvas.selection, CGRect(x: 30, y: 30, width: 730, height: 350))
            // A new crop starts only outside the existing selection, as before.
            try drag(canvas, window: window, from: CGPoint(x: 5, y: 5), to: CGPoint(x: 780, y: 390))
            XCTAssertEqual(canvas.selection, CGRect(x: 5, y: 5, width: 775, height: 385))
            XCTAssertEqual(canvas.annotations[0].points, redactionPoints)
            canvas.undo(); XCTAssertEqual(canvas.selection, CGRect(x: 30, y: 30, width: 730, height: 350))
            canvas.redo(); XCTAssertEqual(canvas.selection, CGRect(x: 5, y: 5, width: 775, height: 385))
        }
    }

    private func image() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 800, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    private func withCanvas(_ body: (ScreenshotCanvas, ScreenshotCapturePanel, CGRect) throws -> Void) throws {
        let canvas = ScreenshotCanvas(image: try image(), size: CGSize(width: 800, height: 400))
        let window = ScreenshotCapturePanel(contentRect: CGRect(x: -20_000, y: -20_000, width: 800, height: 400),
                                             styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false; window.contentView = canvas
        defer { window.contentView = nil; window.close() }
        let crop = CGRect(x: 20, y: 20, width: 740, height: 360)
        canvas.selection = crop
        canvas.commit(ScreenshotAnnotation(tool: .blur, points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200)]))
        canvas.selectTool(.select)
        try body(canvas, window, crop)
        XCTAssertFalse(window.isVisible)
    }

    private func drag(_ canvas: ScreenshotCanvas, window: NSWindow, from start: CGPoint, to end: CGPoint) throws {
        func event(_ type: NSEvent.EventType, point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try event(.leftMouseDown, point: start))
        if start != end { canvas.mouseDragged(with: try event(.leftMouseDragged, point: end)) }
        canvas.mouseUp(with: try event(.leftMouseUp, point: end))
    }
}
