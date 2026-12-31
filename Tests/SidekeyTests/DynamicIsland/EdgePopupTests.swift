import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgePopupTests: XCTestCase {
    func testPanelsCenterOnTheActualEdgeAndClampOnlyAtScreenLimits() {
        let area = CGRect(x: -1536.5, y: 58.5, width: 1440, height: 900)
        for side in [IslandPosition.left, .right, .top, .bottom] {
            for fraction: CGFloat in [0, 0.03, 0.37, 0.5, 0.73, 0.98, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let center = edge.orbCenter(in: area)
                let cluster = EdgePopupLayout(anchor: edge)
                func check(_ rect: CGRect, margin: CGFloat, leading: CGFloat = 0,
                           file: StaticString = #filePath, line: UInt = #line) {
                    let half = (side.horizontal ? rect.width : rect.height) / 2
                    let low = (side.horizontal ? area.minX : area.minY) + margin + leading + half
                    let high = (side.horizontal ? area.maxX : area.maxY) - margin - half
                    let ideal = side.horizontal ? center.x : center.y
                    XCTAssertTrue(area.contains(rect), file: file, line: line)
                    XCTAssertEqual(side.horizontal ? rect.midX : rect.midY, min(high, max(low, ideal)),
                                   accuracy: 0.5, "\(edge) \(rect)", file: file, line: line)
                }
                let card = CGSize(width: 310, height: 173)
                for request in EdgePopupCoordinator.Request.allCases {
                    check(cluster.place(card, in: area, kind: request.kind), margin: side.horizontal ? 10 : 3)
                }
                check(edge.answerFrame(card, in: area, expanded: false, voice: false), margin: side.horizontal ? 10 : 3,
                      leading: side.horizontal ? IslandFrameLayout.answerCloseReach : 0)
                for mode in IslandHoverPanelMode.allCases where mode != .controls {
                    let fan = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false,
                                             drawerOpen: true, command: mode.edgeTool)
                    let layout = EdgeCommandLayout(anchor: edge, in: area, compact: edge.compactFrame(in: area),
                        presentation: EdgePresentation(fan: fan, showsIsland: true, wide: false, leading: edge.opensRight),
                        bandHeight: IslandView.hoverPanelHeight(for: mode), wingWidth: 0, answerSize: .zero)
                    if mode == .brightness && !side.horizontal {
                        // The 88 pt Display panel aligns its track with the ring. Measure from
                        // the top through the inset, action row, gap and half of the 24 pt slider.
                        let trackFromTop: CGFloat = 4 + 26 + 5 + 12
                        let drawer = layout.drawer
                        XCTAssertEqual(drawer.height, 88, accuracy: 0.5)
                        XCTAssertTrue(area.insetBy(dx: 10, dy: 10).contains(drawer), "\(edge) \(drawer)")
                        let lower = area.minY + 10 + (88 - trackFromTop)
                        let upper = area.maxY - 10 - trackFromTop
                        XCTAssertEqual(drawer.maxY - trackFromTop, min(upper, max(lower, center.y)),
                                       accuracy: 0.5, "\(edge) \(drawer)")
                    } else {
                        check(layout.drawer, margin: 10)
                    }
                }
            }
        }
    }

    func testTranslationResizePublishesOnceWithOrWithoutSynchronousFollow() {
        let area = CGRect(x: -20000, y: -20000, width: 1200, height: 720)
        let edge = EdgeAnchor(side: .right, fraction: 0.5)
        var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area,
                                            safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        screen.edge = edge
        var updates = [[CGRect]]()
        let coordinator = EdgePopupCoordinator(screen: { screen }, publish: { layout, _ in
            updates.append(layout?.occupied ?? [])
        })
        let initial = EdgePopupLayout(anchor: edge)
        coordinator.follow(initial)
        updates.removeAll()
        coordinator.onTranslationChange = { [weak coordinator] in coordinator?.follow(initial) }
        let first = CGRect(x: area.midX, y: area.midY, width: 310, height: 130)
        coordinator.reserveTranslation([first])
        coordinator.reserveTranslation([first])
        XCTAssertEqual(updates, [[first]])
        coordinator.onTranslationChange = {}
        let second = first.insetBy(dx: 0, dy: -10)
        coordinator.reserveTranslation([second])
        coordinator.onTranslationChange = nil
        coordinator.reserveTranslation([])
        XCTAssertEqual(updates, [[first], [second], []])
    }

    func testOnlyAnActualConflictMovesThePanelByTheSmallestDistance() {
        let area = CGRect(x: -1800, y: -900, width: 1440, height: 900)
        for side in [IslandPosition.left, .right, .top, .bottom] {
            let edge = EdgeAnchor(side: side, fraction: 0.47)
            let size = CGSize(width: 310, height: 172)
            var cluster = EdgePopupLayout(anchor: edge)
            let idle = cluster.place(size, in: area, kind: .request)
            let blocker = idle.offsetBy(dx: side.horizontal ? size.width - 4 : 0,
                                         dy: side.horizontal ? 0 : size.height - 4)
            cluster.occupied = [blocker]
            let free = cluster.place(size, in: area, kind: .request)
            XCTAssertFalse(blocker.intersects(free))
            XCTAssertEqual(free, idle.offsetBy(dx: side.horizontal ? -16 : 0, dy: side.horizontal ? 0 : -13))
            cluster.occupied = [CGRect(x: area.midX - 20, y: area.midY - 20, width: 40, height: 40)]
            XCTAssertEqual(cluster.place(size, in: area, kind: .request), idle)
        }
    }

    func testOpeningToolsAndRepliesAvoidsAnExistingDetachedPanel() {
        let area = CGRect(x: -1584, y: 58, width: 1440, height: 900)
        for side in [IslandPosition.left, .right, .top, .bottom] {
            let edge = EdgeAnchor(side: side, fraction: 0.41)
            let fan = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false,
                                    drawerOpen: true, command: .caseVault)
            func command(_ occupied: [CGRect]) -> EdgeCommandLayout {
                EdgeCommandLayout(anchor: edge, in: area, compact: edge.compactFrame(in: area),
                    presentation: EdgePresentation(fan: fan, showsIsland: true, wide: false, leading: edge.opensRight),
                    bandHeight: 208, wingWidth: 0, answerSize: .zero, occupied: occupied)
            }
            let centered = command([]).drawer
            let far = CGRect(x: area.midX - 20, y: area.midY - 20, width: 40, height: 40)
            XCTAssertEqual(command([far]).drawer, centered)
            let saved = centered.insetBy(dx: 20, dy: 20)
            let moved = command([saved])
            XCTAssertFalse(moved.drawer.intersects(saved))
            XCTAssertTrue(area.contains(moved.drawer))
            XCTAssertEqual(moved.drawer, IslandHoverPanelHitZone(compactFrame: moved.compact, bandHeight: 208).drawerFrame)
            let reply = edge.answerFrame(centered.size, in: area, expanded: false, voice: false, occupied: [saved])
            XCTAssertFalse(reply.intersects(saved))
            XCTAssertTrue(area.contains(reply))
        }
    }

    /// Real coordinator frames, including the still-open prompt on a display change.
    func testCompanionsFollowFourEdgesAcrossDisplays() throws {
        _ = NSApplication.shared
        let suggestion = SwitchSuggestion(typed: "ghbdtn", converted: "привет")
        let question = SwitchExceptionView(suggestion: suggestion, width: 310, onAnswer: { _ in XCTFail() })
            .environment(\.islandEdgeStyle, true)
        let questionSize = NSHostingView(rootView: question).fittingSize
        let event = LocalNotificationEvent(id: "test", source: "test", sourceName: "Whytap",
            title: "Whytap", body: "Saved to History", link: nil, timestamp: .now, customLogo: "bell.fill")
        let width = IslandNotificationPill.fittedWidth(for: event, isTask: false)
        func display(_ laptop: Bool) -> IslandScreenDescriptor {
            let frame = laptop ? CGRect(x: -21000, y: -22000, width: 1440, height: 900)
                : CGRect(x: -21800, y: -21900, width: 800, height: 1280)
            let inset: CGFloat = laptop ? 38 : 24
            let visible = CGRect(x: frame.minX, y: frame.minY + 56, width: frame.width,
                                 height: frame.height - inset - 56)
            return IslandScreenDescriptor(uuid: laptop ? "internal" : "external", frame: frame, visibleFrame: visible,
                safeAreaTopInset: laptop ? inset : 0,
                auxiliaryTopLeftArea: laptop ? CGRect(x: frame.minX, y: visible.maxY, width: 630, height: inset) : nil,
                auxiliaryTopRightArea: laptop ? CGRect(x: frame.maxX - 630, y: visible.maxY, width: 630, height: inset) : nil)
        }
        var screen = display(true)
        var placement: EdgePopupLayout?
        let coordinator = EdgePopupCoordinator(screen: { screen }, publish: { layout, _ in placement = layout })
        let meeting = NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        let replacement = NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        coordinator.position(replacement, for: .replacement, size: questionSize)
        coordinator.position(meeting, for: .meeting, size: EdgeMeetingRibbon.detected.size)
        for side in [IslandPosition.left, .top, .right, .bottom] {
            let anchor = EdgeAnchor(side: side, fraction: 0.47)
            for laptop in [true, false] {
                screen = display(laptop)
                screen.edge = anchor
                let area = screen.visibleFrame
                let desk = screen.frame
                // A resize can precede follow() while the descriptor is already new.
                coordinator.position(meeting, for: .meeting, size: EdgeMeetingRibbon.detected.size)
                let disjoint = [meeting.frame, replacement.frame]
                XCTAssertEqual(placement?.occupied, disjoint)
                XCTAssertTrue(disjoint.allSatisfy(area.contains))
                coordinator.follow(EdgePopupLayout(anchor: anchor))
                XCTAssertEqual(placement?.occupied, disjoint)
                let notify = IslandFrameLayout.notificationPanelFrame(on: screen, pillWidth: width, companions: placement)
                XCTAssertTrue(area.contains(notify))
                XCTAssertFalse(meeting.frame.intersects(replacement.frame))
                XCTAssertFalse(disjoint.contains(where: notify.intersects))
                XCTAssertFalse(meeting.isVisible || replacement.isVisible)
                guard let directory = FeaturesFixture.renderDirectory else { continue }
                let model = EdgeFanModel()
                model.layout = EdgeFanLayout(anchor: anchor, slots: [], in: area)
                model.status = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, hasRequest: true)
                let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
                let fan = anchor.fanFrame(in: area, size: model.layout.size)
                func place(_ rect: CGRect) -> CGPoint {
                    CGPoint(x: rect.midX - desk.minX, y: desk.maxY - rect.midY)
                }
                let view = ZStack(alignment: .topLeading) {
                    LinearGradient(colors: [Color(red: 0.11, green: 0.14, blue: 0.25),
                                             Color(red: 0.34, green: 0.46, blue: 0.59)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Color.white.opacity(0.14).frame(height: desk.maxY - area.maxY)
                    if laptop {
                        UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10)
                            .fill(.black).frame(width: 180, height: 38).position(x: desk.width / 2, y: 19)
                    }
                    EdgeFanView(model: model, flow: flow, meeting: AppState()).position(place(fan))
                    EdgeMeetingPrompt(side: side, deadline: .now.addingTimeInterval(20),
                                      maximumWidth: MeetingPillPanel.edgeWidth(on: screen), reduced: true) { _ in }
                        .position(place(meeting.frame))
                    question.position(place(replacement.frame))
                    IslandNotificationPill(event: event, deadline: .now.addingTimeInterval(8), duration: 8, side: side)
                        .content(progress: 0.75, hovered: false)
                        .padding(IslandNotificationPill.panelInsets(side: side)).position(place(notify))
                }
                let name = "desktop-\(side.rawValue)-\(Int(desk.width)).png"
                try FeaturesFixture.render(view.frame(width: desk.width, height: desk.height), size: desk.size, dark: true,
                                           to: directory.appendingPathComponent(name))
            }
        }
    }

    func testRenderCenteredCase() throws {
        guard let directory = FeaturesFixture.renderDirectory else { return }
        let area = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let request = CaseApprovalRequest(appName: "Codex", projectName: "Demo", keyNames: ["DEMO_KEY"],
                                          command: "npm test", timedMinutes: 15)
        let card = CaseApprovalView(request: request, width: 310, pendingCount: 0, isArmed: true,
                                    onChoose: { _ in XCTFail() }).environment(\.islandEdgeStyle, true)
        let size = CGSize(width: 310, height: ceil(NSHostingView(rootView: card).fittingSize.height))
        XCTAssertGreaterThan(size.height, 60)
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
        let scenarios: [(IslandPosition, CGFloat, Bool)] = [
            (.left, 0.47, false), (.right, 0.47, false), (.top, 0.47, false), (.bottom, 0.47, false),
            (.right, 1, false), (.right, 0.47, true)
        ]
        for (side, fraction, speaking) in scenarios {
            if speaking {
                flow.agentPhaseChanged(.idle)
                flow.dropPhaseChanged(.recording)
                flow.dropTranscriptUpdated("Проверяю расположение панелей")
            }
            let edge = EdgeAnchor(side: side, fraction: fraction)
            let model = EdgeFanModel()
            model.layout = EdgeFanLayout(anchor: edge, slots: [], in: area)
            model.status = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false,
                                         voice: speaking ? .dropVoice : nil, hasRequest: true)
            let fan = edge.fanFrame(in: area, size: model.layout.size)
            let frame = EdgePopupLayout(anchor: edge, voice: speaking).place(size, in: area, kind: .request)
            let content = ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(white: 0.93), Color(white: 0.68)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                EdgeFanView(model: model, flow: flow, meeting: AppState())
                    .position(x: fan.midX, y: area.height - fan.midY)
                card.position(x: frame.midX, y: area.height - frame.midY)
            }
            let suffix = speaking ? "-voice" : fraction == 1 ? "-corner" : ""
            let url = directory.appendingPathComponent("case-\(side.rawValue)\(suffix).png")
            try FeaturesFixture.render(content, size: area.size, dark: true, to: url, settle: 0.5)
        }
    }

    func testPopupCoordinatorKeepsNativeRequestsWhenTheHostHidesAndMoves() {
        let area = CGRect(x: -20000, y: -20000, width: 1200, height: 720)
        var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area,
                                            safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        let edge = EdgeAnchor(side: .top, fraction: 0.5)
        screen.edge = edge
        var next: EdgePopupLayout?
        var feedback: EdgeFeedback?
        let coordinator = EdgePopupCoordinator(screen: { screen }, publish: { next = $0; feedback = $1 })
        let fallback = CGRect(x: area.midX, y: area.midY, width: 310, height: 130)
        func panel() -> NSPanel {
            let panel = NSPanel(contentRect: fallback, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
            panel.isReleasedWhenClosed = false
            return panel
        }
        let approval = panel(), question = panel()
        defer { approval.close(); question.close() }
        coordinator.follow(EdgePopupLayout(anchor: edge))
        coordinator.position(approval, for: .approval, size: fallback.size)
        coordinator.position(question, for: .replacement, size: fallback.size)
        let frames = [approval.frame, question.frame]
        XCTAssertFalse(approval.frame.intersects(question.frame))
        XCTAssertEqual(next?.occupied, frames)
        coordinator.follow(EdgePopupLayout(anchor: edge, voice: true), feedback: EdgeFeedback(mode: .smart))
        let input = edge.inputLayout(in: area)
        let strip = input.strip(width: input.maximumWidth)
        XCTAssertTrue(frames[0].intersects(strip))
        XCTAssertEqual(coordinator.commandFrames, [strip])
        XCTAssertFalse(approval.frame.intersects(strip))
        XCTAssertFalse(question.frame.intersects(strip))
        XCTAssertFalse(approval.frame.intersects(question.frame))
        coordinator.follow(EdgePopupLayout(anchor: edge))
        XCTAssertTrue(coordinator.commandFrames.isEmpty)
        XCTAssertEqual(frames, [approval.frame, question.frame])
        coordinator.remove(question, for: .replacement)
        XCTAssertEqual(next?.occupied, [approval.frame])
        coordinator.follow(EdgePopupLayout(anchor: edge, voice: true), feedback: EdgeFeedback(mode: .smart))
        coordinator.follow(nil)
        XCTAssertEqual(feedback, EdgeFeedback())
        XCTAssertEqual(next?.occupied, [approval.frame])
        XCTAssertEqual(approval.frame, frames[0])
        XCTAssertTrue(coordinator.commandFrames.isEmpty)

        for side in [IslandPosition.left, .bottom, .top, .right] {
            let external = area.offsetBy(dx: area.width, dy: -200)
            screen = IslandScreenDescriptor(uuid: "external", frame: external, visibleFrame: external,
                                              safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
            screen.edge = EdgeAnchor(side: side, fraction: 0.25)
            coordinator.position(approval, for: .approval, size: fallback.size)
            XCTAssertEqual(approval.frame, EdgePopupLayout(anchor: screen.edge).place(
                fallback.size, in: external, kind: .request))
            XCTAssertEqual(next?.occupied, [approval.frame])
            let notify = IslandFrameLayout.notificationPanelFrame(on: screen, companions: next)
            XCTAssertFalse(approval.frame.intersects(notify))
            coordinator.follow(EdgePopupLayout(anchor: screen.edge, occupied: [notify]))
            XCTAssertEqual(next?.occupied.first, notify)
        }
        coordinator.follow(nil)
        coordinator.remove(approval, for: .approval)
        XCTAssertNil(next)
        XCTAssertFalse(approval.isVisible || question.isVisible)
    }

    func testSecondaryWindowsFollowTheCommandAndKeepTheHoverIconStill() {
        let area = CGRect(x: -20000, y: -20000, width: 1120, height: 720)
        var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area,
                                            safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        var placed: [CGRect] = []
        let coordinator = EdgePopupCoordinator(screen: { screen }, publish: { layout, _ in placed = layout?.occupied ?? [] })
        let card = CGRect(x: area.midX, y: area.midY, width: 430, height: 42)
        func panel() -> NSPanel {
            let panel = NSPanel(contentRect: card, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
            panel.isReleasedWhenClosed = false
            return panel
        }
        let history = panel(), input = panel(), drop = panel()
        defer { history.close(); input.close(); drop.close() }
        for side in [IslandPosition.left, .right, .bottom, .top] {
            for fraction: CGFloat in [0, 0.5, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                screen.edge = edge
                let cluster = EdgePopupLayout(anchor: edge, answerRing: true)
                let command = cluster.place(CGSize(width: 310, height: 314), in: area)
                coordinator.follow(EdgePopupLayout(anchor: edge, answerRing: true, occupied: [command]))
                coordinator.position(history, for: .caseHistory, size: card.size, padding: 32)
                let file = CGRect(x: 0, y: 0, width: 340, height: 84)
                coordinator.position(drop, for: .fileDrop, size: file.size, padding: 12)
                let full = CGRect(x: 0, y: 0, width: 340, height: 76)
                coordinator.position(input, for: .inputBlocker, size: CGSize(width: 38, height: 38),
                                     expandedSize: full.size)
                let icon = input.frame
                coordinator.position(input, for: .inputBlocker, size: full.size, expandedSize: full.size)
                XCTAssertTrue(input.frame.contains(icon), "Hover must stay inside the label")
                XCTAssertEqual(edge.opensRight ? icon.minX : icon.maxX, edge.opensRight ? input.frame.minX : input.frame.maxX)
                XCTAssertEqual(placed, [command, drop.frame.insetBy(dx: 12, dy: 12),
                                        history.frame.insetBy(dx: 32, dy: 32), input.frame])
                for (i, frame) in placed.enumerated() {
                    XCTAssertTrue(area.contains(frame))
                    XCTAssertFalse(placed.prefix(i).contains(where: { $0.intersects(frame) }))
                }
                coordinator.remove(drop, for: .fileDrop)
                coordinator.remove(history, for: .caseHistory)
                coordinator.remove(input, for: .inputBlocker)
                XCTAssertEqual(placed, [command])
            }
        }
    }

    func testAnswerCloseAndEdgeAreSeparateTargets() {
        let edge = EdgeAnchor(side: .right, fraction: 0.5)
        let layout = EdgeFanLayout(anchor: edge, slots: [.clipboard])
        let close = layout.rect(.closeAnswer, open: false)
        let point = CGPoint(x: close.midX, y: close.midY)
        XCTAssertNil(layout.target(at: point, open: false))
        XCTAssertEqual(layout.target(at: point, open: false, closesAnswer: true), .closeAnswer)
        XCTAssertEqual(layout.target(at: point, open: true, closesAnswer: true), .orb, "Open tools own the ring")
        XCTAssertNil(layout.target(at: CGPoint(x: close.minX + 0.5, y: close.minY + 0.5), open: false, closesAnswer: true),
                     "The transparent corner belongs to the app underneath")
        let light = layout.rect(.orb, open: false)
        for x in [light.midX, layout.size.width] {
            XCTAssertEqual(layout.target(at: CGPoint(x: x, y: light.midY), open: false, closesAnswer: true), .orb)
        }
        let hidden = CGRect(x: 0, y: 180, width: 140, height: 38)
        let card = CGRect(x: 0, y: 32, width: 292, height: 96)
        let frames = IslandPanelMouseEventPolicy.activeFrames(
            compactFrame: hidden, expandedFrame: .zero, leftNotificationFrame: .zero,
            agentSurfaceFrames: [card], idleHidden: false,
            expanded: false, notificationActive: false, showsCompact: false)
        XCTAssertEqual(frames, [card])
    }

    func testVoiceAnswerAndDecisionsStaySeparateOnThePerimeter() {
        for area in [CGRect(x: -1440, y: -405, width: 1440, height: 812),
                     CGRect(x: 300, y: 50, width: 1024, height: 640)] {
            for side in [IslandPosition.left, .right, .bottom, .top] {
                for fraction: CGFloat in [0, 0.03, 0.32, 0.5, 0.73, 0.96, 1] {
                    let edge = EdgeAnchor(side: side, fraction: fraction)
                    for height: CGFloat in [72, 210, 480] {
                        let reply = edge.answerFrame(CGSize(width: EdgeAnchor.answerWidth, height: height),
                                                     in: area, expanded: false, voice: true)
                        var layout = EdgePopupLayout(anchor: edge, voice: true, answerClose: true, occupied: [reply])
                        let input = edge.inputLayout(in: area)
                        let voice = [input.ring, input.strip(width: input.maximumWidth)]
                        XCTAssertFalse(voice.contains(where: reply.intersects), "\(edge) \(reply)")
                        XCTAssertTrue(area.contains(reply))
                        let sizes: [(EdgePopupLayout.Kind, CGSize)] = [
                            (.request, CGSize(width: 310, height: 165)),
                            (.request, EdgeMeetingRibbon.reconnect(179).size),
                            (.request, CGSize(width: 310, height: 120)),
                            (.notification, CGSize(width: 250, height: 32)),
                            (.status, CGSize(width: 208, height: 32))
                        ]
                        for (kind, size) in sizes {
                            let frame = layout.place(size, in: area, kind: kind)
                            XCTAssertTrue(area.contains(frame))
                            XCTAssertFalse(layout.occupied.contains(where: frame.intersects),
                                           "\(area.size) \(edge) \(kind) \(frame) \(layout.occupied)")
                            XCTAssertFalse(voice.contains(where: frame.intersects), "\(edge) \(kind) \(frame)")
                            layout.occupied.append(frame)
                        }
                    }
                }
            }
        }
    }

    func testRenderPopupCombinations() async throws {
        guard let directory = FeaturesFixture.renderDirectory else { return }
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
        let response = flow.responseStoreForViews
        let meeting = AppState()
        meeting.updateMeetingRecordingState(audioLevel: 0.2, duration: 765, paused: false)
        let link = ActionItem.link(url: try XCTUnwrap(URL(string: "https://github.com/example")),
                                   description: "Профиль на GitHub", provider: "github")
        await response.consume(AsyncStream { stream in
            stream.yield(.finalAnswer(text: "Вот ссылка на профиль разработчика."))
            stream.yield(.blockComplete(.usefulActions(.init(items: [link]))))
            stream.yield(.done(sources: []))
            stream.finish()
        })
        response.showTitle("Где посмотреть репозитории?")
        flow.refreshFromResponseStore()
        let answer = IslandAgentAnswerPanelView(responseStore: response, linksSelection: UsefulLinksSelectionState(items: [link]),
                                                panelWidth: EdgeAnchor.answerWidth)
            .environment(\.islandEdgeStyle, true)
        let event = LocalNotificationEvent(id: "fixture", source: "whytap", sourceName: "Whytap",
            title: "Whytap", body: "Notes are ready", link: nil, timestamp: Date(),
            customDuration: 8, customTint: "#299FD6", customLogo: "bell.fill")
        let pill = IslandNotificationPill(event: event, deadline: Date().addingTimeInterval(6), duration: 8, side: .right)
            .content(progress: 0.75, hovered: false)
        let prompt = SwitchExceptionView(suggestion: SwitchSuggestion(typed: "ghbdtn", converted: "привет"),
                                         width: 310, onAnswer: { _ in })
            .environment(\.islandEdgeStyle, true)
        try await Task.sleep(for: .milliseconds(500))
        var replyHeight: CGFloat = 0
        let measure = answer.fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { replyHeight = $0 }
            .frame(width: EdgeAnchor.answerWidth, height: 480, alignment: .top)
        try FeaturesFixture.render(measure, size: NSSize(width: EdgeAnchor.answerWidth, height: 480), dark: true)
        let replySize = CGSize(width: EdgeAnchor.answerWidth, height: ceil(replyHeight))
        let promptSize = CGSize(width: 310, height: ceil(NSHostingView(rootView: prompt).fittingSize.height))
        let pillSize = CGSize(width: ceil(NSHostingView(rootView: pill).fittingSize.width), height: 32)
        XCTAssertGreaterThan(replySize.height, 40)
        for (index, side) in [IslandPosition.right, .right, .right, .top, .bottom, .left,
                              .left, .top, .bottom, .left, .left].enumerated() {
            // The last five show an answer beside the light: at rest, during
            // a task in a meeting and while a task is running.
            let speaking = (1...5).contains(index)
            let busy = (2...5).contains(index) || index == 9
            let area = CGRect(x: 0, y: 0, width: side.horizontal ? 850 : 580, height: side.horizontal ? 490 : 580)
            let edge = EdgeAnchor(side: side, fraction: 0.5)
            let model = EdgeFanModel()
            model.status = EdgeFanStatus(permitsHover: true, recording: busy, dimmed: false,
                                          voice: speaking ? .dropVoice : nil, agentWorking: index >= 9,
                                          closesAnswer: true, showsAnswerEscape: !speaking)
            model.layout = EdgeFanLayout(anchor: edge, slots: [], in: area)
            if speaking {
                flow.dropPhaseChanged(.recording)
                flow.dropTranscriptUpdated("Текст диктовки")
            }
            let fan = edge.fanFrame(in: area)
            let reply = edge.answerFrame(replySize, in: area, expanded: false, voice: speaking)
            var layout = EdgePopupLayout(anchor: edge, voice: speaking, answerClose: true, occupied: [reply])
            let question = layout.place(promptSize, in: area, kind: .request)
            layout.occupied.append(question)
            let message = layout.place(pillSize, in: area)
            let feedback = EdgeFeedback(mode: .fast, elapsed: "12:45")
            let notification = IslandNotificationPill.panelFrame(around: message, side: side)
            let status = layout.place(try XCTUnwrap(feedback.size), in: area, avoiding: notification, kind: .status)
            let content = ZStack(alignment: .topLeading) {
                Color(white: 0.96)
                EdgeFanView(model: model, flow: flow, meeting: meeting)
                    .position(x: fan.midX, y: area.height - fan.midY)
                answer.position(x: reply.midX, y: area.height - reply.midY)
                if busy {
                    prompt.position(x: question.midX, y: area.height - question.midY)
                    pill.position(x: message.midX, y: area.height - message.midY)
                    EdgeFeedbackView(feedback: feedback)
                        .frame(width: status.width, height: status.height)
                        .position(x: status.midX, y: area.height - status.midY)
                }
            }
            try FeaturesFixture.render(content, size: area.size, dark: true,
                                       to: directory.appendingPathComponent("popup-\(index).png"), settle: 0.6)
        }
    }
}
