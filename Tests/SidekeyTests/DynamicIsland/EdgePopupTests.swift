import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgePopupTests: XCTestCase {
    func testPopupCoordinatorKeepsNativeRequestsAndRestoresNotchPlacement() {
        let area = CGRect(x: -20000, y: -20000, width: 1200, height: 720)
        var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area,
                                            safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        let edge = EdgeAnchor(side: .top, fraction: 0.5)
        screen.edge = edge
        var next: EdgePopupLayout?
        let coordinator = EdgePopupCoordinator(screen: { screen }, publish: { layout, _ in next = layout })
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
        coordinator.position(approval, for: .approval, fallback: fallback)
        coordinator.position(question, for: .replacement, fallback: fallback)
        let frames = [approval.frame, question.frame]
        XCTAssertFalse(approval.frame.intersects(question.frame))
        XCTAssertEqual(next?.occupied, frames)
        coordinator.follow(EdgePopupLayout(anchor: edge, voice: true), feedback: EdgeFeedback(mode: .smart))
        XCTAssertEqual(frames, [approval.frame, question.frame])
        coordinator.remove(question, for: .replacement)
        XCTAssertEqual(next?.occupied, [approval.frame])
        screen.edge = nil
        coordinator.follow(nil)
        coordinator.position(approval, for: .approval, fallback: fallback)
        XCTAssertEqual(approval.frame, fallback)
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
                coordinator.position(history, for: .caseHistory, fallback: card.insetBy(dx: -32, dy: -32), padding: 32)
                let file = CGRect(x: 0, y: 0, width: 340, height: 84)
                coordinator.position(drop, for: .fileDrop, fallback: file.insetBy(dx: -12, dy: -12), padding: 12)
                let full = CGRect(x: 0, y: 0, width: 340, height: 76)
                coordinator.position(input, for: .inputBlocker, fallback: CGRect(x: 0, y: 0, width: 38, height: 38),
                                     expandedSize: full.size)
                let icon = input.frame
                coordinator.position(input, for: .inputBlocker, fallback: full, expandedSize: full.size)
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

    func testAnswerControlsAndDismissalShareOneDisc() {
        let edge = EdgeAnchor(side: .right, fraction: 0.5)
        let layout = EdgeFanLayout(anchor: edge, slots: [.clipboard])
        let full = layout.rect(.closeAnswer, open: true)
        let point = CGPoint(x: full.midX, y: full.midY)
        XCTAssertNil(layout.target(at: point, open: false))
        for open in [true, false] {
            XCTAssertEqual(layout.target(at: point, open: open, closesAnswer: true), .closeAnswer)
        }
        XCTAssertEqual(layout.target(at: point, open: true), .orb)
        let hidden = CGRect(x: 0, y: 180, width: 140, height: 38)
        let card = CGRect(x: 0, y: 32, width: 292, height: 96)
        let frames = IslandPanelMouseEventPolicy.activeFrames(
            compactFrame: hidden, expandedFrame: .zero, leftNotificationFrame: .zero,
            musicStripFrame: .zero, agentSurfaceFrames: [card], idleHidden: false,
            expanded: false, notificationActive: false, musicStripActive: false, showsCompact: false)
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
                                                     in: area, expanded: false)
                        var layout = EdgePopupLayout(anchor: edge, voice: true, answerRing: true, occupied: [reply])
                        let orb = edge.orbCenter(in: area)
                        // The orb and the line below it are separate. A
                        // timer may sit alongside the orb, over the line.
                        let voice: [CGRect]
                        if side.horizontal {
                            let x = min(area.maxX - 276, max(area.minX + 6, orb.x - 135))
                            voice = [CGRect(x: x, y: side == .top ? orb.y - 100 : orb.y + 64, width: 270, height: 36),
                                     CGRect(x: orb.x - 24, y: side == .top ? orb.y - 56 : orb.y + 8, width: 48, height: 48)]
                        } else {
                            voice = [CGRect(x: side == .left ? orb.x : orb.x - 212,
                                            y: orb.y - 24, width: 212, height: 48)]
                        }
                        XCTAssertFalse(voice.contains(where: reply.intersects), "\(edge) \(reply)")
                        XCTAssertTrue(area.contains(reply))
                        let sizes: [(EdgePopupLayout.Kind, CGSize)] = [
                            (.request, CGSize(width: 310, height: 165)),
                            (.request, CGSize(width: 310, height: 32)),
                            (.request, CGSize(width: 310, height: 120)),
                            (.notification, CGSize(width: 250, height: 32)),
                            (.status, CGSize(width: 208, height: 32))
                        ]
                        for (kind, size) in sizes {
                            let frame = layout.place(size, in: area, kind: kind)
                            if kind == .request {
                                var silent = layout
                                silent.voice = false
                                XCTAssertEqual(frame, silent.place(size, in: area, kind: kind))
                            }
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
        await response.consume(AsyncStream { stream in
            stream.yield(.summaryDelta(text: "Да, твоё сообщение дошло."))
            stream.finish()
        })
        response.showTitle("Привет, ты меня слышишь?")
        flow.refreshFromResponseStore()
        let answer = IslandAgentAnswerPanelView(responseStore: response, linksSelection: UsefulLinksSelectionState(),
                                                panelWidth: EdgeAnchor.answerWidth)
            .environment(\.islandEdgeStyle, true)
        let event = LocalNotificationEvent(id: "fixture", source: "whytap", sourceName: "Whytap",
            title: "Whytap", body: "Notes are ready", link: nil, timestamp: Date(),
            customDuration: 8, customTint: "#299FD6", customLogo: "bell.fill")
        let pill = IslandNotificationPill(event: event, deadline: Date().addingTimeInterval(6), duration: 8)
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
        for (index, side) in [IslandPosition.right, .right, .right, .top, .bottom, .left].enumerated() {
            let speaking = index > 0
            let busy = index > 1
            let area = CGRect(x: 0, y: 0, width: side.horizontal ? 850 : 580, height: side.horizontal ? 490 : 580)
            let edge = EdgeAnchor(side: side, fraction: 0.5)
            let model = EdgeFanModel()
            model.status = EdgeFanStatus(permitsHover: true, recording: busy, dimmed: false,
                                          voice: speaking ? .dropVoice : nil, closesAnswer: true)
            model.layout = EdgeFanLayout(anchor: edge, slots: [], in: area)
            if speaking {
                flow.dropPhaseChanged(.recording)
                flow.dropTranscriptUpdated("Текст диктовки")
            }
            let fan = edge.fanFrame(in: area)
            let reply = edge.answerFrame(replySize, in: area, expanded: false)
            var layout = EdgePopupLayout(anchor: edge, voice: speaking, answerRing: true, occupied: [reply])
            let question = layout.place(promptSize, in: area, kind: .request)
            layout.occupied.append(question)
            let message = layout.place(pillSize, in: area)
            let feedback = EdgeFeedback(mode: .fast, elapsed: "12:45")
            let notification = CGRect(x: message.minX - IslandNotificationPill.panelLeadingOverflow,
                                      y: message.minY - IslandNotificationPill.panelBottomOverflow,
                                      width: message.width + IslandNotificationPill.panelLeadingOverflow + 8,
                                      height: message.height + IslandNotificationPill.panelBottomOverflow)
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
