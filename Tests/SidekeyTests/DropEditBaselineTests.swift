import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class DropEditBaselineTests: XCTestCase {
    // Native AX frames and DOM ranges from Chromium 156 at 80% zoom,
    // system-ui 14px/20px, -0.015em tracking. A sixth row fits the width
    // more closely but puts the middle strokes across the letters.
    func testMeasuredLineAdvanceSurvivesACloserWidthMatch() throws {
        let phrase = "Круглый год на лугу радуют глаз цветы. Рядом плещутся утки."
        let text = Array(repeating: phrase, count: 4).joined(separator: " ")
        let box = CGRect(x: 120, y: 200, width: 288, height: 80)
        let block = DropEditTarget.TextBlock(rect: CGRect(x: 120, y: 201, width: 282, height: 78),
                                              paragraph: box, blankLineAdvance: 16)
        let lines = block.lines(for: text)
        XCTAssertEqual(lines.map(\.local.location), [0, 45, 92, 140, 188])
        XCTAssertEqual(lines.map { NSMaxRange($0.local) }, [44, 91, 139, 187, 239])
        XCTAssertEqual(lines.map(\.rect.maxY), [215, 231, 247, 263, 279])

        let strokes = lines.enumerated().map { i, line in
            DropEditSilk.Stroke(rect: line.rect, nextTop: i + 1 < lines.count ? lines[i + 1].rect.minY : nil)
        }
        for scale: CGFloat in [1, 2] {
            let ink = DropEditGlow.underlineLayer(box: box, lines: lines.map(\.inkRect),
                                                 reduced: false, finishing: false, scale: scale)
            let root = CALayer()
            DropEditSilk.open(root, box: box, strokes: strokes, scale: scale, reduced: false,
                              origin: CACurrentMediaTime())
            let masks = try XCTUnwrap(ink.mask?.sublayers)
            let opening = try XCTUnwrap(root.sublayers)
            XCTAssertEqual(opening.map(\.frame), masks.map(\.frame))
            let closing = CALayer()
            closing.addSublayer(ink)
            _ = DropEditSilk.close(closing, box: box, strokes: strokes, scale: scale, reduced: false)
            let rules = try XCTUnwrap(closing.sublayers).dropFirst()
            XCTAssertEqual(rules.map(\.frame.midY), masks.map(\.frame.midY))
            for (i, mask) in masks.enumerated() {
                let top = box.maxY - mask.frame.maxY
                XCTAssertGreaterThanOrEqual(top, box.minY + CGFloat(i * 16) + 14.5)
                XCTAssertEqual(mask.frame.width, lines[i].inkRect.width, accuracy: 0.01)
            }
        }
    }

    // The editor can finish moving between the last range read and the
    // confirmation of the new text. Keep the letters in the editor.
    func testRemeasuresIfTheRowMovesDuringConfirmation() async throws {
        for replacement in [false, true] {
            let text = "Жду группу у пруда."
            var top = 140
            var caret = 0
            var checks = 0
            let field = DropEditTarget.Field(
                selection: { NSRange(location: caret, length: 0) }, count: { caret },
                text: { _ in
                    checks += 1
                    if checks == 2 { top += 9 }
                    return text
                },
                select: { _ in XCTFail("Drawing must not select text"); return false },
                bounds: { range in
                    CGRect(x: 100 + 8 * range.location, y: top, width: 8 * range.length, height: 19)
                }, focused: { true })
            func target(_ value: String) throws -> DropEditTarget {
                try XCTUnwrap(DropEditTarget(recipient: .init(pid: .max, name: "Synthetic"), field: field, text: value))
            }
            let glow = DropEditGlow()
            defer { glow.hide() }
            let item = try target(text)
            let old = try target("Жду друзей у пруда.")
            caret = text.utf16.count
            if replacement {
                await glow.prepareReplacement(old, replacement: text)
                glow.finishReplacement(item)
            } else {
                glow.show(item)
            }
            await glow.waitForLayout()
            XCTAssertEqual(top, 149)
            let panel = try XCTUnwrap(glow.panel)
            let effect = try XCTUnwrap(panel.contentView?.layer?.sublayers?.first)
            let line = try XCTUnwrap(replacement ? effect : effect.mask?.sublayers?.first)
            let screenTop = try XCTUnwrap(NSScreen.screens.first).frame.maxY
            let strokeTop = screenTop - panel.frame.minY - line.frame.maxY
            XCTAssertGreaterThanOrEqual(strokeTop, CGFloat(top + 19))
            XCTAssertLessThanOrEqual(strokeTop, CGFloat(top + 21))
            XCTAssertEqual(line.frame.width, CGFloat((replacement ? "группу" : text).utf16.count * 8))
        }
    }
}
