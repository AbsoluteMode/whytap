import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class DropEditSilkTests: XCTestCase {
    @MainActor private final class Editor {
        let prefix = "📌 ".utf16.count
        var width = 8
        var queries: [NSRange] = []

        func target(_ text: String) throws -> DropEditTarget {
            var caret = prefix
            let field = DropEditTarget.Field(
                selection: { NSRange(location: caret, length: 0) }, count: { caret },
                text: { _ in text }, select: { _ in XCTFail("The underline must never select text"); return false },
                bounds: { range in
                    self.queries.append(range)
                    let row = (text as NSString).substring(to: range.location - self.prefix)
                    let y = row.contains("\n") ? 150 : 124
                    let x = row.components(separatedBy: "\n").last?.utf16.count ?? 0
                    return CGRect(x: 100 + x * self.width, y: y, width: range.length * self.width, height: 19)
                }, focused: { true })
            let target = try XCTUnwrap(DropEditTarget(recipient: .init(pid: .max, name: "Synthetic"),
                                                      field: field, text: text))
            caret = NSMaxRange(target.range)
            return target
        }
    }

    func testChangedWordsShareTheirOriginalBaselineAndRespectUTF16() async throws {
        let editor = Editor()
        let item = try editor.target("One 👩🏽‍💻 two\nthree four.")
        let lines = await item.lineRects()
        editor.queries.removeAll()
        let text = item.text as NSString
        let emoji = text.range(of: "👩🏽‍💻")
        let span = text.range(of: "two\nthree")
        let strokes = item.silkStrokes(in: lines, changes: [emoji, span])
        XCTAssertEqual(strokes.map(\.nextTop), [150, 150, nil])
        XCTAssertEqual(strokes.map(\.rect.minY), [124, 124, 150])
        XCTAssertEqual(strokes.map(\.rect.width), [CGFloat(emoji.length * 8), 24, 40])
        XCTAssertEqual(editor.queries.first, NSRange(location: editor.prefix + emoji.location, length: emoji.length))
    }

    func testParagraphOnlyEditorKeepsFittedTrackingAndRowOffset() throws {
        let editor = Editor()
        let item = try editor.target("Утром пришлю макет и пару вариантов. Пожалуйста, выбери один до вечера.")
        let block = DropEditTarget.TextBlock(rect: CGRect(x: 340, y: 293, width: 285, height: 67),
                                             paragraph: CGRect(x: 340, y: 290, width: 287, height: 72))
        let style = NSAttributedString(string: item.text, attributes: [
            NSAttributedString.Key("AXFont"): ["AXFontSize": 16], .kern: -0.1
        ])
        let lines = block.lines(for: item.text, style: style)
        let words = ["Пожалуйста", "один"].map { (item.text as NSString).range(of: $0) }
        let strokes = item.silkStrokes(in: lines, changes: words)
        XCTAssertTrue(editor.queries.isEmpty)
        XCTAssertEqual(strokes.count, 2)
        let first = try XCTUnwrap(strokes.first).rect
        let last = try XCTUnwrap(strokes.last).rect
        XCTAssertEqual(first.minY, 316.5, accuracy: 0.5)
        XCTAssertEqual(first.minY, last.minY)
        XCTAssertGreaterThan(first.minX, 340)
        XCTAssertLessThan(first.maxX, last.minX)
        XCTAssertEqual(last.maxX, try XCTUnwrap(lines.dropFirst().first).rect.maxX, accuracy: 0.5)
    }

    func testOnlyChangedStrokesCloseAndOpenWithOneReflectionEach() throws {
        let box = CGRect(x: 0, y: 0, width: 300, height: 24)
        let strokes = [16, 120].map { x in
            DropEditSilk.Stroke(rect: CGRect(x: x, y: 0, width: 50, height: 20), nextTop: nil)
        }
        let root = CALayer()
        root.addSublayer(CALayer())
        let delay = DropEditSilk.close(root, box: box, strokes: strokes, scale: 2, reduced: false)
        XCTAssertEqual(delay, 0.86, accuracy: 0.001)
        XCTAssertEqual(root.sublayers?.count, 3)
        XCTAssertEqual(root.sublayers?.first?.opacity, 0)
        let closed = try XCTUnwrap(root.sublayers?.last)
        XCTAssertEqual(closed.frame.width, 5, accuracy: 0.01)
        XCTAssertEqual(closed.frame.midX, 145, accuracy: 0.01)
        XCTAssertEqual(closed.animation(forKey: "transform.scale.x")?.duration, 0.26)

        for reduced in [false, true] {
            let result = CALayer()
            DropEditSilk.open(result, box: box, strokes: strokes, scale: 2, reduced: reduced,
                              origin: CACurrentMediaTime())
            let rules = try XCTUnwrap(result.sublayers)
            XCTAssertEqual(rules.count, 2)
            for rule in rules {
                XCTAssertTrue(rule.mask is CAGradientLayer)
                XCTAssertEqual(rule.frame.width, 50)
                let sweep = rule.sublayers?.last?.animation(forKey: "sweep")
                XCTAssertEqual(sweep?.repeatCount, reduced ? nil : 0)
                XCTAssertEqual(sweep?.duration, reduced ? nil : 0.97)
                XCTAssertEqual(rule.animation(forKey: "transform.scale.x")?.duration, reduced ? nil : 0.45)
            }
        }
    }

    func testReplacementRemeasuresOnlyNewWordsAndKeepsFadeWhenReflowed() async throws {
        let editor = Editor()
        let glow = DropEditGlow()
        defer { glow.hide() }
        let old = try editor.target("One two\nthree four.")
        glow.show(old)
        await glow.waitForLayout()
        let full = try XCTUnwrap(glow.panel?.contentView?.layer?.sublayers?.first?.mask)
        XCTAssertEqual(full.sublayers?.count, 2)
        let updated = try editor.target("One five\nthree four. More.")
        await glow.prepareReplacement(old, replacement: updated.text)
        XCTAssertNil(glow.panel)
        glow.finishReplacement(updated)
        await glow.waitForLayout()
        let root = try XCTUnwrap(glow.panel?.contentView?.layer)
        let fade = try XCTUnwrap(root.animation(forKey: "finish")?.beginTime)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertEqual(root.animation(forKey: "finish")?.duration, 0.58)
            let glint = try XCTUnwrap(root.sublayers?.first?.sublayers?.last?.animation(forKey: "sweep"))
            XCTAssertEqual(fade - glint.beginTime, 1.66 - 0.11, accuracy: 0.001)
        }
        XCTAssertEqual(root.sublayers?.map(\.frame.width), [32, 40])
        editor.width = 10
        glow.refreshIfMoved(updated)
        await glow.waitForLayout()
        let moved = try XCTUnwrap(glow.panel?.contentView?.layer)
        XCTAssertEqual(moved.sublayers?.map(\.frame.width), [40, 50])
        XCTAssertEqual(moved.animation(forKey: "finish")?.beginTime, fade)
    }

    func testMissingGeometryAndCancelledHandoffCannotReopenAnOldChange() async throws {
        let editor = Editor()
        let glow = DropEditGlow()
        defer { glow.hide() }
        let old = try editor.target("First.")
        let next = try editor.target("First. Second.")
        await glow.prepareReplacement(old, replacement: next.text)
        glow.hide()
        glow.finishReplacement(next)
        await glow.waitForLayout()
        XCTAssertNil(glow.panel)
        XCTAssertFalse(glow.isTracking)

        glow.show(old)
        glow.finishReplacement(next)
        await glow.waitForLayout()
        XCTAssertTrue(glow.isTracking)
        XCTAssertNotNil(glow.panel)
    }
}
