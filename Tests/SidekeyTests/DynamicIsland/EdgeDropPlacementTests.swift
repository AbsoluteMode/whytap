import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class EdgeDropPlacementTests: XCTestCase {
    func testDropBesideAgentPreservesTheEditorThroughInsertion() throws {
        let suite = "edge-drop-composer-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let area = CGRect(x: -20000, y: -20000, width: 1440, height: 900)
        let edge = EdgeAnchor(side: .left, fraction: 0.84)
        let input = edge.inputLayout(in: area)
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        dropCleanupBrand: { nil }, agentProviderBrand: { nil })
        flow.agentPhaseChanged(.textInputActive)
        let fan = EdgeFanPanel(flow: flow, store: HoverLayoutStore(defaults: defaults), appState: AppState())
        let composer = IslandAgentComposerPanel()
        defer { composer.close(); fan.hideFan(); fan.close() }
        let typing = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, voice: .agentTextInputActive)
        fan.present(anchor: edge, visible: area, status: typing)
        composer.onLayoutChange = { [weak composer] in fan.dropObstacles = composer?.occupiedFrames ?? [] }
        composer.show(frame: input.composer, ring: input.ring, visibleArea: area,
                      submitFiles: { _, _ in XCTFail("Unexpected submission") },
                      submit: { _ in XCTFail("Unexpected submission") }, cancel: {})
        let editor = composer.composerTextViewForTesting
        XCTAssertTrue(composer.makeFirstResponder(editor))
        editor.string = "Meet today"
        let selection = NSRange(location: 5, length: 5)
        editor.setSelectedRange(selection)
        let target = try XCTUnwrap(DropLocalEditor(focusedIn: composer, isPresented: { $0.isVisible }))
        let field = composer.frame
        XCTAssertEqual(fan.dropObstacles, [field])
        var slot: CGRect?
        for phase in [AppPhase.recording, .transcribing, .verifying, .finishing, .inserting] {
            flow.dropPhaseChanged(phase)
            let mode = IslandState.from(phase: phase, agentPhase: .textInputActive)
                .orbMode(phase: phase, agentPhase: .textInputActive)
            fan.present(anchor: edge, visible: area, status: EdgeFanStatus(
                permitsHover: true, recording: false, dimmed: false, voice: mode, composing: true))
            for shortcut in [false, true] {
                fan.openFan(at: edge.orbCenter(in: area), fromShortcut: shortcut)
                XCTAssertFalse(fan.isExpanded)
            }
            let placed = try XCTUnwrap(fan.currentLayout.dropSlot)
            if let slot { XCTAssertEqual(placed, slot) }
            slot = placed
            XCTAssertFalse(placed.intersects(field))
            XCTAssertEqual(flow.wing, .composing)
            XCTAssertEqual(composer.frame, field)
            XCTAssertTrue(composer.firstResponder === editor)
            XCTAssertEqual(editor.selectedRange(), selection)
            XCTAssertFalse(fan.canBecomeKey)
        }
        XCTAssertTrue(target.insert("tomorrow"))
        XCTAssertEqual(editor.string, "Meet tomorrow")
        flow.dropPhaseChanged(.idle)
        fan.present(anchor: edge, visible: area, status: typing)
        XCTAssertNil(fan.currentLayout.dropSlot)
        composer.hide()
        XCTAssertTrue(fan.dropObstacles.isEmpty)
    }

    func testDropAndNotificationClearTheComposerAndPreviewsOnEveryEdge() throws {
        let area = CGRect(x: -1280.5, y: 32.5, width: 1280, height: 720)
        for side in [IslandPosition.left, .right, .top, .bottom] {
            for fraction: CGFloat in [0, 0.5, 0.84, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let input = edge.inputLayout(in: area)
                let field = AgentAttachmentStrip.adjustedField(input.composer, in: area)
                let previews = AgentAttachmentStrip.placement(width: field.width, field: field,
                                                              ring: input.ring, in: area)
                for occupied in [[input.composer], [field, previews]] {
                    let fan = EdgeFanLayout(anchor: edge, slots: [], in: area, dropAvoiding: occupied)
                    let slot = try XCTUnwrap(fan.dropSlot)
                    let cluster = EdgePopupLayout(anchor: edge, voice: true, occupied: occupied, dropSlot: slot)
                    let notice = cluster.place(CGSize(width: 248, height: 52), in: area)
                    XCTAssertTrue(area.contains(slot))
                    XCTAssertTrue(fan.frame.contains(slot))
                    XCTAssertFalse(slot.intersects(input.ring))
                    XCTAssertFalse(occupied.contains(where: slot.intersects))
                    XCTAssertFalse((occupied + [slot, input.ring]).contains(where: notice.intersects))
                    for width: CGFloat in [118, 360] {
                        let strip = fan.input.strip(width: width).offsetBy(dx: fan.frame.minX, dy: fan.frame.minY)
                        XCTAssertTrue(slot.contains(strip))
                    }
                }
            }
        }
    }

    func testBothOpeningOrdersReserveTheActualReadoutAtEveryEdge() {
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 800, height: 560),
                     CGSize(width: 540, height: 600)] {
            let area = CGRect(origin: CGPoint(x: -1500.5, y: 120.5), size: size)
            for side in [IslandPosition.left, .right, .top, .bottom] {
                for fraction: CGFloat in [0, 0.25, 0.47, 0.5, 0.75, 1] {
                    let anchor = EdgeAnchor(side: side, fraction: fraction)
                    let input = anchor.inputLayout(in: area)
                    let normal = input.strip(width: input.maximumWidth)
                    for dropFirst in [false, true] {
                        let occupied = dropFirst ? [normal] : []
                        let editor = EdgeTranslationLayout.frame(for: .text,
                            proposed: CGRect(origin: .zero, size: EdgeTranslationLayout.editorSize),
                            in: area, anchor: anchor, other: nil, occupied: occupied)
                        let captions = EdgeTranslationLayout.frame(for: .subtitles,
                            proposed: CGRect(origin: .zero, size: EdgeTranslationLayout.captionSize(setup: false)),
                            in: area, anchor: anchor, other: editor, occupied: occupied)
                        let margin = SubtitleOverlayFrame.margin
                        let glass = captions.insetBy(dx: margin, dy: margin)
                        for panels in [[editor], [editor, glass]] {
                            let fan = EdgeFanLayout(anchor: anchor, slots: [], in: area, dropAvoiding: panels)
                            let cluster = EdgePopupLayout(anchor: anchor, voice: true, occupied: panels,
                                                          dropSlot: fan.dropSlot)
                            let slot = cluster.voiceFrame(in: area)
                            let context = "\(size) \(anchor) Drop first \(dropFirst) \(panels)"
                            XCTAssertTrue(area.contains(fan.frame), context)
                            XCTAssertTrue(fan.frame.contains(slot), context)
                            XCTAssertFalse(slot.intersects(input.ring), context)
                            XCTAssertFalse(panels.contains(where: slot.intersects), context)
                            XCTAssertEqual(fan.input.ring.offsetBy(dx: fan.frame.minX, dy: fan.frame.minY), input.ring)
                            if dropFirst { XCTAssertEqual(slot, normal, context) }
                            for width: CGFloat in [82, 152.5, 302, 500] {
                                let strip = fan.input.strip(width: width)
                                    .offsetBy(dx: fan.frame.minX, dy: fan.frame.minY)
                                XCTAssertTrue(slot.contains(strip), context)
                                XCTAssertEqual(strip.width, min(ceil(width), slot.width))
                            }
                        }
                    }
                }
            }
        }
    }

    func testTallEditorUsesTheRemainingWidthAndReservesItForOtherPanels() throws {
        let area = CGRect(x: -800, y: 24, width: 800, height: 560)
        let anchor = EdgeAnchor(side: .right, fraction: 0.5)
        let editor = CGRect(x: -528, y: 34, width: 460, height: 540)
        let layout = EdgeFanLayout(anchor: anchor, slots: [], in: area, dropAvoiding: [editor])
        let slot = try XCTUnwrap(layout.dropSlot)
        XCTAssertFalse(slot.intersects(editor))
        XCTAssertLessThan(slot.width, EdgeInputLayout.limit)
        XCTAssertEqual(slot.width, layout.input.maximumWidth)
        XCTAssertTrue(layout.frame.contains(slot))
        var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area, safeAreaTopInset: 0,
                                            auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        screen.edge = anchor
        let coordinator = EdgePopupCoordinator(screen: { screen }, publish: { _, _ in })
        coordinator.reserveTranslation([editor])
        coordinator.follow(EdgePopupLayout(anchor: anchor, voice: true, dropSlot: slot))
        XCTAssertEqual(coordinator.commandFrames, [slot])
        XCTAssertEqual(coordinator.subtitleObstacles, [slot])
        coordinator.follow(EdgePopupLayout(anchor: anchor))
        XCTAssertTrue(coordinator.commandFrames.isEmpty)
        XCTAssertTrue(coordinator.subtitleObstacles.isEmpty)
    }

    func testRecordingAndProcessingKeepTheEditorAndSelectionUntilDirectInsertion() async throws {
        let suite = "edge-drop-translate-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let board = NSPasteboard(name: .init(suite))
        defer { defaults.removePersistentDomain(forName: suite); board.releaseGlobally() }
        let area = CGRect(x: -20000, y: -20000, width: 800, height: 560)
        let edge = EdgeAnchor(side: .top, fraction: 0.47)
        let controller = TranslationWindowController(defaults: defaults, pasteboard: board,
                                                      openSettings: { _ in }, activityChanged: { _ in })
        controller.monitorGlobalMouse = { _, _ in nil }
        controller.edgePanels.anchorOverride = { edge }
        controller.displays = { [.init(id: "test", frame: area)] }
        controller.islandScreen = { area }
        controller.show(.text)
        defer { controller.dismiss(.text) }
        let editor = try XCTUnwrap(controller.presentation.inputEditor)
        editor.insertText("Meet today", replacementRange: NSRange(location: NSNotFound, length: 0))
        let selection = NSRange(location: 5, length: 5)
        editor.setSelectedRange(selection)
        let target = try XCTUnwrap(DropLocalEditor(focusedIn: controller.textPanel, isPresented: { _ in true }))
        let palette = controller.textPanel.frame
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        dropCleanupBrand: { nil }, agentProviderBrand: { nil })
        let fan = EdgeFanPanel(flow: flow, store: HoverLayoutStore(defaults: defaults), appState: AppState())
        defer { fan.hideFan(); fan.close() }
        fan.dropObstacles = EdgePopupCoordinator.shared.translationFrames
        XCTAssertEqual(fan.dropObstacles, [palette])
        let rest = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, command: .translate)
        fan.present(anchor: edge, visible: area, status: rest)
        let initial = fan.currentLayout
        var slot: CGRect?
        for phase in [AppPhase.recording, .transcribing, .verifying, .finishing, .inserting] {
            flow.dropPhaseChanged(phase)
            let mode = IslandState.from(phase: phase, agentPhase: .idle).orbMode(phase: phase, agentPhase: .idle)
            let status = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, voice: mode)
            fan.present(anchor: edge, visible: area, status: status)
            let placed = try XCTUnwrap(fan.currentLayout.dropSlot)
            if let slot { XCTAssertEqual(placed, slot) }
            slot = placed
            XCTAssertTrue(fan.frame.contains(placed))
            XCTAssertFalse(placed.intersects(palette))
            XCTAssertFalse(fan.canBecomeKey)
            XCTAssertEqual(controller.textPanel.frame, palette)
            XCTAssertTrue(controller.textPanel.firstResponder === editor)
            XCTAssertEqual(editor.selectedRange(), selection)
        }
        fan.dropObstacles = []
        XCTAssertNil(fan.currentLayout.dropSlot)
        fan.dropObstacles = [palette]
        XCTAssertEqual(fan.currentLayout.dropSlot, slot)
        XCTAssertEqual(flow.dropFace.wing, .hidden)
        XCTAssertTrue(target.insert("tomorrow"))
        XCTAssertEqual(controller.text.input, "Meet tomorrow")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 13, length: 0))
        flow.dropPhaseChanged(.idle)
        fan.present(anchor: edge, visible: area, status: rest)
        XCTAssertEqual(fan.currentLayout, initial)
    }
}
