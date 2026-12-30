import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeInputTests: XCTestCase {
    let sides: [IslandPosition] = [.left, .right, .top, .bottom]

    func testPassiveAgentReplyLeavesTheRecordingWingAndItsSpaceToVoice() {
        for transcript in ["", "Keep listening"] {
            let wing = IslandAgentFlowStore.Wing.recording(transcript: transcript)
            XCTAssertFalse(IslandView.answerOwnsWing(visible: true, wing: wing, mode: .agentVoice))
            XCTAssertTrue(IslandView.answerOwnsWing(visible: true, wing: wing, mode: .dropVoice))
        }
        XCTAssertTrue(IslandView.answerOwnsWing(visible: true, wing: .answerControls, mode: .agentVoice))
        XCTAssertTrue(IslandView.answerOwnsWing(visible: true, wing: .answerControls, mode: .idle))
        XCTAssertFalse(IslandView.answerOwnsWing(visible: false, wing: .acting, mode: .agentProcessing))
        XCTAssertFalse(IslandView.answerOwnsWing(visible: true, wing: .acting, mode: .agentProcessing))
        XCTAssertTrue(IslandView.answerOwnsWing(visible: true, wing: .acting, mode: .dropProcessing))

        let area = CGRect(x: 0, y: 0, width: 1280, height: 800)
        for side in sides {
            let edge = EdgeAnchor(side: side, fraction: 0.5)
            let input = edge.inputLayout(in: area)
            let reply = edge.answerFrame(CGSize(width: EdgeAnchor.answerWidth, height: 180),
                                         in: area, expanded: false, voice: true)
            XCTAssertFalse(reply.intersects(input.ring))
            XCTAssertFalse(reply.intersects(input.strip(width: input.maximumWidth)))
        }
    }

    func testInputFramesShareOneOriginAndAlwaysLeaveRoomForTheRing() {
        for area in [CGRect(x: -1536, y: -320, width: 1440, height: 812),
                     CGRect(x: 1270.5, y: -50.5, width: 1024, height: 600)] {
            for side in sides {
                for step in 0...100 {
                    let anchor = EdgeAnchor(side: side, fraction: CGFloat(step) / 100)
                    let fan = anchor.fanFrame(in: area)
                    let local = EdgeFanLayout(anchor: anchor, slots: [], in: area).input
                    let input = anchor.inputLayout(in: area)
                    XCTAssertEqual(input.ring, local.ring.offsetBy(dx: fan.minX, dy: fan.minY))
                    XCTAssertEqual(input.composer, local.composer.offsetBy(dx: fan.minX, dy: fan.minY))
                    XCTAssertTrue(area.contains(input.ring))
                    XCTAssertEqual(input.maximumWidth, 360)
                    for width: CGFloat in [82, 143.5, 250, 270, 360, 501] {
                        let strip = input.strip(width: width)
                        let drawn = local.strip(width: width).offsetBy(dx: fan.minX, dy: fan.minY)
                        XCTAssertEqual(strip, drawn)
                        XCTAssertTrue(fan.contains(strip))
                        XCTAssertEqual(strip.width, min(ceil(width), input.maximumWidth))
                        let gap = side.horizontal ? abs(input.ring.midY - strip.midY) - (strip.height + input.ring.height) / 2
                                                  : abs(input.ring.midX - strip.midX) - (strip.width + input.ring.width) / 2
                        XCTAssertEqual(gap, 12)
                    }
                }
            }
        }
    }

    func testEdgeComposerCentersTheLineAndKeepsScrolling() throws {
        let panel = IslandAgentComposerPanel()
        defer { panel.close() }
        panel.layoutForTesting(width: 248, height: 36)
        let text = panel.composerTextViewForTesting
        let placeholder = panel.composerPlaceholderForTesting
        let scroll = try XCTUnwrap(text.enclosingScrollView)
        let font = try XCTUnwrap(text.font)
        let height = try XCTUnwrap(text.layoutManager).defaultLineHeight(for: font)
        XCTAssertEqual(scroll.frame.midY, 18)
        XCTAssertEqual(placeholder.frame.midY, scroll.frame.midY, accuracy: 0.5)
        XCTAssertEqual(text.textContainerInset.height + height / 2, 18, accuracy: 1)
        XCTAssertEqual(text.textContainer?.lineFragmentPadding, 0)
        XCTAssertGreaterThanOrEqual(scroll.frame.minX, 12)
        text.string = String(repeating: "Где встретиться? ", count: 15)
        text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
        text.layoutManager?.ensureLayout(for: try XCTUnwrap(text.textContainer))
        scroll.layoutSubtreeIfNeeded()
        text.scrollRangeToVisible(text.selectedRange())
        XCTAssertGreaterThan(scroll.documentVisibleRect.minX, 0)
        XCTAssertFalse(panel.isVisible || panel.isKeyWindow)
        panel.layoutForTesting(width: 146, height: 30)
        XCTAssertEqual(scroll.frame.minX, 14)
        XCTAssertEqual(text.textContainerInset.height + height / 2, 15, accuracy: 1)
        XCTAssertEqual(panel.contentView?.layer?.cornerRadius, 0)
    }

    func testOnlyOpenCommandsOrAnswersShowASymbolInTheRing() {
        var status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false)
        XCTAssertNil(status.symbol(highlighted: false))
        XCTAssertNil(status.symbol(highlighted: true))
        status.computerStandby = true
        XCTAssertTrue(status.showsFullRing)
        XCTAssertFalse(status.working)
        XCTAssertTrue(status.acceptsTools)
        XCTAssertNil(status.symbol(highlighted: false))
        status.computerStandby = false
        XCTAssertFalse(status.showsFullRing)
        status.drawerOpen = true
        XCTAssertNil(status.symbol(highlighted: false))
        XCTAssertEqual(status.symbol(highlighted: true), "xmark")
        status.command = .calendar
        XCTAssertEqual(status.symbol(highlighted: false), HoverTool.calendar.edgeSymbol(mode: .fast))
        status.voice = .dropVoice
        XCTAssertNil(status.symbol(highlighted: true))
    }

    // The real field lives in a separate AppKit panel. Reparenting that
    // view to a SwiftUI host would give its autoresizing mask a new origin.
    private func capture(_ panel: IslandAgentComposerPanel) throws -> NSImage {
        let view = try XCTUnwrap(panel.contentView)
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        return image
    }

    /// Verify the actual painted tail. The ticker can have a wider canvas
    /// than the clip even when the ideal frame has room for the last glyph.
    private func checkTail(in url: URL, strip: CGRect, area: CGRect) throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)))
        let scale = CGFloat(bitmap.pixelsWide) / area.width
        let end = Int(strip.maxX * scale)
        let y = Int((area.maxY - strip.midY) * scale)
        let radius = Int(10 * scale)
        let last = stride(from: end - 1, through: end - Int(32 * scale), by: -1).first { x in
            (y - radius...y + radius).contains { row in
                guard let c = bitmap.colorAt(x: x, y: row)?.usingColorSpace(.deviceRGB) else { return false }
                return min(c.redComponent, c.greenComponent, c.blueComponent) > 0.7
            }
        }
        let padding = CGFloat(end - 1 - (try XCTUnwrap(last, url.lastPathComponent))) / scale
        XCTAssertTrue((10...18).contains(padding), "\(url.lastPathComponent) tail inset \(padding)")
    }

    func testRenderInputAtAllEdges() async throws {
        guard let directory = FeaturesFixture.renderDirectory else { return }
        let area = CGRect(x: 0, y: 0, width: 510, height: 176)
        for (i, side) in sides.enumerated() {
            let flow = IslandAgentFlowStore(responseStore: AskResponseStore(),
                dropProviderBrand: { i.isMultiple(of: 2) ? .init(systemName: "mic.fill", label: "Dictation") : nil }, agentProviderBrand: { nil })
            try await Task.sleep(for: .milliseconds(50))
            let state = AppState()
            let model = EdgeFanModel()
            let anchor = EdgeAnchor(side: side, fraction: [0.5, 0.5, 0.96, 0.02][i])
            let input = anchor.inputLayout(in: area)
            let field = input.composer
            let editor = IslandAgentComposerPanel()
            editor.layoutForTesting(width: field.width, height: field.height)
            defer { editor.close() }
            let cases = side == .right ? ["agent", "typed", "voice", "plain"] : ["agent", "voice"]
            for name in cases + ["agent-drop"] {
                let dictating = name == "agent-drop"
                let composing = name == "agent" || name == "typed" || dictating
                model.layout = EdgeFanLayout(anchor: anchor, slots: [], in: area,
                                             dropAvoiding: dictating ? [field] : [])
                let frame = model.layout.frame
                flow.agentPhaseChanged(composing ? .textInputActive : .idle)
                if composing && !dictating {
                    model.status.voice = .agentTextInputActive
                    if name == "typed" {
                        let text = editor.composerTextViewForTesting
                        text.string = "Какие встречи запланированы на следующую неделю?"
                        text.didChangeText()
                        text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
                        text.layoutManager?.ensureLayout(for: try XCTUnwrap(text.textContainer))
                        text.scrollRangeToVisible(text.selectedRange())
                        XCTAssertTrue(editor.composerPlaceholderForTesting.isHidden)
                    }
                } else {
                    model.status.voice = .dropVoice
                    flow.dropPhaseChanged(.recording)
                    let prefix = name == "plain" ? "Mixed scripts · مرحبا · " : ""
                    flow.dropTranscriptUpdated(prefix + "Проверяю, что при долгой диктовке хорошо видна последняя буква Щ")
                }
                let editorImage = try capture(editor)
                let view = ZStack(alignment: .topLeading) {
                    LinearGradient(colors: [Color(red: 0.18, green: 0.28, blue: 0.48),
                                            Color(red: 0.44, green: 0.58, blue: 0.83)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    EdgeFanView(model: model, flow: flow, meeting: state)
                        .position(x: frame.midX, y: area.height - frame.midY)
                    if composing {
                        Image(nsImage: editorImage).frame(width: field.width, height: field.height)
                            .position(x: field.midX, y: area.height - field.midY)
                    }
                }
                let url = directory.appendingPathComponent(name + "-" + side.rawValue + ".png")
                try FeaturesFixture.render(view, size: area.size, dark: true, to: url, settle: 0.45)
                if model.status.showsDropStrip {
                    let strip = model.layout.dropSlot ?? input.strip(width: input.maximumWidth)
                    if dictating { XCTAssertFalse(strip.intersects(field)) }
                    try checkTail(in: url, strip: strip, area: area)
                }
                XCTAssertFalse(editor.isVisible || editor.isKeyWindow)
            }
        }
    }
}
