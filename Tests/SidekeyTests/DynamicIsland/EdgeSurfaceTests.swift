import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeSurfaceTests: XCTestCase {
    private let sides: [IslandPosition] = [.left, .right, .top, .bottom]

    func testWaitingLightIsTransientAndDoesNotMaskRecording() {
        let open = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false)
        XCTAssertEqual(open.light, .idle)
        var asking = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, hasRequest: true)
        XCTAssertEqual(asking.light, .waiting)
        XCTAssertFalse(asking.showsFullRing)
        asking.recordingPaused = true
        XCTAssertEqual(asking.light, .waiting)
        let recording = EdgeFanStatus(permitsHover: true, recording: true, dimmed: false, hasRequest: true)
        XCTAssertEqual(recording.light, .recording)
        var paused = recording
        paused.recordingPaused = true
        XCTAssertEqual(paused.light, .paused)
    }

    func testNativeArrivalStaysInsideItsWindowWithNoMovementAtTheChosenEdge() {
        for side in sides {
            for size in [CGSize(width: 310, height: 36), CGSize(width: 910, height: 716)] {
                for anchor in [CGPoint.zero, CGPoint(x: 0.5, y: 0.5)] {
                    for flipped in [false, true] {
                        let transform = EdgeWindowArrival.start(size: size, anchor: anchor, flipped: flipped, side: side)
                        let x = size.width * anchor.x * (1 - transform.m11) + transform.m41
                        let y = size.height * anchor.y * (1 - transform.m22) + transform.m42
                        let farX = size.width * (1 - transform.m11) - x
                        let farY = size.height * (1 - transform.m22) - y
                        for margin in [x, y, farX, farY] {
                            XCTAssertGreaterThanOrEqual(margin, -0.001)
                            XCTAssertLessThanOrEqual(margin, 14.001)
                        }
                        if side.horizontal {
                            XCTAssertEqual((side == .top) == flipped ? y : farY, 0, accuracy: 0.001)
                        } else {
                            XCTAssertEqual(side == .left ? x : farX, 0, accuracy: 0.001)
                        }
                    }
                }
            }
        }
    }

    func testNativeArrivalDoesNotChangeFrameOrReplayOnFocusOrReduceMotion() throws {
        let frame = CGRect(x: -20000, y: -20000, width: 510, height: 342)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.close() }
        let view = try XCTUnwrap(window.contentView)
        let key = EdgeWindowArrival.key
        EdgeWindowArrival.prepare(window, from: .bottom, reduced: false)
        XCTAssertNotNil(view.layer?.animation(forKey: key))
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(window.frame, frame)
        EdgeWindowArrival.prepare(window, from: .bottom, reduced: true)
        XCTAssertNil(view.layer?.animation(forKey: key))
        EdgeWindowArrival.prepare(window, from: nil, reduced: false)
        XCTAssertNil(view.layer?.animation(forKey: key))
        let backdrop = NSView(frame: view.bounds)
        view.addSubview(backdrop)
        EdgeWindowArrival.prepare(window, from: .right, backdrop: backdrop, reduced: false)
        XCTAssertNotNil(backdrop.layer?.animation(forKey: key))
        XCTAssertNil(view.layer?.animation(forKey: key), "A field and its caret keep their scale")
        EdgeWindowArrival.prepare(window, from: .right, backdrop: backdrop, reduced: true)
        XCTAssertNil(backdrop.layer?.animation(forKey: key))
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
        EdgeWindowArrival.prepare(window, from: .right, reduced: false)
        XCTAssertNil(view.layer?.animation(forKey: key))
        XCTAssertFalse(window.isKeyWindow)
    }

    func testAClockOrKeyboardReadoutCanReplaceAnExitingStatus() async throws {
        let panel = EdgeFeedbackPanel(protected: true)
        defer { panel.dismiss(animated: false); panel.close() }
        let recording = EdgeFeedback(elapsed: "01:25:30")
        let target = CGRect(origin: CGPoint(x: -20000, y: -20000), size: try XCTUnwrap(recording.size))
        panel.present(recording, at: target, from: .bottom, reduced: false)
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(panel))
        panel.dismiss(animated: true)
        let paused = EdgeFeedback(keyboard: .init(label: "RU", undoable: true, token: 1),
                                  elapsed: "01:25:31", paused: true)
        let next = CGRect(origin: target.origin, size: try XCTUnwrap(paused.size))
        panel.present(paused, at: next, from: .left, reduced: false)
        try await Task.sleep(for: .milliseconds(210))
        XCTAssertEqual(panel.current, paused)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.hiding)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertEqual(panel.frame.size, EdgeStatusSlide.panelFrame(for: next, from: .left).size)
    }

    func testPromptCentersAtRestAndLeavesRoomForActiveDictationAtEveryEdgeAndCorner() {
        for area in [CGRect(x: -1490, y: -405, width: 1440, height: 812),
                     CGRect(x: 12, y: 38, width: 1024, height: 640)] {
            for side in sides {
                for fraction: CGFloat in [0, 0.02, 0.41, 0.5, 0.96, 1] {
                    let anchor = EdgeAnchor(side: side, fraction: fraction)
                    var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area, safeAreaTopInset: 0,
                        auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
                    screen.edge = anchor
                    let frame = MeetingPillPanel.suggestionFrame(on: screen)
                    let input = anchor.inputLayout(in: area)
                    XCTAssertEqual(frame.size, EdgeMeetingPrompt.size(on: side))
                    XCTAssertTrue(area.contains(frame))
                    if fraction == 0.5 {
                        XCTAssertEqual(side.horizontal ? frame.midX : frame.midY,
                                       side.horizontal ? input.ring.midX : input.ring.midY)
                    }
                    let recording = EdgePopupLayout(anchor: anchor, voice: true)
                        .place(frame.size, in: area, kind: .request)
                    XCTAssertTrue(area.contains(recording))
                    XCTAssertFalse(recording.intersects(input.ring))
                    XCTAssertFalse(recording.intersects(input.strip(width: input.maximumWidth)))
                }
            }
        }
    }

    func testPromptFitsWithoutGrowingWhenChoicesChange() {
        for gap: TimeInterval? in [nil, 7, 179] {
            let view = EdgeMeetingPrompt(side: .bottom, deadline: .now.addingTimeInterval(20), gap: gap, reduced: true) { _ in }
            XCTAssertEqual(NSHostingView(rootView: view).fittingSize, EdgeMeetingPrompt.size(on: .bottom))
        }
    }

    func testPromptTimesOutOnceWithReducedMotionAndWhenMoved() async throws {
        for reduced in [false, true] {
            var received: [MeetingNudgeAction] = []
            let deadline = Date().addingTimeInterval(0.35)
            func view(_ side: IslandPosition) -> some View {
                EdgeMeetingPrompt(side: side, deadline: deadline, gap: 42, reduced: reduced) { received.append($0) }
            }
            let host = NSHostingView(rootView: view(.left))
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: EdgeMeetingPrompt.size(on: .left)),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(130))
            XCTAssertTrue(received.isEmpty)
            host.rootView = view(.bottom)
            try await Task.sleep(for: .milliseconds(520))
            XCTAssertEqual(received, [.timedOut])
        }
    }

    func testRenderEdgeCompanions() throws {
        guard let directory = FeaturesFixture.renderDirectory else { return }
        let copied = CopiedToastController(schedule: { _, _ in })
        copied.show()
        let input = SecureInputHolderModel()
        input.edgeSide = .right
        input.trailingIcon = true
        input.hovered = true
        input.badge = SecureInputHolderBadge(app: nil)
        let metrics = SecureInputHolderMetrics.layout(label: input.badge?.label, height: input.height, maxWidth: 304)
        input.pillHeight = metrics.size.height
        input.wrapWidth = metrics.wrapWidth
        let request = CaseApprovalRequest(appName: "Terminal", projectName: "Demo", keyNames: ["TEST_KEY"],
                                          command: "swift test", timedMinutes: 15)
        let sample = SwitchSuggestion(typed: "ghbdtn", converted: "привет")
        let feedback = [
            EdgeFeedback(keyboard: .init(label: "RU", undoable: true, token: 1), elapsed: "01:25:30", paused: true),
            EdgeFeedback(mode: .smart, elapsed: "52:10"),
            EdgeFeedback(smartOnly: true)
        ]
        let message = "Couldn’t deliver"
        let questions = VStack(spacing: 12) {
            CaseApprovalView(request: request, width: 310, pendingCount: 0, isArmed: true, onChoose: { _ in })
            SwitchExceptionView(suggestion: sample, width: 310, onAnswer: { _ in })
            SwitchExceptionSavedView(suggestion: sample, width: 310, onUndo: {})
        }
        .environment(\.islandEdgeStyle, true)
        .frame(width: 368, height: 474)
        .background(Color(white: 0.91))
        try FeaturesFixture.render(questions, size: CGSize(width: 368, height: 474), dark: false,
                                   to: directory.appendingPathComponent("edge-questions.png"))
        let statuses = VStack(spacing: 14) {
            ForEach(feedback.indices, id: \.self) { i in
                EdgeFeedbackView(feedback: feedback[i])
                    .frame(width: feedback[i].size?.width, height: feedback[i].size?.height)
            }
            CopiedToastView(controller: copied, side: .right)
            SecureInputHolderView(model: input)
                .frame(width: metrics.size.width, height: metrics.size.height)
            IslandDeliveryFailureView(message: message, height: 36, onRetry: {}, onDismiss: {})
                .frame(width: IslandDeliveryFailureView.faceWidth(message: message), height: 36)
                .background { EdgePanelSurface(capsule: true) }
            HStack(spacing: 12) {
                IslandMeetingImportPill(status: .ready(UUID()), onOpen: { _ in })
                    .frame(width: 80, height: 34).background { EdgePanelSurface(capsule: true) }
                IslandMeetingImportPill(status: .refused(.unreadable), onOpen: { _ in })
                    .frame(width: 80, height: 34).background { EdgePanelSurface(capsule: true) }
                IslandJustUpdatedPill(displayVersion: "2.3.5", onDismiss: {})
                    .frame(width: 80, height: 34).background { EdgePanelSurface(capsule: true) }
            }
        }
        .environment(\.islandEdgeStyle, true)
        .frame(width: 368, height: 412)
        .background(LinearGradient(colors: [Color(red: 0.18, green: 0.22, blue: 0.32),
                                            Color(red: 0.38, green: 0.48, blue: 0.59)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing))
        try FeaturesFixture.render(statuses, size: CGSize(width: 368, height: 412), dark: true,
                                   to: directory.appendingPathComponent("edge-statuses.png"))
    }

    func testRenderEdgePrompts() throws {
        guard let directory = FeaturesFixture.renderDirectory else { return }
        let state = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        for (index, side) in sides.enumerated() {
            let work = CGRect(x: 0, y: 0, width: side.horizontal ? 668 : 530, height: 334)
            let anchor = EdgeAnchor(side: side, fraction: side.horizontal ? 0.12 : 0.5)
            let model = EdgeFanModel()
            model.layout = EdgeFanLayout(anchor: anchor, slots: [], in: work)
            model.status = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, hasRequest: true)
            let panel = anchor.fanFrame(in: work)
            let frame = EdgePopupLayout(anchor: anchor).place(EdgeMeetingPrompt.size(on: side), in: work, kind: .request)
            let view = ZStack(alignment: .topLeading) {
                if index.isMultiple(of: 2) {
                    Color(white: 0.94)
                } else {
                    LinearGradient(colors: [Color(red: 0.11, green: 0.14, blue: 0.25),
                                             Color(red: 0.34, green: 0.46, blue: 0.59)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                EdgeFanView(model: model, flow: flow, meeting: state)
                    .position(x: panel.midX, y: work.height - panel.midY)
                EdgeMeetingPrompt(side: side, deadline: .now.addingTimeInterval(index == 1 ? 4 : 19),
                                  gap: index.isMultiple(of: 2) ? nil : 179, enabling: index == 2, reduced: index == 2) { _ in }
                    .position(x: frame.midX, y: work.height - frame.midY)
            }
            try FeaturesFixture.render(view, size: work.size, dark: true,
                                       to: directory.appendingPathComponent("meet-\(side.rawValue).png"), settle: 0.75)
        }
    }
}
