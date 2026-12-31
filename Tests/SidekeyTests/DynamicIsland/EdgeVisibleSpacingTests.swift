import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeVisibleSpacingTests: XCTestCase {
    private let area = CGRect(x: -20000, y: -20000, width: 1440, height: 900)
    private let sides: [IslandPosition] = [.left, .right, .top, .bottom]
    private let pins: [HoverTool] = [.clipboard, .calendar, .notes, .tasks, .settings]

    private func gap(from source: CGRect, to panel: CGRect, on side: IslandPosition) -> CGFloat {
        switch side {
        case .left: panel.minX - source.maxX
        case .right: source.minX - panel.maxX
        case .top: source.minY - panel.maxY
        case .bottom: panel.minY - source.maxY
        }
    }

    func testSecureIconStaysOnAxisThroughHoverAndLabelWrapping() {
        var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area,
            safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        let coordinator = EdgePopupCoordinator(screen: { screen }, publish: { _, _ in })
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        for side in sides {
            for fraction: CGFloat in [0, 0.27, 0.49, 0.5, 0.81, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                screen.edge = edge
                let fan = EdgeFanLayout(anchor: edge, slots: [], in: area)
                let light = fan.rect(.orb, open: false).offsetBy(dx: fan.frame.minX, dy: fan.frame.minY)
                let hint = OnboardingEdgeHint.frame(in: fan).offsetBy(dx: fan.frame.minX, dy: fan.frame.minY)
                XCTAssertEqual(gap(from: light, to: hint, on: side), 12)
                for height: CGFloat in [38, 76] {
                    let full = CGSize(width: 340, height: height)
                    func frame(_ size: CGSize) -> CGRect {
                        coordinator.position(panel, for: .inputBlocker, size: size, expandedSize: full, iconWidth: 38)
                        return panel.frame
                    }
                    let icon = frame(CGSize(width: 38, height: 38))
                    let label = frame(full)
                    XCTAssertTrue(area.contains(label))
                    XCTAssertTrue(label.contains(icon))
                    XCTAssertEqual(gap(from: light, to: icon, on: side), 12)
                    XCTAssertEqual(gap(from: light, to: label, on: side), 12)
                    XCTAssertEqual(edge.opensRight ? label.minX : label.maxX, edge.opensRight ? icon.minX : icon.maxX)
                    if side.horizontal {
                        XCTAssertEqual(icon.midX, max(area.minX + 29, min(area.maxX - 29, light.midX)))
                    } else if fraction > 0 && fraction < 1 {
                        XCTAssertEqual(icon.midY, light.midY)
                    }
                    XCTAssertEqual(icon, frame(icon.size))
                }
            }
        }
        XCTAssertFalse(panel.isVisible)
    }

    func testTypingDoesNotDisplaceManualTasksIntoSpaceReservedOnlyForLiveWords() {
        for side in sides {
            let edge = EdgeAnchor(side: side, fraction: 0.5)
            let input = edge.inputLayout(in: area)
            let field = input.composer
            let tasks = CGRect(x: side == .right ? field.minX - 344 : field.maxX + 34,
                               y: field.midY - 45, width: 310, height: 90)
            for mode: VoiceOrbMode in [.agentTextInputActive, .googleTextInputActive, .dropVoice, .agentVoice] {
                let status = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, voice: mode)
                let slot = status.popupSlot(at: edge, in: area, editor: field, dropSlot: nil)
                let cluster = EdgePopupLayout(anchor: edge, voice: true, dropSlot: slot)
                let placed = TodoPanelGeometry.clearFrame(tasks, minimum: tasks.size, in: area,
                                                          avoiding: cluster.obstacles(in: area))
                if mode == .agentTextInputActive || mode == .googleTextInputActive {
                    XCTAssertEqual(cluster.voiceFrame(in: area), field)
                    XCTAssertEqual(placed, tasks)
                } else {
                    XCTAssertEqual(cluster.voiceFrame(in: area).width, 360)
                    XCTAssertNotEqual(placed, tasks)
                }
            }
        }
    }

    func testSecureInputGrowsAwayFromTheVoiceRing() {
        for side in [IslandPosition.top, .bottom] {
            for fraction: CGFloat in [0, 0.3, 0.5, 0.8, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let host = EdgePopupLayout(anchor: edge, voice: true)
                let ring = edge.inputLayout(in: area).ring
                let label = host.place(CGSize(width: 340, height: 38), in: area, iconWidth: 38)
                let distance = edge.opensRight ? label.minX - ring.maxX : ring.minX - label.maxX
                XCTAssertEqual(distance, 12)
                XCTAssertFalse(host.voiceFrame(in: area).intersects(label))
            }
        }
    }

    func testFanGuttersExcludeThePointerCorridorWithoutLosingHoverOrMovingOnSearch() {
        for side in sides {
            let edge = EdgeAnchor(side: side, fraction: 0.5)
            var search = EdgeFanSearch(savedOffset: 0)
            var reserved: CGRect?
            for query in ["", "e", "nowhere-to-be-found"] {
                search.setQuery(query)
                let fan = EdgeFanLayout(anchor: edge, slots: pins, in: area, search: search)
                XCTAssertEqual(fan.menuBounds, fan.surfaceBounds.insetBy(dx: side.horizontal ? -10 : -18, dy: -10)
                    .intersection(CGRect(origin: .zero, size: fan.size)))
                if let reserved { XCTAssertEqual(fan.surfaceBounds, reserved) }
                reserved = fan.surfaceBounds
                for target in fan.targets {
                    let hovered = fan.rect(target, open: true, magnified: true)
                    XCTAssertTrue(fan.surfaceBounds.contains(hovered), "\(side) \(target) \(hovered)")
                }
                let surface = fan.surfaceBounds.offsetBy(dx: fan.frame.minX, dy: fan.frame.minY)
                let cluster = EdgePopupLayout(anchor: edge, expanded: true, expandedBounds: surface)
                let timer = cluster.place(EdgeRecordingReadout.size, in: area, kind: .status)
                XCTAssertFalse(surface.intersects(timer))
                if side == .bottom {
                    XCTAssertEqual(gap(from: surface, to: timer, on: side), 9)
                }
            }
        }
    }

    func testToolsUseTheFlushRingAndAttachmentsClearTheInsetRing() {
        for side in sides {
            let edge = EdgeAnchor(side: side, fraction: 0.5)
            let fan = EdgeFanLayout(anchor: edge, slots: pins, in: area)
            let ring = fan.rect(.orb, open: true)
            let faces = fan.buttons.filter { $0 != .search }.map { fan.rect($0, open: true) }
            let nearest = faces.min { a, b in
                abs(side.horizontal ? a.midX - ring.midX : a.midY - ring.midY) <
                    abs(side.horizontal ? b.midX - ring.midX : b.midY - ring.midY)
            }
            if let nearest { XCTAssertEqual(gap(from: ring, to: nearest, on: side), 12, accuracy: 0.5) }
        }
        for fraction: CGFloat in [0, 0.5, 1] {
            let input = EdgeAnchor(side: .top, fraction: fraction).inputLayout(in: area)
            let strip = AgentAttachmentStrip.placement(width: 248, field: input.composer, ring: input.ring, in: area)
            let painted = strip.insetBy(dx: AgentAttachmentTile.inset, dy: 0)
            XCTAssertEqual(max(input.ring.minX - painted.maxX, painted.minX - input.ring.maxX), 12)
            XCTAssertEqual(strip.minY - input.composer.maxY, 6)
        }
    }

    func testNotifyDuringDragUsesTheLiveSideForItsHoverOverflow() {
        var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area,
            safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        for previous in sides {
            screen.edge = EdgeAnchor(side: previous, fraction: 0.5)
            for side in sides {
                let anchor = EdgeAnchor(side: side, fraction: 0.5)
                let host = EdgePopupLayout(anchor: anchor)
                let size = CGSize(width: 200, height: IslandNotificationPill.pillHeight)
                let panel = IslandFrameLayout.notificationPanelFrame(on: screen, pillWidth: size.width, companions: host)
                let face = host.place(size, in: area)
                XCTAssertEqual(panel, IslandNotificationPill.panelFrame(around: face, side: side))
                XCTAssertFalse(panel.intersects(host.boundary(in: area)))
            }
        }
    }

    func testRenderFanAndSecureInput() throws {
        guard let directory = FeaturesFixture.renderDirectory else { return }
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        dropCleanupBrand: { nil }, agentProviderBrand: { nil })
        let state = AppState()
        let readout = EdgeMeetingControlState()
        readout.enabled = true
        readout.elapsed = "12:48"
        let meter = MeetingRecordingMeter()
        for side in sides {
            let edge = EdgeAnchor(side: side, fraction: 0.5)
            let model = EdgeFanModel()
            model.expanded = true
            model.status = EdgeFanStatus(permitsHover: true, recording: true, dimmed: false)
            model.search = EdgeFanSearch(savedOffset: 0)
            model.layout = EdgeFanLayout(anchor: edge, slots: pins, recording: true, in: area, search: model.search)
            let fan = model.layout
            let visible = fan.surfaceBounds.offsetBy(dx: fan.frame.minX, dy: fan.frame.minY)
            let host = EdgePopupLayout(anchor: edge, expanded: true, answerRing: true, expandedBounds: visible)
            let timer = host.place(EdgeRecordingReadout.size, in: area, kind: .status)
            readout.side = side
            func render(_ view: some View, frame: CGRect, name: String, dark: Bool) throws {
                let full = ZStack(alignment: .topLeading) {
                    Color(white: dark ? 0.17 : 0.9)
                    EdgeFanView(model: model, flow: flow, meeting: state)
                        .position(x: fan.frame.midX - area.minX, y: area.maxY - fan.frame.midY)
                    view.frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX - area.minX, y: area.maxY - frame.midY)
                }
                try FeaturesFixture.render(full, size: area.size, dark: dark,
                    to: directory.appendingPathComponent("\(name)-\(side.rawValue).png"), settle: 0.2)
            }
            try render(EdgeRecordingReadout(state: readout, meter: meter), frame: timer,
                       name: "fan", dark: side == .right || side == .bottom)
            guard side.horizontal else { continue }
            model.expanded = false
            model.search = nil
            model.status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false)
            var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area,
                safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
            screen.edge = edge
            let coordinator = EdgePopupCoordinator(screen: { screen }, publish: { _, _ in })
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
            panel.isReleasedWhenClosed = false
            defer { panel.close() }
            let badge = SecureInputHolderBadge(app: nil)
            let mark = SecureInputHolderModel()
            mark.badge = badge
            mark.height = 38
            mark.edgeSide = side
            mark.trailingIcon = !edge.opensRight
            let label = SecureInputHolderMetrics.layout(label: badge.label, height: 38, maxWidth: 210)
            for hover in [false, true] {
                mark.hovered = hover
                let size = hover ? label.size : CGSize(width: 38, height: 38)
                mark.wrapWidth = label.wrapWidth
                mark.pillHeight = size.height
                coordinator.position(panel, for: .inputBlocker, size: size, expandedSize: label.size, iconWidth: 38)
                try render(SecureInputHolderView(model: mark), frame: panel.frame,
                           name: hover ? "secure-hover" : "secure", dark: side == .top)
            }
        }
    }
}
