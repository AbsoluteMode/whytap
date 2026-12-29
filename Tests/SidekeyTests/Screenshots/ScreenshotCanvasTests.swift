import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class ScreenshotCanvasTests: XCTestCase {
    private func withCanvas(_ body: (ScreenshotCanvas, ScreenshotCapturePanel) throws -> Void) throws {
        _ = NSApplication.shared
        let context = try XCTUnwrap(CGContext(data: nil, width: 500, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let canvas = ScreenshotCanvas(image: try XCTUnwrap(context.makeImage()), size: CGSize(width: 500, height: 200)) {
            var bindings = ScreenshotArrowBindings.defaults
            bindings[.up] = .copy; bindings[.down] = .copyText; bindings[.left] = .download; bindings[.right] = .pin
            return bindings
        }
        let panel = ScreenshotCapturePanel(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: canvas.bounds.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false; panel.keyboardCanvas = canvas; panel.contentView = canvas
        defer { panel.contentView = nil; panel.close() }
        try body(canvas, panel)
        XCTAssertFalse(panel.isVisible)
    }

    private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, _ panel: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func testExportKeysCannotCaptureAnUncommittedGesture() throws {
        try withCanvas { canvas, panel in
            @MainActor func key(_ code: UInt16, _ value: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
                try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, characters: value, charactersIgnoringModifiers: value,
                    isARepeat: false, keyCode: code))
            }
            let enter = try key(36, "\r")
            let shortcuts = try [enter, key(76, "\u{3}", .numericPad), key(8, "c", .command), key(1, "s", .command),
                                 key(126, "\u{f700}"), key(125, "\u{f701}"), key(123, "\u{f702}"), key(124, "\u{f703}")]
            var commands: [ScreenshotCommand] = []
            canvas.onCommand = { commands.append($0) }
            XCTAssertFalse(canvas.canExportSelection)
            for tool in [ScreenshotTool.blur, .pen, .arrow, .select] {
                canvas.annotations = []
                canvas.selection = tool == .select ? .zero : canvas.bounds
                canvas.selectTool(tool)
                var blurs = 0
                canvas.onBlur = { _, _ in blurs += 1 }
                let end = CGPoint(x: 200, y: 100)
                canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 50, y: 40), panel))
                XCTAssertFalse(canvas.canExportSelection)
                canvas.mouseDragged(with: try mouse(.leftMouseDragged, end, panel))
                XCTAssertFalse(canvas.selection.isEmpty)
                XCTAssertFalse(canvas.canExportSelection)
                for shortcut in shortcuts { XCTAssertTrue(panel.performKeyEquivalent(with: shortcut)) }
                canvas.keyDown(with: enter)
                XCTAssertTrue(commands.isEmpty, "\(tool) exported before mouseUp")
                XCTAssertEqual(blurs, 0)
                canvas.mouseUp(with: try mouse(.leftMouseUp, end, panel))
                XCTAssertEqual(blurs, tool == .blur ? 1 : 0)
                XCTAssertTrue(canvas.canExportSelection)
            }
            canvas.commit(ScreenshotAnnotation(tool: .text, points: [CGPoint(x: 110, y: 60)], text: "Drag"))
            let handle = try XCTUnwrap(canvas.textHandle)
            let point = CGPoint(x: handle.frame.midX, y: handle.frame.midY)
            let moved = CGPoint(x: point.x + 12, y: point.y)
            handle.mouseDown(with: try mouse(.leftMouseDown, point, panel))
            handle.mouseDragged(with: try mouse(.leftMouseDragged, moved, panel))
            panel.sendEvent(enter)
            XCTAssertNil(canvas.textEditor, "Return must leave the drag active until mouseUp")
            XCTAssertFalse(canvas.canExportSelection)
            handle.mouseUp(with: try mouse(.leftMouseUp, moved, panel))
            XCTAssertTrue(canvas.canExportSelection)
            XCTAssertTrue(commands.isEmpty)
            canvas.busy = true
            XCTAssertTrue(canvas.canExportSelection)
            panel.sendEvent(enter)
            XCTAssertEqual(commands, [.copy], "The coordinator can still queue Copy while processing")
        }
    }

    func testHoverOnlyInvalidatesWhenTheVisibleTextOutlineChanges() throws {
        try withCanvas { canvas, panel in
            // On an unshown panel the view's own needsDisplay stays true.
            // The panel still records whether the event requested a redraw.
            @MainActor func move(_ point: CGPoint?, redraw: Bool = false, line: UInt = #line) throws {
                let event = try mouse(.mouseMoved, point ?? .zero, panel)
                panel.viewsNeedDisplay = false
                if point == nil { canvas.mouseExited(with: event) } else { canvas.mouseMoved(with: event) }
                XCTAssertEqual(panel.viewsNeedDisplay, redraw, line: line)
            }
            let start = CGPoint(x: 100, y: 80), next = CGPoint(x: 320, y: 80)
            try move(start); try move(nil)
            canvas.selection = canvas.bounds
            canvas.commit(ScreenshotAnnotation(tool: .text, points: [next], text: "Second"))
            canvas.commit(ScreenshotAnnotation(tool: .text, points: [start], text: "First"))
            try move(start); try move(nil) // Selected text stays outlined.
            canvas.selectTool(.select)
            try move(start, redraw: true)
            let handle = try XCTUnwrap(canvas.textHandle)
            XCTAssertFalse(handle.isHidden)
            let frame = handle.frame
            try move(CGPoint(x: start.x + 2, y: start.y + 1))
            try move(CGPoint(x: frame.midX, y: frame.midY))
            try move(next, redraw: true)
            XCTAssertNotEqual(handle.frame, frame)
            try move(nil, redraw: true); try move(nil)
            XCTAssertTrue(handle.isHidden)
            canvas.busy = true
            try move(start); try move(nil)
            canvas.busy = false
            canvas.mouseDown(with: try mouse(.leftMouseDown, start, panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, start, panel))
            XCTAssertNotNil(canvas.textEditor)
            try move(next); try move(nil) // Editing takes priority over hover.
            XCTAssertEqual(handle.frame.origin.x, frame.origin.x)
        }
    }
}
