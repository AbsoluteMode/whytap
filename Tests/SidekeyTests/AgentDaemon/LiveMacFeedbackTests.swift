import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class LiveMacFeedbackTests: XCTestCase {
    func testEditorUnderWrapperRequiresOneUnobstructedFieldAndACompleteLookup() {
        typealias Step = LiveMacFieldLookup.Step<Int>
        func match(_ nodes: [Int: Step]) -> Int? {
            LiveMacFieldLookup.editor(under: 0) { nodes[$0] ?? .outside }
        }
        XCTAssertEqual(match([0: .group([1, 2, 3]), 1: .outside, 2: .group([3]), 3: .editor]), 3)
        XCTAssertNil(match([0: .group([1, 2]), 1: .editor, 2: .editor]))
        XCTAssertNil(match([0: .group([1, 2]), 1: .editor, 2: .blocked]))
        XCTAssertNil(match([0: .group([0, 1]), 1: .outside]))
        XCTAssertNil(match([0: .group(Array(1...70)), 1: .editor]))
    }

    func testFocusMenuAndToggleNeedActualStateChanges() {
        typealias State = LiveMacFeedback.State
        XCTAssertEqual(State(focused: true).result(since: State()), .focused)
        XCTAssertEqual(State(menu: true).result(since: State()), .menuOpened)
        XCTAssertNil(State(menu: true).result(since: State(menu: true)))
        XCTAssertEqual(State(checked: true).result(since: State(checked: false)), .checked)
        XCTAssertEqual(State(checked: false).result(since: State(checked: true)), .unchecked)
        XCTAssertEqual(State(checked: true).result(since: State(checked: true)), .unchanged)
        XCTAssertEqual(State(focused: true, checked: false).result(since: State(checked: false)), .unchanged)
        XCTAssertNil(State(checked: true).result(since: State()))
        XCTAssertNil(State().result(since: State(checked: true)))
        XCTAssertEqual(State(expanded: true).result(since: State(expanded: false)), .expanded)
        XCTAssertEqual(State(selected: false).result(since: State(selected: true)), .deselected)
    }

    func testSmallCheckmarkIsVisibleAndDistantAnimationIsIrrelevant() throws {
        let bounds = CGRect(x: -1280, y: -100, width: 1280, height: 720)
        let click = try LiveMacPointer(kind: .click, args: ["x": .int(500), "y": .int(500)], bounds: bounds)
        let wheel = try LiveMacPointer(kind: .scroll, args: ["x": .int(500), "y": .int(500), "dy": .int(400)], bounds: bounds)
        func frame(_ mark: CGRect? = nil, display: CGDirectDisplayID = 1) throws -> LiveScreenFrame {
            let context = try XCTUnwrap(AgentShotRenderer.bitmap(1920, 1080))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
            if let mark {
                context.setFillColor(gray: 0, alpha: 1)
                context.fill(mark)
            }
            return .init(source: .init(image: try XCTUnwrap(context.makeImage()), display: display, scale: 1.5))
        }
        let blank = try frame()
        let box = try frame(CGRect(x: 951, y: 531, width: 18, height: 18))
        let video = try frame(CGRect(x: 20, y: 20, width: 120, height: 80))
        let caret = try frame(CGRect(x: 957, y: 530, width: 2, height: 20))
        XCTAssertFalse(box.differs(from: blank))
        XCTAssertTrue(video.differs(from: blank))
        XCTAssertTrue(click.changed(near: blank, latest: box, bounds: bounds))
        XCTAssertFalse(click.changed(near: blank, latest: video, bounds: bounds))
        XCTAssertFalse(wheel.changed(near: blank, latest: video, bounds: bounds))
        XCTAssertFalse(click.changed(near: blank, latest: caret, bounds: bounds))
        XCTAssertFalse(click.changed(near: blank, latest: try frame(display: 2), bounds: bounds))
        XCTAssertFalse(click.matches(shown: blank, latest: box, bounds: bounds))
        XCTAssertFalse(click.matches(shown: blank, latest: try frame(display: 2), bounds: bounds))
    }

    func testCursorPanelCannotTakeInputOrBecomeTheActiveWindow() {
        let panel = LiveMacCursorPanel.makePanel(CGRect(x: 0, y: 0, width: 64, height: 64))
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.isVisible)
    }

    func testMarkerOnRetinaDisplayLeavesTheCenterClearAndTheOriginalUntouched() throws {
        let size = CGSize(width: 512, height: 256)
        let bounds = CGRect(x: -310, y: 125, width: 256, height: 128)
        let cursor = LiveMacCursor(point: CGPoint(x: -246, y: 157), bounds: bounds)
        XCTAssertEqual(cursor.center(in: size), CGPoint(x: 128, y: 192))
        let context = try XCTUnwrap(AgentShotRenderer.bitmap(512, 256))
        context.setFillColor(gray: 0.12, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(gray: 0.94, alpha: 1)
        context.fill(CGRect(x: 256, y: 0, width: 256, height: 256))
        let raw = try XCTUnwrap(context.makeImage())
        let original = try XCTUnwrap(raw.dataProvider?.data as Data?)
        let marked = cursor.marked(raw)
        let pixels = try XCTUnwrap(marked.dataProvider?.data as Data?)
        XCTAssertEqual(original, raw.dataProvider?.data as Data?)
        XCTAssertNotEqual(original, pixels)
        func pixel(_ x: Int, _ y: Int) -> Range<Int> {
            let start = marked.bytesPerRow * y + x * 4
            return start..<(start + 4)
        }
        XCTAssertEqual(original[pixel(128, 64)], pixels[pixel(128, 64)])
        XCTAssertNotEqual(original[pixel(138, 64)], pixels[pixel(138, 64)])
        XCTAssertEqual(original[pixel(128, 192)], pixels[pixel(128, 192)])
        if let path = ProcessInfo.processInfo.environment["WHYTAP_CURSOR_PREVIEW"] {
            let light = LiveMacCursor(point: CGPoint(x: -118, y: 157), bounds: bounds)
            let edge = LiveMacCursor(point: CGPoint(x: -63, y: 240), bounds: bounds)
            let sample = edge.marked(light.marked(marked))
            try NSBitmapImageRep(cgImage: sample).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
}
