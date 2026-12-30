import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class EdgeCompanionCollisionTests: XCTestCase {
    private let area = CGRect(x: -30000, y: -30000, width: 1440, height: 900)

    private func screen(_ side: IslandPosition) -> IslandScreenDescriptor {
        var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area,
                                           safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        screen.edge = EdgeAnchor(side: side, fraction: 0.5)
        return screen
    }

    func testOnboardingHintOccupiesItsPaintedFrameOnEveryEdge() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = EdgeFanPreferences(defaults: defaults)
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                       dropCleanupBrand: { nil }, agentProviderBrand: { nil })
        let fan = EdgeFanPanel(flow: flow, store: HoverLayoutStore(defaults: defaults),
                               appState: AppState(), placement: preferences)
        fan.companionFrames = { (nil, nil) }
        defer { fan.hideFan(); fan.close() }
        for side in [IslandPosition.left, .right, .top, .bottom] {
            let display = screen(side)
            var status = EdgeFanStatus(permitsHover: true, recording: true, dimmed: false)
            fan.present(anchor: display.edge, visible: area, status: status)
            XCTAssertNil(fan.onboardingHintBounds)
            preferences.showsOnboardingHint = true
            let hint = try XCTUnwrap(fan.onboardingHintBounds)
            let center = OnboardingEdgeHint.center(in: fan.currentLayout)
            XCTAssertEqual(hint, CGRect(x: fan.frame.minX + center.x - 38, y: fan.frame.maxY - center.y - 15,
                                        width: 76, height: 30))
            let layout = EdgePopupLayout(anchor: display.edge, occupied: [hint])
            let placement = EdgeReadoutPlacement(.init(mode: .smart, elapsed: "00:59"), layout: layout, area: area)
            let notify = IslandFrameLayout.notificationPanelFrame(on: display, companions: placement.reserved)
            let readout = try XCTUnwrap(placement.status(in: area, avoiding: notify))
            for frame in [try XCTUnwrap(placement.meeting), notify, readout] {
                XCTAssertFalse(frame.intersects(hint))
            }
            status.indicatorOnly = true
            fan.present(anchor: display.edge, visible: area, status: status)
            XCTAssertNil(fan.onboardingHintBounds)
            preferences.showsOnboardingHint = false
        }
    }

    func testCaptionArrowYieldsToEachReadoutAndReturnsAfterDismissal() throws {
        let display = screen(.right)
        let popups = EdgePopupCoordinator(screen: { display }, publish: { _, _ in })
        let layout = EdgePopupLayout(anchor: display.edge, answerRing: true)
        popups.follow(layout)
        let meeting = EdgeReadoutPlacement(.init(elapsed: "00:59"), layout: layout, area: area)
        let mode = EdgeReadoutPlacement(.init(mode: .fast), layout: layout, area: area)
        let notify = IslandFrameLayout.notificationPanelFrame(on: display, companions: layout)
        for card in [notify, try XCTUnwrap(meeting.meeting), try XCTUnwrap(mode.status(in: area, avoiding: nil))] {
            let caption = CGRect(x: card.minX - 482, y: card.minY - 24, width: 480, height: 176)
            popups.reserveTranslation([caption.insetBy(dx: 10, dy: 10)])
            func outside() -> CGRect? {
                SubtitleReturnLayout.outside(panel: caption, visible: area, occupied: popups.subtitleObstacles)
            }
            let arrow = try XCTUnwrap(outside())
            XCTAssertTrue(card.contains(arrow))
            popups.reserveSubtitleArrow(arrow)
            XCTAssertTrue(popups.previewObstacles.contains(arrow))
            XCTAssertEqual(outside(), arrow, "The arrow must never displace itself")
            popups.reserveFeedback([card])
            XCTAssertNil(outside())
            popups.reserveSubtitleArrow(nil)
            popups.reserveFeedback([])
            XCTAssertEqual(outside(), arrow)
        }
    }

    func testStatusExitCannotPaintOverANewTimerAndNoSpaceDefersFeedback() throws {
        let edge = screen(.left).edge
        let layout = EdgePopupLayout(anchor: edge)
        let mode = EdgeReadoutPlacement(.init(mode: .smart), layout: layout, area: area)
        let frame = try XCTUnwrap(mode.status(in: area, avoiding: nil))
        let path = EdgeFeedbackPanel.travelFrame(for: frame, from: .left)
        XCTAssertTrue(mode.isClear(path, in: area, avoiding: nil), "Preserve the slide beside the idle light")
        let timer = EdgeReadoutPlacement(.init(elapsed: "01:09"), layout: layout, area: area)
        XCTAssertFalse(timer.isClear(path, in: area, avoiding: nil))
        XCTAssertFalse(mode.isClear(path, in: area, avoiding: frame))
        let full = EdgeReadoutPlacement(.init(mode: .fast), layout: EdgePopupLayout(anchor: edge, occupied: [area]),
                                        area: area)
        XCTAssertNil(full.fitting(frame, in: area, avoiding: nil))
        XCTAssertEqual(mode.fitting(frame, in: area, avoiding: nil), frame)
    }

    func testAdaptiveReleasesItsSlotOnlyAfterOrderOut() throws {
        let display = screen(.left)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let feature = AdaptiveDictation(dependencies: .init(defaults: defaults, vocabulary: VocabularyCache(defaults: defaults),
                                                            watcher: .init(fields: AXAdaptiveFieldAccess())))
        weak var chip: AdaptiveDictationPanel?
        var releasedWhileVisible: Bool?
        let popups = EdgePopupCoordinator(screen: { display }, publish: { layout, _ in
            if layout == nil { releasedWhileVisible = chip?.isVisible }
        })
        let panel = AdaptiveDictationPanel(feature: feature, popups: popups, keys: .init(start: { _ in }, stop: {}))
        chip = panel
        defer { panel.orderOut(nil); panel.close() }
        // The feature's initial empty selection arrives on the next main
        // queue turn. It dismisses this temporary chip without a real take.
        XCTAssertTrue(panel.fill(question: .vocabAdd(term: "Whytap"), saved: nil))
        panel.orderFrontRegardless()
        let deadline = Date(timeIntervalSinceNow: 2)
        while releasedWhileVisible == nil && Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertEqual(releasedWhileVisible, false)
    }
}
