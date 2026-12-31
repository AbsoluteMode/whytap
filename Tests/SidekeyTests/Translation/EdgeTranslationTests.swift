import AppKit
import XCTest
@testable import Sidekey

extension EdgeAnchor {
    @MainActor func renderedCommandRing(in area: CGRect) -> CGRect {
        let fan = EdgeFanLayout(anchor: self, slots: [], in: area)
        return fan.rect(.orb, open: true).offsetBy(dx: fan.frame.minX, dy: fan.frame.minY)
    }
}

@MainActor
final class EdgeTranslationTests: XCTestCase {
    func testEdgeAnswerLeavesAFullLineWhenResizedToTheIdleHeight() {
        var layout = TranslationPaletteLayout()
        XCTAssertEqual(layout.idealHeight, 48 + 8 + 48)
        layout.resultHeight = 24 * 5 + 2 * layout.outputInset
        for height in stride(from: EdgeTranslationLayout.editorSize.height, through: 180, by: 1) {
            let input = layout.editorHeight(in: height) + 2 * layout.inputInset
            let padding = 2 * layout.visibleOutputInset(in: height) + layout.resultInset(in: height)
            XCTAssertGreaterThanOrEqual(height - input - layout.rowGap - padding, 24)
        }
    }

    func testBothOrdersAlongEveryEdgeAndNearCorners() {
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 1024, height: 640),
                     CGSize(width: 800, height: 560)] {
            let area = CGRect(origin: CGPoint(x: -1584, y: 128), size: size)
            for side in [IslandPosition.left, .right, .bottom, .top] {
                for fraction: CGFloat in [0, 0.1, 0.5, 0.9, 1] {
                    let anchor = EdgeAnchor(side: side, fraction: fraction)
                    let ring = anchor.renderedCommandRing(in: area)
                    for first in TranslationWindowController.Mode.allCases {
                        var other: CGRect?
                        for mode in [first, first == .text ? .subtitles : .text] {
                            let size = mode == .text ? EdgeTranslationLayout.editorSize
                                : EdgeTranslationLayout.captionSize(setup: false)
                            let frame = EdgeTranslationLayout.frame(for: mode,
                                proposed: CGRect(origin: .zero, size: size), in: area,
                                anchor: anchor, other: other)
                            XCTAssertTrue(area.contains(frame))
                            XCTAssertFalse(frame.intersects(ring))
                            if other == nil {
                                let margin = mode == .subtitles ? SubtitleOverlayFrame.margin : 0
                                let visible = frame.insetBy(dx: margin, dy: margin)
                                let gap: CGFloat = switch side {
                                case .left: visible.minX - ring.maxX
                                case .right: ring.minX - visible.maxX
                                case .top: ring.minY - visible.maxY
                                case .bottom: visible.minY - ring.maxY
                                }
                                XCTAssertEqual(gap, 12)
                            }
                            XCTAssertEqual(frame.size, size)
                            if let other {
                                XCTAssertFalse(other.intersects(frame))
                                if side == .left || side == .right {
                                    let glass = mode == .text ? other.insetBy(dx: 10, dy: 10) : frame.insetBy(dx: 10, dy: 10)
                                    let editor = mode == .text ? frame : other
                                    XCTAssertEqual(side == .left ? glass.minX : glass.maxX,
                                                   side == .left ? editor.minX : editor.maxX)
                                }
                            }
                            other = frame
                        }
                    }
                }
            }
        }
    }

    func testLongEditorUsesFreeHeightAndLeavesSavedPanelUntouched() {
        let area = CGRect(x: 0, y: 0, width: 1024, height: 600)
        let anchor = EdgeAnchor(side: .right, fraction: 0.5)
        let saved = CGRect(x: 200, y: 12, width: 760, height: 222)
        let panel = EdgeTranslationLayout.frame(for: .subtitles, proposed: saved, in: area,
                                                anchor: anchor, other: nil, restored: true)
        XCTAssertEqual(panel, saved)
        let long = CGRect(x: 0, y: 0, width: 560, height: 556)
        let editor = EdgeTranslationLayout.frame(for: .text, proposed: long, in: area,
                                                  anchor: anchor, other: panel)
        XCTAssertTrue(area.contains(editor))
        XCTAssertEqual(editor.width, long.width)
        XCTAssertGreaterThanOrEqual(editor.height, 120)
        XCTAssertLessThan(editor.height, long.height)
        XCTAssertFalse(editor.intersects(panel))
        let command = CGRect(x: 460, y: 200, width: 420, height: 200)
        let free = EdgeTranslationLayout.frame(for: .text, proposed: long, in: area, anchor: anchor,
                                               other: nil, occupied: [command])
        XCTAssertFalse(free.intersects(command))
    }

    func testEdgeMovesAroundManualFramesWithoutResettingTheEditor() async throws {
        let suite = "edge-translation-manual-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let board = NSPasteboard(name: .init(suite))
        defer { defaults.removePersistentDomain(forName: suite); board.releaseGlobally() }
        let controller = TranslationWindowController(defaults: defaults, pasteboard: board,
                                                      openSettings: { _ in }, activityChanged: { _ in })
        let area = CGRect(x: -20000, y: -20000, width: 1440, height: 900)
        var anchor = EdgeAnchor(side: .right, fraction: 0.47)
        controller.monitorGlobalMouse = { _, _ in nil }
        controller.edgePanels.anchorOverride = { anchor }
        controller.displays = { [.init(id: "test", frame: area)] }
        controller.islandScreen = { area }
        controller.show(.text)
        defer { controller.dismiss(.text); controller.dismiss(.subtitles) }
        let panel = controller.textPanel
        let overlapping = CGRect(x: area.maxX - 580, y: area.midY - 100, width: 520, height: 160)
        SubtitleOverlayFrame.save(overlapping, among: controller.displays(), to: defaults)
        XCTAssertTrue(panel.frame.intersects(overlapping))
        controller.show(.subtitles)
        XCTAssertEqual(controller.subtitlePanel.frame, overlapping)
        XCTAssertFalse(panel.frame.intersects(overlapping))
        controller.dismiss(.subtitles)
        panel.setFrameOrigin(CGPoint(x: area.minX + 200, y: area.minY + 140))
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: panel))
        let manual = panel.frame
        let saved = CGRect(x: area.minX + 680, y: area.minY + 450, width: 520, height: 160)
        SubtitleOverlayFrame.save(saved, among: controller.displays(), to: defaults)
        controller.show(.subtitles)
        for side in [IslandPosition.left, .right, .top, .bottom] {
            anchor = EdgeAnchor(side: side, fraction: 0.5)
            controller.refreshEdgeLayout()
            XCTAssertEqual(panel.frame, manual)
            XCTAssertEqual(controller.subtitlePanel.frame, saved)
        }
    }

    func testTranslateAcceptsTheFirstKeyOnOpenAndReopenWithoutWaitingForAnimation() async throws {
        let suite = "edge-translate-focus-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let board = NSPasteboard(name: .init(suite))
        defer { defaults.removePersistentDomain(forName: suite); board.releaseGlobally() }
        let text = TextTranslationModel(makeService: { FixtureTranslator() })
        let controller = TranslationWindowController(textModel: text, defaults: defaults, pasteboard: board,
                                                      openSettings: { _ in }, activityChanged: { _ in })
        let area = CGRect(x: -20000, y: -20000, width: 1152, height: 720)
        controller.monitorGlobalMouse = { _, _ in nil }
        controller.edgePanels.anchorOverride = { EdgeAnchor(side: .right, fraction: 0.5) }
        controller.displays = { [.init(id: "test", frame: area)] }
        controller.islandScreen = { area }
        let panel = controller.textPanel
        defer { controller.dismiss(.text) }
        for expected in ["a", "aa"] {
            controller.toggle(.text)
            let editor = try XCTUnwrap(controller.presentation.inputEditor)
            XCTAssertTrue(panel.firstResponder === editor)
            XCTAssertEqual(panel.animationBehavior, .none)
            XCTAssertNil(panel.contentView?.layer?.animation(forKey: "edgeTranslationEntrance"))
            XCTAssertEqual(EdgeTranslationRing.shared.command, .translate)
            let frame = panel.frame
            let firstKey = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
            panel.sendEvent(firstKey)
            XCTAssertEqual(controller.text.input, expected)
            // No pending SwiftUI task should take focus back after the user moves away.
            XCTAssertTrue(panel.makeFirstResponder(nil))
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertFalse(panel.firstResponder === editor)
            XCTAssertEqual(panel.frame, frame)
            controller.toggle(.text)
        }

        controller.show(.text)
        await text.translate()?.value
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(text.result.isEmpty)
        XCTAssertTrue(panel.makeFirstResponder(nil))
        controller.dismiss(.text)
        controller.show(.text)
        let editor = try XCTUnwrap(controller.presentation.inputEditor)
        XCTAssertTrue(panel.firstResponder === editor)
        XCTAssertEqual(editor.string, "aa")
    }

    func testEdgeStartAndRingCloseKeepSpeechAndEditorIndependent() async throws {
        let suite = "edge-translation-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let audio = FixtureSubtitleAudio()
        let speech = FixtureSubtitleUpstream()
        let model = LiveSubtitleModel(makeAudio: { audio }, openTranslator: { _, _ in speech })
        let text = TextTranslationModel(makeService: { FixtureTranslator() })
        let controller = TranslationWindowController(textModel: text, subtitleModel: model, defaults: defaults,
                                                      openSettings: { _ in }, activityChanged: { _ in })
        let area = CGRect(x: -20000, y: -20000, width: 1152, height: 720)
        var anchor = EdgeAnchor(side: .right, fraction: 0.5)
        controller.monitorGlobalMouse = { _, _ in nil }
        controller.edgePanels.anchorOverride = { anchor }
        controller.displays = { [.init(id: "test", frame: area)] }
        controller.islandScreen = { area }
        let ring = EdgeTranslationRing.shared
        defer { controller.dismiss(.text); controller.dismiss(.subtitles) }
        controller.show(.subtitles)
        XCTAssertEqual(ring.command, .subtitles)
        XCTAssertEqual(audio.started, 0)
        try await Task.sleep(for: .milliseconds(150))
        controller.subtitlePanel.contentView?.layoutSubtreeIfNeeded()
        let setup = controller.subtitlePanel.frame
        XCTAssertEqual(setup.size, EdgeTranslationLayout.captionSize(setup: true))
        let task = try XCTUnwrap(model.start())
        for _ in 0..<200 where model.phase != .listening { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(model.phase, .listening)
        let live = controller.subtitlePanel.frame
        XCTAssertGreaterThan(live.height, setup.height)
        controller.show(.text)
        XCTAssertEqual(ring.command, .translate)
        XCTAssertEqual(controller.subtitlePanel.frame, live)
        XCTAssertFalse(controller.textPanel.frame.intersects(live))
        XCTAssertFalse(ring.close(.subtitles), "A stale glyph must not stop audio")
        XCTAssertFalse(ring.close(.calendar))
        for side in [IslandPosition.left, .top, .bottom] {
            anchor = EdgeAnchor(side: side, fraction: 0.1)
            controller.refreshEdgeLayout()
            XCTAssertEqual(controller.presentation.edge, anchor)
            XCTAssertEqual(controller.subtitlePresentation.edge, anchor)
            XCTAssertFalse(controller.textPanel.frame.intersects(controller.subtitlePanel.frame))
        }
        let status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false, command: ring.command)
        XCTAssertEqual(status.symbol(highlighted: false), HoverTool.translate.edgeSymbol(mode: .fast))
        XCTAssertEqual(status.symbol(highlighted: true), "xmark")
        XCTAssertTrue(ring.close(.translate))
        XCTAssertEqual(ring.command, .subtitles)
        XCTAssertFalse(controller.textPanel.isVisible)
        XCTAssertTrue(controller.subtitlePanel.isVisible)
        XCTAssertEqual(audio.started, 1)
        XCTAssertEqual(audio.stopped, 0)
        XCTAssertEqual(model.phase, .listening)
        XCTAssertTrue(ring.close(.subtitles))
        XCTAssertNil(ring.command)
        await task.value
        await model.cancel().value
        XCTAssertEqual(audio.stopped, 1)
    }
}
