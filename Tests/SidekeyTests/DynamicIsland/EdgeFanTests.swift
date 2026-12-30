import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeFanTests: XCTestCase {
    let area = CGRect(x: -1480, y: -430, width: 1440, height: 812)
    let sides: [IslandPosition] = [.left, .right, .top, .bottom]
    let slots: [HoverTool] = [.clipboard, .notes, .inputLang, .tasks, .monitor, .settings]

    func testNewMacStartsOnUpperLeftEdgeAndKeepsItAcrossOnboarding() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = NotificationCenter()
        let first = EdgeFanPreferences(defaults: defaults, center: center)
        XCTAssertEqual(first.edge, EdgeAnchor(side: .left, fraction: 0.84))
        let point = first.edge.orbCenter(in: area)
        XCTAssertEqual(point.x, area.minX)
        XCTAssertEqual(area.maxY - point.y, area.height * 0.16, accuracy: 0.5)
        XCTAssertTrue(OnboardingLaunch.consume(in: defaults))
        XCTAssertEqual(EdgeFanPreferences(defaults: defaults, center: center).edge, first.edge)
        OnboardingLaunch.finish(in: defaults)
        XCTAssertFalse(OnboardingLaunch.consume(in: defaults))
        XCTAssertEqual(EdgeFanPreferences(defaults: defaults, center: center).edge, first.edge)
    }

    func testOnboardingBeforeEdgeInitializationKeepsFirstLaunchPlacement() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(OnboardingLaunch.consume(in: defaults))
        XCTAssertTrue(OnboardingLaunch.consume(in: defaults))
        let current = EdgeFanPreferences(defaults: defaults, center: NotificationCenter())
        XCTAssertEqual(current.edge, EdgeAnchor(side: .left, fraction: 0.84))
    }

    func testUpdateUsesRightEdgeRegardlessOfOnboardingState() throws {
        for marker in [OnboardingLaunch.presentedKey, OnboardingLaunch.legacyCompletedKey, OnboardingLaunch.pendingKey] {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(true, forKey: marker)
            let current = EdgeFanPreferences(defaults: defaults, center: NotificationCenter())
            XCTAssertEqual(current.edge, EdgeAnchor(side: .right, fraction: 0.47), marker)
            XCTAssertNil(defaults.object(forKey: "sidekey.dynamicIsland.position"), marker)
        }
    }

    func testSavedPositionTakesPrecedenceEvenWithoutOnboardingMarkers() throws {
        for side in sides {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(side.rawValue, forKey: "sidekey.dynamicIsland.position")
            defaults.set("top", forKey: "sidekey.dynamicIsland.lastEdge")
            defaults.set(0.23, forKey: "sidekey.dynamicIsland.edgeFraction")
            XCTAssertTrue(OnboardingLaunch.consume(in: defaults))
            let current = EdgeFanPreferences(defaults: defaults, center: NotificationCenter())
            XCTAssertEqual(current.position, side)
            XCTAssertEqual(current.fraction, 0.23)
        }
    }

    func testFirstLaunchLeavesPartialLegacyPlacementIntact() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(0.31, forKey: "sidekey.dynamicIsland.edgeFraction")
        let before = EdgeFanPreferences(defaults: defaults, center: NotificationCenter())
        XCTAssertEqual(before.edge, EdgeAnchor(side: .right, fraction: 0.31))
        XCTAssertTrue(OnboardingLaunch.consume(in: defaults))
        XCTAssertEqual(EdgeFanPreferences(defaults: defaults, center: NotificationCenter()).edge, before.edge)
        XCTAssertNil(defaults.object(forKey: "sidekey.dynamicIsland.position"))
    }

    func testSetupLabelSitsBesideTheActualIndicatorOnEachEdge() {
        for side in [IslandPosition.left, .right, .top, .bottom] {
            let layout = EdgeFanLayout(anchor: EdgeAnchor(side: side, fraction: 0.84), slots: [], in: area)
            let label = OnboardingEdgeHint.center(in: layout)
            let light = layout.rect(.orb, open: false)
            XCTAssertTrue(CGRect(origin: .zero, size: layout.size).contains(label))
            switch side {
            case .left: XCTAssertGreaterThan(label.x - 38, light.maxX)
            case .right: XCTAssertLessThan(label.x + 38, light.minX)
            case .top: XCTAssertGreaterThan(label.y - 15, layout.size.height - light.minY)
            case .bottom: XCTAssertLessThan(label.y + 15, layout.size.height - light.maxY)
            }
        }
    }

    func testPositionChangesNotifyAndSurviveReopening() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = NotificationCenter()
        let settings = EdgeFanPreferences(defaults: defaults, center: center)
        XCTAssertEqual(settings.position, .left)
        let changed = expectation(forNotification: IslandScreenResolver.selectionDidChangeNotification,
                                  object: nil, notificationCenter: center)
        settings.set(.bottom, fraction: 0.25)
        wait(for: [changed], timeout: 0.5)
        let restored = EdgeFanPreferences(defaults: defaults, center: center)
        XCTAssertEqual(restored.edge, EdgeAnchor(side: .bottom, fraction: 0.25))
        restored.set(.left, fraction: -12)
        XCTAssertEqual(restored.fraction, 0)
    }

    func testDragChoosesNearestWorkAreaBoundary() {
        for side in sides {
            let p = CGPoint(x: side.horizontal ? area.midX : side == .left ? area.minX : area.maxX,
                            y: side.horizontal ? (side == .bottom ? area.minY : area.maxY) : area.midY)
            XCTAssertEqual(EdgeAnchor.nearest(to: p, in: area), EdgeAnchor(side: side, fraction: 0.5))
        }
    }

    func testLegacyPositionRecoversLastEdgeWithoutChangingSavedPreferences() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = NotificationCenter()
        defaults.set(0.13, forKey: "sidekey.dynamicIsland.edgeFraction")
        defaults.set("display-a", forKey: IslandScreenResolver.preferredDisplayUUIDKey)
        defaults.set(true, forKey: "sidekey.preferences.hideIslandHoverWidgets")
        defaults.set([String](), forKey: "sidekey.dynamicIsland.edgeShortcuts")
        for previous in [nil, "notch", "unsupported"] {
            defaults.set(previous, forKey: "sidekey.dynamicIsland.position")
            for last in sides {
                defaults.set(last.rawValue, forKey: "sidekey.dynamicIsland.lastEdge")
                let stored = defaults.persistentDomain(forName: suite) as NSDictionary?
                let preferences = EdgeFanPreferences(defaults: defaults, center: center)
                XCTAssertEqual(preferences.edge, EdgeAnchor(side: last, fraction: 0.13))
                XCTAssertEqual(defaults.persistentDomain(forName: suite) as NSDictionary?, stored)
            }
        }
        defaults.set("notch", forKey: "sidekey.dynamicIsland.lastEdge")
        defaults.set(Double.nan, forKey: "sidekey.dynamicIsland.edgeFraction")
        let preferences = EdgeFanPreferences(defaults: defaults, center: center)
        XCTAssertEqual(preferences.edge, .defaultPosition)
        preferences.set(.bottom, fraction: 0.84)
        XCTAssertEqual(EdgeFanPreferences(defaults: defaults, center: center).edge, EdgeAnchor(side: .bottom, fraction: 0.84))
        XCTAssertEqual(defaults.string(forKey: "sidekey.dynamicIsland.lastEdge"), "bottom")
    }

    func testPerimeterAndCornerButtonsFollowThePointer() {
        for side in sides {
            for step in 0...100 {
                let edge = EdgeAnchor(side: side, fraction: CGFloat(step) / 100)
                let expected = edge.orbCenter(in: area)
                let requested = side.horizontal ? area.width : area.height
                let actual = side.horizontal ? expected.x - area.minX : expected.y - area.minY
                XCTAssertEqual(actual, (requested * edge.fraction).rounded(), accuracy: 24)
                for count in 1...slots.count {
                    let layout = EdgeFanLayout(anchor: edge, slots: Array(slots.prefix(count)),
                                               recording: count == 6, in: area)
                    let frame = edge.fanFrame(in: area, size: layout.size)
                    let origin = CGPoint(x: expected.x - frame.minX, y: expected.y - frame.minY)
                    XCTAssertEqual(layout.target(at: origin, open: false), .orb)
                    XCTAssertTrue(EdgeFanLayout.retainsFan(at: expected,
                        frame: layout.menuBounds.offsetBy(dx: frame.minX, dy: frame.minY), notification: nil))
                    let parked = layout.rect(.orb, open: false)
                    let light = parked.offsetBy(dx: frame.minX, dy: frame.minY)
                    XCTAssertEqual(abs(light.midX - expected.x), side.horizontal ? 0 : 4)
                    XCTAssertEqual(abs(light.midY - expected.y), side.horizontal ? 4 : 0)
                    XCTAssertTrue(frame.contains(light))
                    for target in layout.targets {
                        let r = layout.rect(target, open: true)
                        XCTAssertTrue(CGRect(origin: .zero, size: layout.size).contains(r))
                        XCTAssertEqual(layout.target(at: CGPoint(x: r.midX, y: r.midY), open: true), target)
                        for other in layout.targets where target != other {
                            XCTAssertFalse(r.intersects(layout.rect(other, open: true)))
                        }
                    }
                }
            }
        }
    }

    func testNotificationsUseVisiblePillWidthAndShareSpaceWithVoiceRecordingAndTools() throws {
        let readout = EdgeFeedback(mode: .smart, keyboard: .init(label: "EN", undoable: true, token: 1),
                                   elapsed: "02:37")
        let size = try XCTUnwrap(readout.size)
        for side in sides {
            for fraction: CGFloat in [0, 0.04, 0.21, 0.5, 0.82, 0.96, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let center = edge.orbCenter(in: area)
                var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area, safeAreaTopInset: 0,
                                                    auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
                screen.edge = edge
                let drawer = edge.compactFrame(in: area).union(edge.compactFrame(in: area).offsetBy(dx: 0, dy: -398))
                for width: CGFloat in [80, 238, IslandNotificationPill.pillMaxWidth] {
                    let window = IslandFrameLayout.notificationPanelFrame(on: screen, pillWidth: width)
                    let inset = IslandNotificationPill.panelInsets(side: side)
                    let idle = CGRect(x: window.minX + inset.leading, y: window.minY + inset.bottom,
                                      width: width, height: IslandNotificationPill.pillHeight)
                    let layoutRect = CGRect(origin: CGPoint(x: inset.leading, y: inset.top), size: idle.size)
                    let hovered = IslandNotificationPill.visualFrame(for: layoutRect, hovered: true,
                                                                     reduceMotion: false, side: side)
                    XCTAssertTrue(CGRect(origin: .zero, size: window.size).contains(hovered))
                    XCTAssertTrue(hovered.contains(layoutRect))
                    XCTAssertEqual(hovered.minX + hovered.width * side.surfaceAnchor.x,
                                   layoutRect.minX + width * side.surfaceAnchor.x, accuracy: 0.001)
                    XCTAssertEqual(hovered.minY + hovered.height * side.surfaceAnchor.y,
                                   layoutRect.minY + layoutRect.height * side.surfaceAnchor.y, accuracy: 0.001)
                    if side.horizontal {
                        XCTAssertEqual(side == .top ? center.y - idle.maxY : idle.maxY - 32 - center.y, 29)
                        if fraction == 0.5 { XCTAssertEqual(idle.midX, center.x) }
                    } else {
                        XCTAssertEqual(side == .right ? center.x - idle.maxX : idle.minX - center.x, 29)
                        XCTAssertEqual(idle.maxY - 16, center.y)
                    }
                    for layout in [EdgePopupLayout(anchor: edge), EdgePopupLayout(anchor: edge, voice: true),
                                   EdgePopupLayout(anchor: edge, expanded: true),
                                   EdgePopupLayout(anchor: edge, occupied: [drawer])] {
                        let panel = IslandFrameLayout.notificationPanelFrame(on: screen, pillWidth: width, companions: layout)
                        let status = layout.place(size, in: area, avoiding: panel, kind: .status)
                        XCTAssertTrue(area.contains(panel))
                        XCTAssertTrue(area.contains(status))
                        XCTAssertFalse(status.intersects(panel))
                        if layout.expanded {
                            XCTAssertFalse(panel.intersects(edge.fanFrame(in: area)))
                            XCTAssertFalse(status.intersects(edge.fanFrame(in: area)))
                        }
                        for obstacle in layout.occupied {
                            XCTAssertFalse(panel.intersects(obstacle))
                            XCTAssertFalse(status.intersects(obstacle))
                        }
                    }
                }
            }
        }
    }

    func testCursorCanCrossTheGapToNotifyWithoutMovingTheCard() {
        for side in sides {
            let edge = EdgeAnchor(side: side, fraction: 0.5)
            let frame = edge.fanFrame(in: area)
            let cluster = EdgePopupLayout(anchor: edge, expanded: true)
            let message = cluster.place(CGSize(width: 190, height: 32), in: area)
            for step in 0...100 {
                let t = CGFloat(step) / 100
                let point = CGPoint(x: frame.midX + (message.midX - frame.midX) * t,
                                    y: frame.midY + (message.midY - frame.midY) * t)
                XCTAssertTrue(EdgeFanLayout.retainsFan(at: point, frame: frame, notification: message))
            }
            XCTAssertFalse(EdgeFanLayout.retainsFan(at: area.origin, frame: frame, notification: message))
        }
    }

    func testQueuedPillsRemeasureFromShortToLongAndBack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = LocalNotificationHub(directory: directory)
        for (index, text) in ["Hi", String(repeating: "Long ", count: 40), "Hi"].enumerated() {
            _ = await hub.receive(LocalNotificationEvent(id: "test-\(index)", source: "fixture", sourceName: "Test",
                title: text, body: "Test", link: nil, timestamp: Date(), customDuration: 30))
        }
        var width: CGFloat = 0
        let host = NSHostingView(rootView: NotifyPanelRoot(hub: hub, onRect: { _, measured in width = measured }))
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 310, height: 34),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { hub.setSuspended(true); window.contentView = nil; window.close() }
        for index in 0..<3 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(width, 50)
            if index == 1 { XCTAssertEqual(width, IslandNotificationPill.pillMaxWidth, accuracy: 1) }
            else { XCTAssertLessThan(width, 120) }
            window.setContentSize(CGSize(width: ceil(width) + 18, height: 34))
            hub.dismiss()
        }
        XCTAssertFalse(window.isVisible)
    }

    func testRestingLightIsFullyVisibleAndPreservesTheEdgeTarget() {
        for side in sides {
            for fraction: CGFloat in [0, 0.28, 0.8, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let layout = EdgeFanLayout(anchor: edge, slots: slots, in: area)
                let frame = edge.fanFrame(in: area, size: layout.size)
                XCTAssertTrue(area.contains(frame))
                let bounds = CGRect(origin: .zero, size: layout.size)
                let visible = layout.rect(.orb, open: false)
                XCTAssertTrue(bounds.contains(visible))
                XCTAssertEqual(visible.width, side.horizontal ? 30 : 4)
                XCTAssertEqual(visible.height, side.horizontal ? 4 : 30)
                for x in [visible.minX, visible.maxX] {
                    for y in [visible.minY, visible.maxY] {
                        let corner = CGPoint(x: x, y: y)
                        XCTAssertEqual(layout.target(at: corner, open: false), .orb)
                        XCTAssertEqual(layout.target(at: corner, open: true), .orb)
                    }
                }
                let point = CGPoint(x: visible.midX, y: visible.midY)
                XCTAssertEqual(layout.target(at: point, open: false), .orb)
                XCTAssertEqual(layout.target(at: point, open: true), .orb)
                let edgePoint = CGPoint(x: side.horizontal ? point.x + 10 : (side == .right ? bounds.maxX - 0.1 : 0),
                                        y: side.horizontal ? (side == .top ? bounds.maxY - 0.1 : 0) : point.y + 10)
                XCTAssertEqual(layout.target(at: edgePoint, open: false), .orb)
                XCTAssertEqual(layout.target(at: edgePoint, open: true), .orb)
                let edgeAxis = edge.orbCenter(in: area)
                let inward: CGFloat = side == .left || side == .bottom ? 1 : -1
                for distance: CGFloat in [0.1, 4, 8, 16.9, 17.1, 25] {
                    let p = CGPoint(x: edgeAxis.x - frame.minX + (side.horizontal ? 0 : inward * distance),
                                    y: edgeAxis.y - frame.minY + (side.horizontal ? inward * distance : 0))
                    XCTAssertEqual(layout.target(at: p, open: false), distance < 17 ? .orb : nil)
                    XCTAssertEqual(layout.target(at: p, open: true), .orb)
                }
                XCTAssertNil(layout.target(at: CGPoint(x: bounds.midX, y: bounds.midY), open: false))
            }
        }
    }

    func testRestingLightPaintsOnlyTheEdgeAndKeepsTheRecordingSignal() throws {
        let work = CGRect(x: 0, y: 0, width: 220, height: 126)
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(),
                                        dropProviderBrand: { nil }, agentProviderBrand: { nil })
        for side in sides {
            for recording in [false, true] {
                let state = AppState()
                if recording {
                    for _ in 0..<IslandMeetingRecordingSlot.barCount {
                        state.updateMeetingRecordingState(audioLevel: 1, duration: 51, paused: false)
                    }
                }
                let model = EdgeFanModel()
                model.layout = EdgeFanLayout(anchor: EdgeAnchor(side: side, fraction: 0.5),
                                             slots: [], recording: recording, in: work)
                model.status = EdgeFanStatus(permitsHover: true, recording: recording, dimmed: false)
                let desktop = Color(red: 0.16, green: 0.27, blue: 0.41)
                let view = EdgeFanView(model: model, flow: flow, meeting: state).background(desktop)
                let name = "light-\(side.rawValue)\(recording ? "-record" : "").png"
                let image = try FeaturesFixture.render(view, size: work.size, dark: true,
                    to: FeaturesFixture.renderDirectory?.appendingPathComponent(name), settle: 0.08)
                let light = model.layout.rect(.orb, open: false)
                let scale = CGFloat(image.pixelsWide) / work.width
                func sample(_ x: CGFloat, _ y: CGFloat) throws -> NSColor {
                    try XCTUnwrap(image.colorAt(x: Int(x * scale), y: Int((work.maxY - y) * scale))?
                        .usingColorSpace(.sRGB), name)
                }
                let center = try sample(light.midX, light.midY)
                XCTAssertGreaterThan(center.redComponent, 0.85, name)
                if recording {
                    XCTAssertLessThan(center.greenComponent, 0.55, name)
                } else {
                    XCTAssertGreaterThan(center.greenComponent, 0.85, name)
                }
                // Even at full volume no meter strokes may project inward from the light.
                let inward: CGFloat = side == .left || side == .bottom ? 5 : -5
                let background = try sample(work.midX, work.midY)
                for offset in -14...14 {
                    let beside = try sample(light.midX + (side.horizontal ? CGFloat(offset) : inward),
                                            light.midY + (side.horizontal ? inward : CGFloat(offset)))
                    XCTAssertEqual(beside.redComponent, background.redComponent, accuracy: 0.01, name)
                    XCTAssertEqual(beside.greenComponent, background.greenComponent, accuracy: 0.01, name)
                    XCTAssertEqual(beside.blueComponent, background.blueComponent, accuracy: 0.01, name)
                }
            }
        }
    }

    /// The halves keep the size and the place of the single light, so its
    /// hover, click and drag stay the same.
    // WHY: .project-docs/decisions/2026-12-30-edge-light-priorities.md
    func testAMeetingAndTheAgentEachPaintHalfOfTheLight() throws {
        let area = CGRect(x: 0, y: 0, width: 220, height: 126)
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
        for side in sides {
            for paused in [false, true] {
                for (working, asking, computer) in [(true, false, false), (true, false, true),
                                                    (true, true, true), (false, true, false)] {
                    let model = EdgeFanModel()
                    model.layout = EdgeFanLayout(anchor: EdgeAnchor(side: side, fraction: 0.5), slots: [],
                                                 recording: true, in: area)
                    model.status = EdgeFanStatus(permitsHover: true, recording: true, dimmed: false,
                                                 agentWorking: working, computerUse: computer,
                                                 hasRequest: asking, recordingPaused: paused)
                    let lightName = asking ? "waiting" : computer ? "computer" : "working"
                    let name = "light-half-\(side.rawValue)\(paused ? "-paused" : "")-\(lightName).png"
                    let image = try FeaturesFixture.render(
                        EdgeFanView(model: model, flow: flow, meeting: AppState()).background(.black),
                        size: area.size, dark: true,
                        to: FeaturesFixture.renderDirectory?.appendingPathComponent(name), settle: 0.6)
                    let light = model.layout.rect(.orb, open: false)
                    let scale = CGFloat(image.pixelsWide) / area.width
                    // From the leading or top end of the strip.
                    func sample(_ along: CGFloat, across: CGFloat = 0) throws -> NSColor {
                        let x = light.midX + (side.horizontal ? along : across)
                        let y = area.maxY - light.midY + (side.horizontal ? across : along)
                        return try XCTUnwrap(image.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
                    }
                    let ends: [CGFloat] = [-11, -8, -5]
                    for point in ends {
                        let meeting = try sample(point), other = try sample(-point)
                        XCTAssertGreaterThan(meeting.redComponent, 0.85, name)
                        XCTAssertGreaterThan(meeting.redComponent - meeting.blueComponent, 0.4, name)
                        XCTAssertGreaterThan(other.blueComponent, 0.75, name)
                        if computer && !asking {
                            XCTAssertGreaterThan(other.blueComponent - other.redComponent, 0.54, name)
                        }
                    }
                    let gap = try sample(0)
                    XCTAssertLessThan(max(gap.redComponent, gap.greenComponent, gap.blueComponent), 0.5, name)
                    // The meeting's mark would lie across both halves.
                    let inward: CGFloat = side == .left || side == .bottom ? 1 : -1
                    for point in [-6, -2, 2, 6] as [CGFloat] {
                        let beside = try sample(point, across: inward * (side.horizontal ? -6 : 6))
                        XCTAssertLessThan(beside.redComponent, 0.1, name)
                    }
                }
            }
        }
    }

    func testExpandedRingLeavesTheDesktopClearOnHover() throws {
        let area = CGRect(x: 0, y: 0, width: 260, height: 180)
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
        let state = AppState()
        for side in sides {
            let model = EdgeFanModel()
            model.layout = EdgeFanLayout(anchor: EdgeAnchor(side: side, fraction: 0.5), slots: [], in: area)
            model.expanded = true
            model.hovered = .orb
            let view = EdgeFanView(model: model, flow: flow, meeting: state)
            let size = model.layout.size
            let name = "ring-\(side.rawValue).png"
            let image = try FeaturesFixture.render(view, size: size, dark: false,
                to: FeaturesFixture.renderDirectory?.appendingPathComponent(name), settle: 0.08)
            let ring = model.layout.rect(.orb, open: true)
            let scale = CGFloat(image.pixelsWide) / size.width
            func alpha(_ x: CGFloat, _ y: CGFloat) throws -> CGFloat {
                try XCTUnwrap(image.colorAt(x: Int(x * scale), y: Int((size.height - y) * scale)), name).alphaComponent
            }
            XCTAssertGreaterThan(try alpha(ring.midX, ring.midY), 0.9, name)
            // Inside the button's bounding box but outside the circular face.
            XCTAssertLessThan(try alpha(ring.minX + 4, ring.maxY - 4), 0.01, name)
        }
    }

    func testReviewKeepsThePassiveOrbOpaqueAndInTheInputRing() throws {
        let work = CGRect(x: 0, y: 0, width: 260, height: 156)
        let state = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(),
                                        dropProviderBrand: { nil }, agentProviderBrand: { nil })
        for side in sides {
            let model = EdgeFanModel()
            model.layout = EdgeFanLayout(anchor: EdgeAnchor(side: side, fraction: 0.5),
                                         slots: [], recording: false, in: work)
            model.status = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false,
                                         voice: .agentVoice, hasRequest: true, indicatorOnly: true)
            let view = EdgeFanView(model: model, flow: flow, meeting: state)
            let name = "review-\(side.rawValue).png"
            let image = try FeaturesFixture.render(view, size: work.size, dark: true,
                to: FeaturesFixture.renderDirectory?.appendingPathComponent(name), settle: 0.08)
            let scale = CGFloat(image.pixelsWide) / work.width
            let ring = model.layout.input.ring
            var bounds = CGRect.null
            for y in 0..<image.pixelsHigh {
                for x in 0..<image.pixelsWide where (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.85 {
                    bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            XCTAssertFalse(bounds.isNull, name)
            XCTAssertEqual(bounds.midX / scale, ring.midX, accuracy: 1, name)
            XCTAssertEqual(work.height - bounds.midY / scale, ring.midY, accuracy: 1, name)
            XCTAssertEqual(bounds.width / scale, ring.width, accuracy: 2, name)
            XCTAssertEqual(bounds.height / scale, ring.height, accuracy: 2, name)
        }
    }

    func testAllButtonsStaySeparateAndGapsAreTransparent() {
        for side in sides {
            let edge = EdgeAnchor(side: side, fraction: 0.47)
            for count in 1...slots.count {
                let layout = EdgeFanLayout(anchor: edge, slots: Array(slots.prefix(count)), recording: count == 6)
                let bounds = CGRect(origin: .zero, size: layout.size)
                let expected = Array(slots.prefix(min(count, 5)))
                XCTAssertEqual(layout.tools, expected)
                for button in layout.targets {
                    let rect = layout.rect(button, open: true)
                    XCTAssertTrue(bounds.contains(rect))
                    XCTAssertEqual(layout.target(at: CGPoint(x: rect.midX, y: rect.midY), open: true), button)
                    XCTAssertNil(layout.target(at: rect.origin, open: true))
                    for other in layout.targets where button != other {
                        XCTAssertFalse(rect.intersects(layout.rect(other, open: true)))
                    }
                }
            }
        }
    }

    func testRecordingLeavesAllFivePositionsForOtherToolsWithoutModifyingSlots() {
        let edge = EdgeAnchor(side: .top, fraction: 0.6)
        for saved in [slots, [.meetingRecord] + slots] {
            let layout = EdgeFanLayout(anchor: edge, slots: saved, recording: true)
            XCTAssertEqual(layout.tools, Array(slots.prefix(5)))
            XCTAssertEqual(layout.window.tools(at: 2), Array(slots.suffix(5)))
            XCTAssertEqual(layout.window.selection, saved)
            XCTAssertFalse(layout.targets.contains(.tool(.meetingRecord)))
            XCTAssertEqual(EdgeFanLayout(anchor: edge, slots: saved).tools, Array(saved.prefix(5)))
        }
    }

    func testPassiveResultBesideLightClearsObstaclesAndAnActiveRing() {
        for side in sides {
            let anchor = EdgeAnchor(side: side, fraction: 0.5)
            let light = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, indicatorOnly: true)
            var result = EdgePresentation(fan: nil, showsIsland: true, wide: false, leading: false,
                                          indicator: light, markOnly: true)
            func row(avoiding occupied: [CGRect] = []) -> CGRect {
                EdgeCommandLayout(anchor: anchor, in: area, compact: anchor.compactFrame(in: area),
                                  presentation: result, bandHeight: 0, wingWidth: 0,
                                  answerSize: .zero, occupied: occupied).row
            }
            let check = row()
            let legend = EdgeFanLayout(anchor: anchor, slots: [], in: area)
            let panel = anchor.fanFrame(in: area, size: legend.size)
            let bar = legend.rect(.orb, open: false).offsetBy(dx: panel.minX, dy: panel.minY)
            let gap = side.horizontal ? abs(check.midY - bar.midY) - (check.height + bar.height) / 2
                                      : abs(check.midX - bar.midX) - (check.width + bar.width) / 2
            XCTAssertEqual(gap, 12)
            XCTAssertFalse(row(avoiding: [check]).intersects(check))
            result.indicator?.voice = .agentProcessing
            let ring = anchor.inputLayout(in: area).ring
            XCTAssertFalse(ring.insetBy(dx: -8, dy: -8).intersects(row()))
            result.indicator = light
            XCTAssertEqual(row(), check)
            result.markOnly = false
            XCTAssertEqual(result.boundaryInset, 64, "Interactive rows keep room for the voice ring")
        }
    }

    func testResultRevealsFromTheVisibleSlotOnEitherEndOfTheHost() {
        for side in sides {
            let light = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, indicatorOnly: true)
            let host = EdgeAnchor(side: side, fraction: 0.5).compactFrame(in: area)
            for leading in [true, false] {
                let result = EdgePresentation(fan: nil, showsIsland: true, wide: false, leading: leading,
                                              indicator: light, markOnly: true)
                let slot = result.row(in: host)
                let reveal = EdgeCompactReveal(side: side, presentation: result, compactWidth: host.width)
                XCTAssertEqual(host.minX + host.width * reveal.anchor.x,
                               slot.minX + slot.width * side.surfaceAnchor.x, accuracy: 0.001)
                XCTAssertEqual(reveal.anchor.y, side.surfaceAnchor.y)
            }
        }
    }

    func testAuxiliaryRowsClearTheVoiceOrbWithoutMovingWhenSpeechStarts() {
        let area = CGRect(x: -1460, y: -700, width: 1440, height: 868)
        for side in sides {
            for fraction: CGFloat in [0, 0.5, 1] {
                let anchor = EdgeAnchor(side: side, fraction: fraction)
                let ring = anchor.inputLayout(in: area).ring
                let clearance = ring.insetBy(dx: -8, dy: -8)
                var last: EdgeCommandLayout?
                for mode: VoiceOrbMode? in [nil, .dropVoice, .dropProcessing, .agentVoice, .agentProcessing] {
                    let status = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false,
                                               voice: mode, indicatorOnly: true)
                    let surface = EdgePresentation(fan: nil, showsIsland: true, wide: false,
                                                   leading: anchor.opensRight, indicator: status)
                    let layout = EdgeCommandLayout(anchor: anchor, in: area, compact: anchor.compactFrame(in: area),
                        presentation: surface, bandHeight: 198, wingWidth: 0, answerSize: .zero)
                    XCTAssertEqual(layout.row.width, IslandFrameLayout.rightSideWidth)
                    XCTAssertEqual(anchor.opensRight ? layout.row.minX : layout.row.maxX,
                                   anchor.opensRight ? layout.drawer.minX : layout.drawer.maxX)
                    XCTAssertTrue(area.contains(layout.drawer))
                    XCTAssertTrue(area.contains(layout.row))
                    XCTAssertFalse(clearance.intersects(layout.row))
                    XCTAssertFalse(clearance.intersects(layout.drawer))
                    if let last {
                        XCTAssertEqual(layout.row, last.row)
                        XCTAssertEqual(layout.drawer, last.drawer)
                    }
                    last = layout
                }
            }
        }
    }

    func testAFinishedAnswerKeepsTheLightVisibleBesideItsClose() throws {
        let area = CGRect(x: 0, y: 0, width: 220, height: 126)
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
        for side in sides {
            for showsEscape in [false, true] {
                let model = EdgeFanModel()
                model.layout = EdgeFanLayout(anchor: EdgeAnchor(side: side, fraction: 0.5), slots: [], in: area)
                model.status = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false,
                                             closesAnswer: true, showsAnswerEscape: showsEscape)
                let view = EdgeFanView(model: model, flow: flow, meeting: AppState()).background(Color.black)
                let image = try FeaturesFixture.render(view, size: area.size, dark: true, settle: 0.6)
                let light = model.layout.rect(.orb, open: false)
                let close = model.layout.rect(.closeAnswer, open: false)
                func brightest(in rect: CGRect) throws -> CGFloat {
                    let scale = CGFloat(image.pixelsWide) / area.width
                    var value: CGFloat = 0
                    for x in Int(scale * rect.minX)..<Int(scale * rect.maxX) {
                        for y in Int(scale * (area.maxY - rect.maxY))..<Int(scale * (area.maxY - rect.minY)) {
                            value = max(value, try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).redComponent)
                        }
                    }
                    return value
                }
                XCTAssertFalse(light.insetBy(dx: -4, dy: -4).intersects(close), "\(side)")
                XCTAssertGreaterThan(try brightest(in: light), 0.6, "\(side)")
                XCTAssertGreaterThan(try brightest(in: close.insetBy(dx: 10, dy: 8)), 0.6, "\(side)")
                // The tools' white ring would cross the room between them.
                let ring = model.layout.rect(.orb, open: true)
                let mark = side.horizontal ? CGRect(x: ring.minX + 2, y: ring.midY - 2, width: 4, height: 4)
                                           : CGRect(x: ring.midX - 2, y: ring.minY - 1, width: 4, height: 4)
                XCTAssertLessThan(try brightest(in: mark), 0.5, "\(side)")
            }
        }
    }

    func testCloseStandsBetweenTheLightAndTheAnswerOnEverySide() {
        let area = CGRect(x: -1440, y: 58, width: 1440, height: 812)
        for side in sides {
            for fraction: CGFloat in [0, 0.07, 0.5, 0.93, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let fan = EdgeFanLayout(anchor: edge, slots: [.clipboard, .notes, .settings], in: area)
                let close = fan.rect(.closeAnswer, open: false).offsetBy(dx: fan.frame.minX, dy: fan.frame.minY)
                let light = fan.rect(.orb, open: false).offsetBy(dx: fan.frame.minX, dy: fan.frame.minY)
                XCTAssertTrue(area.contains(close), "\(edge)")
                XCTAssertFalse(light.insetBy(dx: -8, dy: -8).intersects(close), "\(edge)")
                for height: CGFloat in [44, 210, 480] {
                    let size = CGSize(width: EdgeAnchor.answerWidth, height: height)
                    let answer = edge.answerFrame(size, in: area, expanded: false, voice: false)
                    XCTAssertFalse(answer.insetBy(dx: -7, dy: -7).intersects(close), "\(edge) \(height)")
                    // A question or a message beside the answer leaves the × free as well.
                    var cluster = EdgePopupLayout(anchor: edge, answerClose: true, occupied: [answer])
                    for kind in [EdgePopupLayout.Kind.request, .notification, .status] {
                        let card = cluster.place(CGSize(width: 290, height: 52), in: area, kind: kind)
                        XCTAssertFalse(card.intersects(close), "\(edge) \(kind)")
                        cluster.occupied.append(card)
                    }
                }
            }
        }
    }

    func testTheCloseGivesItsPlaceToToolsVoiceAndADrag() {
        let model = EdgeFanModel()
        let answer = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false, closesAnswer: true)
        model.status = answer
        XCTAssertTrue(model.showsAnswerClose)
        XCTAssertFalse(answer.showsFullRing)
        XCTAssertNil(answer.symbol(highlighted: true), "The light must not turn into a second ×")
        model.status.hasRequest = true
        XCTAssertTrue(model.showsAnswerClose, "A question leaves the answer closable")
        model.status = answer
        model.expanded = true
        XCTAssertFalse(model.showsAnswerClose)
        model.expanded = false
        model.dragging = true
        XCTAssertFalse(model.showsAnswerClose)
        model.dragging = false
        for mode in [VoiceOrbMode.agentVoice, .agentProcessing, .dropVoice, .dropProcessing] {
            model.status.voice = mode
            XCTAssertFalse(model.showsAnswerClose)
        }
        model.status.voice = nil
        XCTAssertTrue(model.showsAnswerClose)
        model.status.closesAnswer = false
        XCTAssertFalse(model.showsAnswerClose)
    }

    func testAgentWingAndAdjacentAnswerFitAndMatchDrawerHitArea() {
        for side in sides {
            for fraction: CGFloat in [0, 0.48, 0.55, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                var screen = IslandScreenResolver.fallbackDescriptor
                screen.edge = edge
                let visible = screen.visibleFrame
                let pill = IslandFrameLayout.islandFrame(on: screen)
                let wing = IslandFrameLayout.agentWingExtension(faceWidth: IslandFrameLayout.agentWingComposingWidth)
                let full = CGRect(x: pill.minX + edge.wingOffset(wing), y: pill.minY,
                                  width: pill.width + wing, height: pill.height)
                XCTAssertTrue(visible.contains(full))
                let controls = IslandFrameLayout.agentWingExtension(faceWidth: IslandFrameLayout.agentWingAnswerControlsWidth)
                let drawer = pill.offsetBy(dx: edge.wingOffset(controls), dy: -100)
                let answer = CGRect(x: drawer.maxX - EdgeAnchor.answerWidth + edge.answerOffset(compactWidth: drawer.width),
                                    y: pill.minY - IslandFrameLayout.agentWingGap - IslandFrameLayout.agentAnswerZoneHeight,
                                    width: EdgeAnchor.answerWidth, height: IslandFrameLayout.agentAnswerZoneHeight)
                XCTAssertTrue(visible.contains(answer))
                XCTAssertFalse(answer.intersects(drawer))
                XCTAssertEqual(min(abs(drawer.minX - answer.maxX), abs(answer.minX - drawer.maxX)), 8)
                let row = EdgePresentation(fan: nil, showsIsland: true, wide: false, leading: edge.opensRight)
                XCTAssertEqual(row.row(in: pill).width, IslandFrameLayout.rightSideWidth)
                XCTAssertTrue(pill.contains(row.row(in: pill)))
            }
        }
    }

    func testHostedIslandOpensToolsAndKeepsAnswerAndRecording() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState()
        let response = AskResponseStore()
        let flow = IslandAgentFlowStore(responseStore: response, dropProviderBrand: { nil })
        let bridge = IslandHoverHitBridge()
        let prefs = DisplayPreferences(defaults: defaults)
        prefs.hideIslandHoverWidgets = false
        let edge = EdgeAnchor(side: .right, fraction: 0.5)
        var current: EdgePresentation?
        var opens = 0, stops = 0, closes = 0
        var actions = IslandActions.noOp
        actions.openSettings = { opens += 1 }
        actions.stopMeetingRecording = { stops += 1 }
        let tools = HoverLayoutStore(defaults: defaults)
        tools.replaceEditableSlots(with: [.dropMode, .clipboard, .notes, .calendar, .meetingRecord, .caseVault,
                                          .notifs, .outputLang, .monitor, .tasks, .subtitles], persist: false)
        let view = IslandView(compactHeight: 38, edge: edge, onEdgeChange: { current = $0 },
                              appState: state, hoverHitBridge: bridge, actions: actions,
                              agentFlow: flow, cancelAgentFlow: { closes += 1 }, displayPreferences: prefs,
                              hoverLayout: tools)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: IslandHoverPanelHitZone.hostWidth(compactWidth: 310), height: 671),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(260))
            host.layoutSubtreeIfNeeded()
        }
        try await settle()
        XCTAssertNotNil(current?.fan)
        XCTAssertEqual(current?.showsIsland, false)
        bridge.edgeActions.send(.tool(.settings))
        XCTAssertEqual(opens, 1)
        state.agentPhase = .textInputActive
        flow.agentPhaseChanged(.textInputActive)
        try await settle()
        XCTAssertEqual(current?.fan?.voice, .agentTextInputActive)
        XCTAssertEqual(current?.showsRow, false)
        state.agentPhase = .idle
        flow.agentPhaseChanged(.idle)
        state.phase = .recording
        flow.dropPhaseChanged(.recording)
        try await settle()
        XCTAssertEqual(current?.fan?.voice, .dropVoice)
        bridge.edgeActions.send(.orb)
        XCTAssertEqual(opens, 1, "The voice indicator is passive")
        state.phase = .idle
        flow.dropPhaseChanged(.idle)
        state.updateMeetingRecordingState(audioLevel: 0.2, duration: 123, paused: false)
        try await settle()
        XCTAssertEqual(current?.fan?.recording, true)
        XCTAssertEqual(current?.feedback.elapsed, "02:03", "Time remains visible on the resting edge")
        state.agentPhase = .voiceRecording
        flow.agentPhaseChanged(.voiceRecording)
        flow.transcriptUpdated("Take the train at five")
        state.publishDropModeHotkeyToggle(.fast)
        state.layoutSwitchStatus = .init(label: "EN", undoable: true, token: 2)
        try await settle()
        XCTAssertEqual(current?.fan?.voice, .agentVoice)
        XCTAssertEqual(current?.feedback.elapsed, "02:03")
        XCTAssertEqual(current?.feedback.mode, .fast)
        XCTAssertEqual(current?.feedback.keyboard?.label, "EN")
        XCTAssertEqual(current?.showsIsland, false)
        state.publishDropModeHotkeyToggle(.smart)
        state.updateMeetingRecordingState(audioLevel: 0, duration: 124, paused: true)
        try await settle()
        XCTAssertEqual(current?.feedback.mode, .smart)
        XCTAssertEqual(current?.feedback.paused, true)
        XCTAssertEqual(current?.feedback.elapsed, "02:04")
        state.agentPhase = .idle
        flow.agentPhaseChanged(.idle)
        try await settle()
        XCTAssertNil(current?.fan?.voice)
        XCTAssertEqual(current?.showsIsland, false, "Mode feedback must not create another ring")
        bridge.edgeActions.send(.tool(.meetingRecord))
        XCTAssertEqual(stops, 0, "A stale Record action cannot end the current meeting")
        bridge.edgeActions.send(.orb)
        try await settle()
        XCTAssertEqual(opens, 2)
        XCTAssertFalse(bridge.dispatchEnabled)
        XCTAssertTrue(state.meetingRecordingActive)
        bridge.edgeActions.send(.tool(.clipboard))
        try await settle()
        XCTAssertTrue(bridge.dispatchEnabled)
        XCTAssertTrue(state.meetingRecordingActive)
        XCTAssertEqual(current?.fan?.drawerOpen, true)
        XCTAssertEqual(current?.showsRow, false)
        if let output = ProcessInfo.processInfo.environment["WHYTAP_EDGE_RENDER_DIR"] {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await Task.sleep(for: .milliseconds(350))
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: directory.appendingPathComponent("fan-tools.png"))
        }
        bridge.dismissals.send(())
        try await settle()
        XCTAssertEqual(current?.fan?.recording, true)
        state.clearMeetingRecordingState()
        flow.agentPhaseChanged(.executing)
        await response.consume(AsyncStream { stream in
            stream.yield(.summaryDelta(text: "The train leaves at five."))
            stream.finish()
        })
        flow.refreshFromResponseStore()
        try await settle()
        XCTAssertTrue(flow.answerPanelVisible)
        XCTAssertEqual(current?.fan?.closesAnswer, true)
        XCTAssertEqual(current?.fan?.showsAnswerEscape, true)
        XCTAssertNil(current?.fan?.symbol(highlighted: false))
        XCTAssertNil(current?.fan?.symbol(highlighted: true), "Edge itself stays beside the ×")
        XCTAssertEqual(current?.fan?.showsFullRing, false)
        state.hotkeyRecordingActive = true
        try await settle()
        XCTAssertEqual(current?.fan?.showsAnswerEscape, false)
        XCTAssertEqual(current?.fan?.closesAnswer, true)
        state.hotkeyRecordingActive = false
        try await settle()
        XCTAssertEqual(current?.fan?.showsAnswerEscape, true)
        XCTAssertEqual(current?.showsRow, false)
        XCTAssertEqual(current?.showsIsland, true)
        state.updateMeetingRecordingState(audioLevel: 0.1, duration: 123, paused: false)
        state.phase = .recording
        flow.dropPhaseChanged(.recording)
        try await settle()
        XCTAssertEqual(current?.fan?.voice, .dropVoice)
        XCTAssertEqual(current?.fan?.showsAnswerEscape, false)
        XCTAssertNil(current?.fan?.symbol(highlighted: false))
        XCTAssertEqual(flow.dropFace.wing, .recording(transcript: ""))
        flow.dropTranscriptUpdated("проверь раскладку")
        state.layoutSwitchCardAttached = true
        state.publishDropModeHotkeyToggle(.smart)
        try await settle()
        XCTAssertTrue(flow.answerPanelVisible)
        XCTAssertEqual(flow.wing, .answerControls)
        XCTAssertEqual(flow.dropFace.wing, .recording(transcript: "проверь раскладку"))
        XCTAssertEqual(current?.fan?.voice, .dropVoice)
        XCTAssertEqual(current?.feedback.mode, .smart)
        XCTAssertEqual(current?.feedback.elapsed, "02:03")
        XCTAssertEqual(current?.showsRow, false)
        XCTAssertEqual(current?.fan?.hasRequest, true)
        bridge.edgeActions.send(.orb)
        XCTAssertEqual(opens, 2)
        bridge.edgeActions.send(.closeAnswer)
        XCTAssertEqual(closes, 0)
        state.layoutSwitchCardAttached = false
        for phase in [AppPhase.transcribing, .verifying, .inserting] {
            state.phase = phase
            flow.dropPhaseChanged(phase)
            try await settle()
            XCTAssertEqual(current?.fan?.voice, .dropProcessing)
            XCTAssertTrue(flow.answerPanelVisible)
        }
        XCTAssertEqual(flow.dropFace.wing, .hidden, "Insertion has no strip beside the ring")
        XCTAssertTrue(flow.dropFace.label.isEmpty)
        XCTAssertEqual(flow.wing, .answerControls)
        state.phase = .deliveryFailed
        flow.dropPhaseChanged(.deliveryFailed, failureMessage: "Offline")
        try await settle()
        XCTAssertEqual(flow.visibleWing, .deliveryFailed(message: "Offline"))
        XCTAssertEqual(flow.wing, .answerControls)
        XCTAssertEqual(current?.showsRow, true)
        state.phase = .idle
        flow.dropPhaseChanged(.idle)
        state.clearMeetingRecordingState()
        try await settle()
        XCTAssertEqual(current?.fan?.closesAnswer, true)
        XCTAssertEqual(current?.fan?.showsAnswerEscape, true)
        XCTAssertEqual(flow.dropFace.wing, .hidden)
        bridge.edgeActions.send(.tool(.clipboard))
        try await settle()
        XCTAssertTrue(bridge.dispatchEnabled)
        XCTAssertTrue(flow.answerPanelVisible)
        XCTAssertEqual(current?.fan?.drawerOpen, true)
        XCTAssertEqual(current?.fan?.showsAnswerEscape, false)
        if let output = ProcessInfo.processInfo.environment["WHYTAP_EDGE_RENDER_DIR"] {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await Task.sleep(for: .milliseconds(400))
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: directory.appendingPathComponent("fan-pair.png"))
        }
        bridge.dismissals.send(())
        try await settle()
        XCTAssertNotNil(current?.fan)
        XCTAssertFalse(bridge.dispatchEnabled)
        bridge.edgeActions.send(.closeAnswer)
        XCTAssertEqual(closes, 1)
        XCTAssertFalse(window.isVisible)
    }

    func testConcurrentSurfacesOffscreen() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_EDGE_RENDER_DIR"] else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let event = LocalNotificationEvent(id: "fixture", source: "whytap", sourceName: "Whytap",
            title: "Whytap", body: "Your meeting notes are ready", link: nil, timestamp: Date(),
            customDuration: 8, customTint: "#299FD6", customLogo: "bell.fill")
        let pill = IslandNotificationPill(event: event, deadline: Date().addingTimeInterval(6), duration: 8, side: .right)
            .content(progress: 0.75, hovered: false)
        let width = ceil(NSHostingView(rootView: pill).fittingSize.width)
        XCTAssertGreaterThan(width, 70)
        let area = CGRect(x: 0, y: 0, width: 480, height: 330)
        for index in 0...3 {
            let model = EdgeFanModel()
            let edge = EdgeAnchor(side: .right, fraction: 0.5)
            let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                            agentProviderBrand: { nil })
            let voice = index == 2
            let meeting = AppState()
            meeting.updateMeetingRecordingState(audioLevel: 0.2, duration: 765, paused: false)
            model.status = EdgeFanStatus(permitsHover: true, recording: voice || index == 3, dimmed: false,
                                         voice: voice ? .agentVoice : nil)
            model.layout = EdgeFanLayout(anchor: edge, slots: slots, recording: model.status.recording, in: area)
            model.expanded = index == 3
            if voice {
                try await Task.sleep(for: .milliseconds(50))
                flow.agentPhaseChanged(.voiceRecording)
                flow.transcriptUpdated("Book a table for two")
            }
            let cluster = EdgePopupLayout(anchor: edge, expanded: model.expanded, voice: voice)
            let fan = edge.fanFrame(in: area)
            let message = cluster.place(CGSize(width: width, height: 32), in: area)
            let feedback = EdgeFeedback(mode: .fast, elapsed: voice ? "12:45" : nil)
            let notification = IslandNotificationPill.panelFrame(around: message, side: edge.side)
            let status = cluster.place(try XCTUnwrap(feedback.size), in: area,
                                       avoiding: index == 0 ? nil : notification, kind: .status)
            let content = ZStack(alignment: .topLeading) {
                Color(white: 0.96)
                EdgeFanView(model: model, flow: flow, meeting: meeting).position(x: fan.midX, y: area.height - fan.midY)
                if index != 0 { pill.position(x: message.midX, y: area.height - message.midY) }
                if index != 1 {
                    EdgeFeedbackView(feedback: feedback)
                        .frame(width: status.width, height: status.height)
                        .position(x: status.midX, y: area.height - status.midY)
                }
            }
            try FeaturesFixture.render(content, size: area.size, dark: true,
                                       to: directory.appendingPathComponent("fan-cluster-\(index).png"), settle: 0.6)
        }
    }

    func testRenderFanOffscreen() async throws {
        guard let output = ProcessInfo.processInfo.environment["WHYTAP_EDGE_RENDER_DIR"] else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        IslandHoverGlass.drawsLegacyPathForReview = true
        defer { IslandHoverGlass.drawsLegacyPathForReview = false }
        for (index, side) in (sides + [.right, .left, .right, .top]).enumerated() {
            let model = EdgeFanModel()
            let recording = index == 1 || index == 4 || index == 7
            model.layout = EdgeFanLayout(anchor: EdgeAnchor(side: side, fraction: index == 7 ? 0 : 0.5),
                                         slots: slots, recording: recording, in: area)
            model.status = EdgeFanStatus(permitsHover: true, recording: recording, dimmed: false)
            model.expanded = index < 4 || index == 7
            if model.expanded { model.hovered = .tool(.notes) }
            let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
            if index == 5 {
                try await Task.sleep(for: .milliseconds(50))
                model.status.voice = .dropVoice
                flow.dropPhaseChanged(.recording)
                flow.dropTranscriptUpdated("Take the train at five")
            }
            let view = EdgeFanView(model: model, flow: flow)
                .background(Color(nsColor: .systemGray))
            let host = NSHostingView(rootView: view)
            let size = model.layout.size
            host.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: size.width, height: size.height),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: directory.appendingPathComponent("fan-\(index).png"))
            XCTAssertFalse(window.isVisible)
            window.contentView = nil
            window.close()
        }
    }
}
