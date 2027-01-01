import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class DropEditScrollTests: XCTestCase {
    private typealias Field = DropEditTarget.Field
    private let recipient = AutoPasteEngine.RememberedTarget(pid: 477, name: "Test")
    private var route: DropEditRequest.Route {
        .init(route: DirectLLMRoute(endpoint: .openAI(apiKey: "test"), model: "test"))
    }

    @MainActor private final class Editor {
        var text = ""
        var selection = NSRange(location: 0, length: 0)
        var focus: Bool? = true
        var readable = true
        var geometryReads = 0
        var top: CGFloat = 120
        var frame = CGRect(x: 100, y: 120, width: 600, height: 120)
        var field: Field {
            Field(selection: { self.readable ? self.selection : nil },
                  count: { self.text.utf16.count },
                  text: { (self.text as NSString).substring(with: $0) },
                  select: { _ in XCTFail("Measuring must not select"); return false },
                  bounds: { range in
                      self.geometryReads += 1
                      guard range.length == 1 else { return nil }
                      return CGRect(x: 100 + CGFloat(range.location % 75) * 8,
                                    y: self.top + CGFloat(range.location / 75) * 24,
                                    width: 8, height: 19)
                  }, focused: { self.focus == true }, readFocus: { self.focus }, frame: { self.frame })
        }
        func paste(_ value: String) {
            text += value
            selection.location = text.utf16.count
        }
    }

    private func offer(_ editor: Editor, session: DropEditSession) async throws -> DropEditTarget {
        let target = try XCTUnwrap(DropEditTarget(recipient: recipient, field: editor.field, text: "Пример 🌍"))
        editor.paste(target.text)
        session.offer(target) { self.route }
        try await wait { session.offersEdit }
        return target
    }

    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }

    func testMissedFocusAndDelayedSelectionRecoverOnlyTheBoundOffer() async throws {
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let target = try await offer(editor, session: session)
        editor.focus = nil
        XCTAssertEqual(target.check(), .unreadable)
        XCTAssertFalse(target.matches())
        try await wait { !session.offersEdit }
        editor.focus = true
        try await wait { session.offersEdit }
        editor.readable = false
        session.begin(recipient: recipient, at: .now)
        try await Task.sleep(for: .milliseconds(170))
        editor.readable = true
        let context = await session.claim()
        XCTAssertEqual(context?.target.text, target.text)
        XCTAssertEqual(context?.target.matches(), true)
        editor.focus = nil
        let recovered = Task { await target.readyForMonitoring() }
        try await Task.sleep(for: .milliseconds(75))
        editor.focus = true
        let ready = await recovered.value
        XCTAssertTrue(ready)
    }

    func testChangedFocusAndExpiredOffersStayRetiredAfterReadingRecovers() async throws {
        for expired in [false, true] {
            let editor = Editor()
            var clock = ContinuousClock.now
            let session = DropEditSession(enabled: { true }, now: { clock })
            defer { session.reset() }
            let target = try await offer(editor, session: session)
            editor.focus = expired ? nil : false
            XCTAssertEqual(target.check(), expired ? .unreadable : .focus)
            try await wait { !session.offersEdit }
            if expired { clock = clock.advanced(by: .milliseconds(10_001)) }
            editor.focus = true
            session.begin(recipient: recipient, at: clock)
            let context = await session.claim()
            XCTAssertNil(context)
        }
    }

    func testActiveWatcherResumesAfterReadGapButStopsOnChangedWords() async throws {
        let editor = Editor()
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        let target = try await offer(editor, session: session)
        session.begin(recipient: recipient, at: .now)
        let context = await session.claim()
        XCTAssertNotNil(context)
        try await wait { editor.geometryReads > 2 }
        editor.readable = false
        try await Task.sleep(for: .milliseconds(200))
        let before = editor.geometryReads
        editor.top += 25
        editor.readable = true
        try await wait { editor.geometryReads > before }
        editor.text = "Замена 🌍"
        XCTAssertEqual(target.check(), .content)
        try await Task.sleep(for: .milliseconds(180))
        let after = editor.geometryReads
        editor.text = target.text
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(editor.geometryReads, after)
    }

    func testParagraphMappingProvesEveryBreakAndRejectsAmbiguousSelections() throws {
        let layout = try XCTUnwrap(Field.Paragraphs(lengths: [4, 3, 2], characters: 11, markers: 9))
        let full = NSRange(location: 0, length: 11)
        let raw = NSRange(location: 0, length: 9)
        XCTAssertEqual(layout.native(full), raw)
        XCTAssertEqual(layout.logical(raw), full)
        XCTAssertEqual(layout.logical(NSRange(location: 9, length: 0)), NSRange(location: 11, length: 0))
        XCTAssertEqual(layout.string(full) { range in
            XCTAssertEqual(range, raw)
            return "А🌍Бтрида"
        }, "А🌍Б\nтри\nда")
        XCTAssertEqual(layout.string(NSRange(location: 10, length: 1)) {
            XCTAssertEqual($0, NSRange(location: 8, length: 1))
            return "а"
        }, "а")
        XCTAssertNil(layout.logical(NSRange(location: 4, length: 0)))
        XCTAssertNil(layout.native(NSRange(location: 4, length: 1)))
        XCTAssertNil(layout.native(NSRange(location: 11, length: 1)))
        XCTAssertNil(layout.string(full) { _ in "short" })
        XCTAssertNil(Field.Paragraphs(lengths: [4, 2, 2], characters: 11, markers: 9))
        XCTAssertNil(Field.Paragraphs(lengths: [4, 3, 2], characters: 11, markers: 10))
        XCTAssertNil(Field.Paragraphs(lengths: [4, 3, 2], characters: 9, markers: 9))
    }

    func testAdjacentNodesRequireExactUTF16AndDrawOnlyInsideTheVerifiedRange() throws {
        let text = "Два\n🌍а"
        let span = NSRange(location: 50, length: text.utf16.count)
        var values = ["🌍а", "Два"]
        func geometry() -> Field.Geometry? {
            Field.fragments(range: span, text: text, available: values.count) { index, part in
                let y: CGFloat = index == 0 ? 144 : 120
                return .init(range: part, text: values[index], bounds: {
                    CGRect(x: 100 + 8 * CGFloat($0.location), y: y + 3, width: 8, height: 19)
                }, block: {
                    .init(rect: CGRect(x: 100, y: y + 3, width: 24, height: 19),
                          paragraph: CGRect(x: 100, y: y, width: 600, height: 24))
                })
            }
        }
        let source = try XCTUnwrap(geometry())
        XCTAssertEqual(source.block?()?.paragraph.height, 48)
        XCTAssertEqual(source.bounds(NSRange(location: 50, length: 1))?.minY, 123)
        XCTAssertEqual(source.bounds(NSRange(location: 56, length: 1))?.minX, 116)
        XCTAssertNil(source.bounds(NSRange(location: 53, length: 1)))
        XCTAssertNil(source.bounds(NSRange(location: 49, length: 2)))
        XCTAssertNil(source.bounds(NSRange(location: 56, length: 2)))
        values[1] = "Три"
        XCTAssertNil(geometry())
        values.removeLast()
        XCTAssertNil(geometry())
    }

    func testCodexScrollPreservesTrackpadPointsAndDiscreteWheelTicks() throws {
        // Construct events in memory only. Never post them to a window.
        for amount: Int32 in [1, -3] {
            for unit: CGScrollEventUnit in [.pixel, .line] {
                let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: unit, wheelCount: 1,
                                               wheel1: amount, wheel2: 0, wheel3: 0))
                let event = try XCTUnwrap(NSEvent(cgEvent: cg))
                let expected = CGFloat(amount) * (unit == .pixel ? 1 : 40)
                XCTAssertEqual(DropEditScroll.distance(event, inCodex: true, viewportHeight: 240),
                               expected, accuracy: 0.01)
            }
        }
    }

    func testCompactCodexLimitsEachDiscreteStepButKeepsPreciseMovement() throws {
        func distance(_ unit: CGScrollEventUnit, _ amount: Int32, _ height: CGFloat) throws -> CGFloat {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: unit, wheelCount: 1,
                                           wheel1: amount, wheel2: 0, wheel3: 0))
            let event = try XCTUnwrap(NSEvent(cgEvent: cg))
            return DropEditScroll.distance(event, inCodex: true, viewportHeight: height)
        }
        XCTAssertEqual(try distance(.line, 1, 30), 30)
        XCTAssertEqual(try distance(.line, -3, 30), -30)
        XCTAssertEqual(try distance(.line, 1, 76), 40)
        XCTAssertEqual(try distance(.line, -3, 76), -76)
        XCTAssertEqual(try distance(.pixel, 120, 30), 120)
        XCTAssertEqual(try distance(.pixel, -160, 30), -160)
    }

    func testDoubleClippingKeepsTheFirstMeasuredBaselineWithFractionalScroll() throws {
        let rect = CGRect(x: 100, y: 120, width: 600, height: 120)
        let scroll = DropEditScroll()
        let rows = (0..<10).map { i in
            DropEditTarget.Line(rect: CGRect(x: 100, y: 0, width: 200, height: 19),
                                local: NSRange(location: 20 * i, length: 20),
                                paragraphRow: i, lineAdvance: 24)
        }
        let both = DropEditTarget.TextBlock(rect: rect, paragraph: rect)
        let initial = scroll.position(rows, in: both)
        XCTAssertEqual(initial.last?.rect.maxY, rect.maxY)
        scroll.move(by: 68.5)
        let middle = scroll.position(rows, in: both)
        XCTAssertEqual(middle[2].rect.minY, 121.5)
        scroll.move(by: 25)
        XCTAssertEqual(scroll.position(rows, in: both)[1].rect.minY, 122.5)
        scroll.move(by: 200)
        XCTAssertEqual(scroll.position(rows, in: both)[0].rect.minY, 122.5)
        scroll.move(by: -300)
        XCTAssertEqual(scroll.position(rows, in: both)[9].rect.maxY, 237.5)
        XCTAssertEqual(rows[0].rect.minY, 0)
    }

    func testCompactCodexFieldKeepsTheLastWordAtItsMeasuredOffset() throws {
        let editor = Editor()
        let sample = "Отправлю новый вариант в пятницу утром. К вечеру давай обсудим, что получилось и какие детали ещё нужно проверить. "
        let text = String(repeating: sample, count: 2).prefix(181).trimmingCharacters(in: .whitespaces) + "."
        let target = try XCTUnwrap(DropEditTarget(recipient: recipient, field: editor.field, text: text))
        editor.paste(text)
        let frame = CGRect(x: 248, y: 150, width: 408, height: 30)
        // Native AX at two reduced zoom levels. The visible DOM ranges
        // agree even though the enclosed text frames differ by one point.
        for size in [CGSize(width: 399, height: 29), CGSize(width: 400, height: 30)] {
            let block = DropEditTarget.TextBlock(rect: CGRect(origin: frame.origin, size: size),
                                                 paragraph: frame, blankLineAdvance: 15, isCodex: true)
            let rows = target.scroll.position(block.lines(for: text), in: block)
            XCTAssertEqual(rows.map(\.local.location), [0, 68, 130])
            XCTAssertEqual(try XCTUnwrap(rows.last).inkRect.width, 297, accuracy: 0.5)
            let suffix = NSRange(location: text.utf16.count - 3, length: 3)
            let stroke = try XCTUnwrap(target.silkStrokes(in: rows, changes: [suffix]).first)
            XCTAssertEqual(stroke.rect.minX - frame.minX, 282.6, accuracy: 0.5)
            XCTAssertEqual(stroke.rect.maxX - frame.minX, 297, accuracy: 0.5)
            XCTAssertTrue(target.matches())
        }
    }

    func testHiddenRowCannotDrawAThirdStrokeAboveTwoVisibleRows() throws {
        let box = CGRect(x: 100, y: 120, width: 408, height: 30)
        let rows = [108.0, 123.0, 138.0].map { CGRect(x: 100, y: $0, width: 305, height: 12) }
        let ink = DropEditGlow.underlineLayer(box: box, lines: rows, reduced: true, finishing: false)
        XCTAssertEqual(ink.mask?.sublayers?.count, 2)
        let strokes = rows.map { DropEditSilk.Stroke(rect: $0, nextTop: nil) }
        let root = CALayer()
        DropEditSilk.open(root, box: box, strokes: strokes, scale: 2, reduced: true, origin: 0)
        XCTAssertEqual(root.sublayers?.count, 2)
        let closing = CALayer()
        closing.addSublayer(ink)
        _ = DropEditSilk.close(closing, box: box, strokes: strokes, scale: 2, reduced: false)
        XCTAssertEqual(closing.sublayers?.dropFirst().count, 2)
    }

    func testLongClippedParagraphPreservesLineBreaksBeyondTheFirstTypesetter() async throws {
        let sample = "Отправлю новый вариант в пятницу утром. К вечеру давай обсудим, что получилось и какие детали ещё нужно проверить. "
        let text = String(repeating: sample, count: 290).prefix(31_999).trimmingCharacters(in: .whitespaces) + "."
        let block = DropEditTarget.TextBlock(rect: CGRect(x: 258, y: 163, width: 850, height: 202),
                                              paragraph: CGRect(x: 258, y: 160, width: 850, height: 205),
                                              blankLineAdvance: 24)
        let rows = await block.fit(text, style: nil)
        // DOM ranges from a 16/24 system-font editor, at both ends of the scroll.
        XCTAssertEqual(text.utf16.count, 32_000)
        XCTAssertEqual(rows.count, 325)
        XCTAssertEqual(rows.first?.local, NSRange(location: 0, length: 97))
        XCTAssertEqual(rows.last?.local, NSRange(location: 31_942, length: 58))
        XCTAssertEqual(try XCTUnwrap(rows.last).inkRect.width, 484, accuracy: 1)
    }

    func testLeadingSpacesStayOutsideInkAfterRestartingTheTypesetter() throws {
        let line = "  Отправлю новый вариант в пятницу утром."
        let text = Array(repeating: line, count: 180).joined(separator: "\n")
        let style = NSAttributedString(string: text, attributes: [
            .init("AXFont"): ["AXFontSize": 16], .kern: 0
        ])
        let width = ceil((line as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 16)]).width)
        let block = DropEditTarget.TextBlock(rect: CGRect(x: 100, y: 123, width: width, height: 117),
                                              paragraph: CGRect(x: 100, y: 120, width: 600, height: 120),
                                              blankLineAdvance: 24)
        let rows = block.lines(for: text, style: style, budget: .milliseconds(200))
        XCTAssertEqual(rows.count, 180)
        let first = try XCTUnwrap(rows.first)
        let last = try XCTUnwrap(rows.last)
        XCTAssertGreaterThan(first.inkRect.minX, first.rect.minX)
        XCTAssertGreaterThan(last.local.location, 4096)
        XCTAssertEqual(last.inkRect.minX, first.inkRect.minX, accuracy: 0.01)
    }

    func testSecondAndThirdDropReuseTheTailMeasuredAtTheOppositeEdge() async throws {
        let editor = Editor()
        editor.frame = CGRect(x: 100, y: 120, width: 950, height: 220)
        let continuation = DropEditTarget.Continuation()
        var field = editor.field
        field.element = AXUIElementCreateApplication(pid_t.max)
        field.blankLineAdvance = { 24 }
        field.bounds = { _ in .zero }
        var ink = CGRect(x: 100, y: 123, width: 946, height: 217)
        field.nestedBounds = { range, _ in
            .init(bounds: { _ in .zero }, block: {
                .init(rect: ink, paragraph: editor.frame)
            }, localStart: range.location)
        }
        let sample = "Отправлю новый вариант в пятницу утром. К вечеру давай обсудим, что получилось и какие детали ещё нужно проверить. "
        let source = String(repeating: sample, count: 36)
        for (length, x) in [(3500, 0.0), (262, 408.16), (209, 691.5)] {
            let start = editor.text.utf16.count
            let part = (start == 0 ? "" : " ") + source.prefix(length - 1).trimmingCharacters(in: .whitespaces) + "."
            let target = try XCTUnwrap(DropEditTarget(recipient: recipient, field: field, text: part,
                                                      continuation: continuation))
            editor.paste(part)
            ink = CGRect(x: 100, y: 123, width: 946, height: 217)
            await target.prepareContinuation()
            ink = CGRect(x: 100, y: 120, width: 946, height: 218)
            let rows = await target.forDisplay().lineRects()
            XCTAssertEqual(rows.count, start == 0 ? 31 : 3)
            XCTAssertEqual(try XCTUnwrap(rows.first).inkRect.minX, editor.frame.minX + x, accuracy: 1)
            XCTAssertEqual(try XCTUnwrap(rows.last).inkRect.maxY, editor.frame.maxY - 2.5, accuracy: 1)
            XCTAssertEqual(target.range.location, start)
            XCTAssertTrue(target.matches())
        }
    }

    func testLongPreciseRangeFindsTheViewportPastRow64AndAfterBackscroll() async throws {
        let editor = Editor()
        let text = String(repeating: "ж", count: 32_000)
        let target = try XCTUnwrap(DropEditTarget(recipient: recipient, field: editor.field, text: text))
        editor.paste(text)
        for row in [300, 150, 0] {
            editor.geometryReads = 0
            editor.top = 120 - CGFloat(row * 24)
            let lines = await target.lineRects()
            let visible = lines.filter { $0.rect.intersects(editor.frame) }
            XCTAssertEqual(visible.count, 5)
            XCTAssertEqual(visible.first?.local.location, row * 75)
            XCTAssertLessThan(editor.geometryReads, 210)
            XCTAssertTrue(target.matches())
        }
    }

    func testFixedFieldReclipsPreciseRowsWithoutMeasuringEveryLetterAgain() async throws {
        let editor = Editor()
        editor.frame.size.height = 48
        let text = String(repeating: "а", count: 225)
        let target = try XCTUnwrap(DropEditTarget(recipient: recipient, field: editor.field, text: text))
        editor.paste(text)
        let glow = DropEditGlow()
        defer { glow.hide() }
        glow.show(target)
        await glow.waitForLayout()
        let panel = try XCTUnwrap(glow.panel)
        for y in [96.0, 108.5, 120] {
            editor.geometryReads = 0
            editor.top = y
            glow.refreshIfMoved(target)
            await glow.waitForLayout()
            XCTAssertTrue(glow.panel === panel)
            XCTAssertLessThan(editor.geometryReads, 30)
            XCTAssertLessThanOrEqual(panel.frame.height, editor.frame.height)
            XCTAssertTrue(target.matches())
        }
    }

    func testThreeIndependentDropsRememberTheTailWhileBothEdgesAreClipped() async throws {
        let editor = Editor()
        let continuation = DropEditTarget.Continuation()
        let sample = "Отправлю новый вариант в пятницу утром. К вечеру давай обсудим, что получилось и какие детали ещё нужно проверить. "
        let element = AXUIElementCreateApplication(pid_t.max)
        var field = editor.field
        field.element = element
        field.blankLineAdvance = { 24 }
        field.bounds = { _ in .zero }
        var ink = CGRect.zero
        field.nestedBounds = { range, _ in
            .init(bounds: { _ in .zero }, block: {
                .init(rect: ink, paragraph: editor.frame)
            }, localStart: range.location)
        }
        var previous = ""
        for (index, length) in [170, 201, 257].enumerated() {
            let words = String(repeating: sample, count: 3).prefix(length - 1).trimmingCharacters(in: .whitespaces)
            let part = (index == 0 ? "" : " ") + words + "."
            let target = try XCTUnwrap(DropEditTarget(recipient: recipient, field: field, text: part,
                                                      continuation: continuation))
            editor.paste(part)
            editor.frame.size.height = index == 0 ? 72 : 120
            ink = index == 0 ? CGRect(x: 100, y: 123, width: 600, height: 67) : editor.frame
            XCTAssertTrue(target.matches())
            target.rememberContinuation()
            let lines = await target.forDisplay().lineRects()
            XCTAssertEqual(lines.count, index == 0 ? 3 : 4)
            XCTAssertEqual(target.range.location, previous.utf16.count)
            XCTAssertEqual(target.text, part)
            XCTAssertEqual(target.previousDictation, part)
            if index > 0 {
                XCTAssertEqual(try XCTUnwrap(lines.last).rect.maxY, editor.frame.maxY, accuracy: 0.5)
                let glow = DropEditGlow()
                defer { glow.hide() }
                glow.show(target)
                await glow.waitForLayout()
                XCTAssertTrue(glow.panel?.isVisible == true)
                target.scroll.move(by: 200)
                ink = CGRect(x: 100, y: 123, width: 600, height: 117)
                glow.refreshIfMoved(target)
                await glow.waitForLayout()
                if index == 2 { XCTAssertFalse(glow.panel?.isVisible == true) }
                target.scroll.move(by: -200)
                ink = CGRect(x: 100, y: 120, width: 600, height: 118)
                glow.refreshIfMoved(target)
                await glow.waitForLayout()
                XCTAssertTrue(glow.panel?.isVisible == true)
                XCTAssertTrue(target.matches())
            }
            previous += part
        }
    }
}
