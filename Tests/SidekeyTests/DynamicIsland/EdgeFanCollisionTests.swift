import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeFanCollisionTests: XCTestCase {
    private let area = CGRect(x: -30000, y: -30000, width: 1440, height: 900)
    private let sides: [IslandPosition] = [.left, .right, .top, .bottom]

    private func withFan(_ check: (EdgeFanPanel) throws -> Void) throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                       dropCleanupBrand: { nil }, agentProviderBrand: { nil })
        let fan = EdgeFanPanel(flow: flow, store: HoverLayoutStore(defaults: defaults), appState: AppState(),
                               placement: EdgeFanPreferences(defaults: defaults))
        fan.companionFrames = { (nil, nil) }
        defer { fan.onLayoutChange = {}; fan.hideFan(); fan.close() }
        try check(fan)
    }

    func testWorkingHoverPublishesButtonsBeforeNotifyOrAnAnswerUsesTheirSpace() throws {
        try withFan { fan in
            for side in sides {
                let edge = EdgeAnchor(side: side, fraction: 0.5)
                var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area,
                    safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
                screen.edge = edge
                for voice: VoiceOrbMode? in [.dropVoice, .dropProcessing, .agentVoice, .googleVoice, nil] {
                    let status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false,
                                               voice: voice, agentWorking: voice == nil)
                    fan.present(anchor: edge, visible: area, status: status)
                    var published = EdgePopupLayout(anchor: edge, voice: voice != nil)
                    func notify() -> CGRect {
                        IslandFrameLayout.notificationPanelFrame(on: screen, pillWidth: 238, companions: published)
                    }
                    let resting = notify()
                    var existingNotice = resting
                    fan.onLayoutChange = { [unowned fan] in
                        published.expanded = fan.isExpanded
                        published.expandedBounds = fan.isExpanded ? fan.menuBounds : nil
                        existingNotice = notify()
                    }
                    for shortcut in [false, true] {
                        fan.openFan(at: edge.orbCenter(in: area), fromShortcut: shortcut)
                        XCTAssertTrue(fan.isExpanded)
                        XCTAssertEqual(fan.canBecomeKey, shortcut, "Hover must leave the dictation target focused")
                        XCTAssertEqual(published.expandedBounds, fan.menuBounds)
                        XCTAssertEqual(existingNotice, notify(), "Notify must fit both before and after opening Edge")
                        let answer = edge.answerFrame(CGSize(width: 292, height: 180), in: area,
                            expanded: published.expanded, voice: published.voice, expandedBounds: published.expandedBounds)
                        for target in fan.currentLayout.targets {
                            let rect = fan.convertToScreen(fan.currentLayout.rect(target, open: true, magnified: true))
                            XCTAssertTrue(fan.menuBounds.contains(rect))
                            XCTAssertFalse(rect.intersects(existingNotice))
                            XCTAssertFalse(rect.intersects(edge.answerFootprint(answer)))
                        }
                        if shortcut {
                            let host = try XCTUnwrap(fan.contentView as? NSHostingView<EdgeFanView>)
                            host.rootView.model.editQuery("zzzzqqq")
                            let empty = fan.convertToScreen(try XCTUnwrap(fan.currentLayout.emptyResult))
                            XCTAssertTrue(fan.menuBounds.contains(empty))
                            XCTAssertFalse(empty.intersects(existingNotice))
                            fan.openFromShortcut()
                        } else {
                            _ = fan.route(.zero)
                        }
                        XCTAssertFalse(fan.isExpanded)
                        XCTAssertNil(published.expandedBounds)
                        XCTAssertEqual(existingNotice, resting)
                    }
                }
            }
        }
    }

    func testFirstAnswerPlacementUsesTheIncomingDropStripInBothTranslationOrders() throws {
        try withFan { fan in
            let idle = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false, closesAnswer: true)
            var drop = idle
            drop.voice = .dropVoice
            for side in sides {
                let edge = EdgeAnchor(side: side, fraction: 0.5)
                let input = edge.inputLayout(in: area)
                let normal = input.strip(width: input.maximumWidth)
                for mode in [EdgeTranslationLayout.Mode.text, .subtitles] {
                    let size = mode == .text ? EdgeTranslationLayout.editorSize
                        : EdgeTranslationLayout.captionSize(setup: false)
                    let margin = mode == .text ? 0 : SubtitleOverlayFrame.margin
                    for dropFirst in [false, true] {
                        fan.dropObstacles = []
                        fan.present(anchor: edge, visible: area, status: dropFirst ? drop : idle)
                        let translation = EdgeTranslationLayout.frame(for: mode, proposed: CGRect(origin: .zero, size: size),
                            in: area, anchor: edge, other: nil, occupied: dropFirst ? [normal] : [])
                            .insetBy(dx: margin, dy: margin)
                        XCTAssertNil(fan.currentLayout.dropSlot)
                        // IslandPanel positions the answer before presenting the new fan.
                        let slot = drop.dropSlot(at: edge, in: area, avoiding: [translation])
                        if !dropFirst { XCTAssertNotNil(slot) }
                        let answer = edge.answerFrame(CGSize(width: 292, height: 180), in: area,
                            expanded: false, voice: true, occupied: [translation], dropSlot: slot)
                        fan.dropObstacles = [translation]
                        fan.present(anchor: edge, visible: area, status: drop)
                        XCTAssertEqual(fan.currentLayout.dropSlot, slot)
                        let actual = fan.currentLayout.input
                        let strip = fan.convertToScreen(actual.strip(width: actual.maximumWidth))
                        XCTAssertEqual(strip, slot ?? normal)
                        XCTAssertFalse(strip.intersects(translation))
                        XCTAssertFalse(edge.answerFootprint(answer).intersects(strip))
                        XCTAssertFalse(edge.answerFootprint(answer).intersects(translation))
                        XCTAssertNil(idle.dropSlot(at: edge, in: area, avoiding: [translation]))
                    }
                }
            }
        }
    }
}
