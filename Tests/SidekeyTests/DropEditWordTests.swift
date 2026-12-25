import AppKit
import CoreText
import XCTest
@testable import Sidekey

@MainActor
final class DropEditWordTests: XCTestCase {
    private let sample = "В субботу отправимся в короткий поход. Жду вас у отеля Little Hills. "
        + "Оттуда пройдём по тропе до первого моста. Сразу после него выйдем на тропу Hill Trail. "
        + "Тропа ведёт к горному озеру."

    private func target() throws -> DropEditTarget {
        let field = DropEditTarget.Field(
            selection: { NSRange(location: 0, length: 0) }, count: { 0 },
            text: { _ in "" }, select: { _ in XCTFail("No selection changes"); return false },
            bounds: { _ in XCTFail("Use the existing paragraph layout"); return nil },
            focused: { true })
        return try XCTUnwrap(DropEditTarget(recipient: .init(pid: .max, name: "Synthetic"),
                                            field: field, text: sample))
    }

    func testWordInZoomedWebParagraphKeepsFiveWraps() throws {
        // Chromium, system-ui 16px / 24px at 125%, letter-spacing 0.0025em.
        // AX exposes the paragraph only. DOM Range measures the changed word.
        let block = DropEditTarget.TextBlock(rect: CGRect(x: 17, y: 33, width: 396, height: 144),
                                             paragraph: CGRect(x: 17, y: 30, width: 418, height: 150),
                                             blankLineAdvance: 30)
        let lines = block.lines(for: sample)
        XCTAssertEqual(lines.map(\.local.location), [0, 39, 76, 111, 149])
        XCTAssertEqual(lines.map(\.rect.minY), [33, 63, 93, 123, 153])
        let item = try target()
        let diff = DropEditSilkDiff(original: sample.replacingOccurrences(of: "Тропа", with: "Дорога"),
                                    replacement: sample)
        let changed = try XCTUnwrap(item.silkStrokes(in: lines, changes: diff.after).first)
        XCTAssertEqual(changed.rect.minX - 17, 49.04, accuracy: 0.5)
        XCTAssertEqual(changed.rect.maxX - 17, 106.45, accuracy: 0.5)
        XCTAssertEqual(changed.rect.minY, 153)
        XCTAssertNil(changed.nextTop)
        let full = item.silkStrokes(in: lines, changes: [NSRange(location: 0, length: sample.utf16.count)])
        XCTAssertEqual(full.map(\.rect), lines.map(\.inkRect))
    }

    func testAmbiguousFontAndChangedWrapKeepExistingOffsets() throws {
        var transform = CGAffineTransform(scaleX: 1.25, y: 1.25)
        let scaled = CTFontCreateCopyWithAttributes(NSFont.systemFont(ofSize: 16), 0, &transform, nil) as NSFont
        // A native 20 pt editor has the same row height as 16 pt at 125%.
        // Both faces fit these five rows, so retain the existing metrics.
        let frame = DropEditTarget.Line.WordFit(font: scaled, paragraphWidth: 417, inkWidth: 422)
        let starts = [0, 39, 84, 123, 170]
        let lines = starts.map { DropEditTarget.Line(rect: .zero, local: NSRange(location: $0, length: 1)) }
        XCTAssertNil(frame.metrics(for: sample, lines: lines, until: .now.advanced(by: .seconds(1))))
        let different = DropEditTarget.Line.WordFit(font: scaled, paragraphWidth: 418, inkWidth: 396)
        XCTAssertNil(different.metrics(for: sample, lines: lines, until: .now.advanced(by: .seconds(1))))
    }

    func testReportedStyleIsNeverReplaced() {
        let block = DropEditTarget.TextBlock(rect: CGRect(x: 0, y: 3, width: 396, height: 144),
                                             paragraph: CGRect(x: 0, y: 0, width: 418, height: 150),
                                             blankLineAdvance: 30)
        let style = NSAttributedString(string: sample, attributes: [
            NSAttributedString.Key("AXFont"): ["AXFontSize": 21]
        ])
        let lines = block.lines(for: sample, style: style)
        XCTAssertFalse(lines.isEmpty)
        XCTAssertNil(lines.first?.wordFit)
    }
}
