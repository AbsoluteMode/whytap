import AppKit
import Combine
import SwiftUI

final class NotifyHostingView: NSHostingView<NotifyPanelRoot> {
    static func make(hub: LocalNotificationHub, side: IslandPosition) -> NotifyHostingView {
        let host = NotifyHostingView(rootView: NotifyPanelRoot(hub: hub, edgeSide: side, onRect: { _, _ in }))
        host.rootView = NotifyPanelRoot(hub: hub, edgeSide: side) { [weak host] rect, _ in
            host?.interactiveSize = rect.size
        }
        host.sizingOptions = []
        return host
    }

    // SwiftUI may report the new card before AppKit resizes the old panel.
    // Resolve and clip its target against the live bounds at hit-test time.
    private var interactiveSize: CGSize = .zero
    func clearInteractiveRect() { interactiveSize = .zero }

    var interactiveRect: NSRect {
        guard interactiveSize != .zero else { return .zero }
        var rect = rootView.alignedRect(for: interactiveSize, in: bounds.size)
        if !isFlipped { rect.origin.y = bounds.height - rect.maxY }
        return rect.intersection(bounds)
    }

    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let interactiveRect = self.interactiveRect
        guard interactiveRect.contains(point),
              RoundedRectangle(cornerRadius: IslandNotificationPill.cornerRadius, style: .continuous)
                .path(in: interactiveRect).contains(point) else { return nil }
        return super.hitTest(point)
    }
}

struct NotifyPanelRoot: View {
    @ObservedObject var hub: LocalNotificationHub
    var edgeSide: IslandPosition = .right
    private var alignment: Alignment {
        switch edgeSide {
        case .left: .leading
        case .right: .trailing
        case .top: .top
        case .bottom: .bottom
        }
    }
    let onRect: (CGRect, CGFloat) -> Void
    @State private var hoveredPresentationID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Insets and hover growth share the same anchor as the overlay.
    func alignedRect(for size: CGSize, in panel: CGSize) -> CGRect {
        let anchor = edgeSide.surfaceAnchor
        return CGRect(x: (panel.width - size.width) * anchor.x,
                      y: (panel.height - size.height) * anchor.y,
                      width: size.width, height: size.height)
    }

    var body: some View {
        GeometryReader { panel in
            cards(in: panel.size)
                .padding(IslandNotificationPill.panelInsets(side: edgeSide))
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: hub.presentationID)
        .ignoresSafeArea()
    }

    private func cards(in panel: CGSize) -> some View {
        // Outgoing cards must not participate in sizing the next card.
        Color.clear.overlay(alignment: alignment) {
            if let event = hub.current, let deadline = hub.deadline {
                let presentationID = hub.presentationID
                let hovered = hoveredPresentationID == presentationID
                IslandNotificationPill(event: event, deadline: deadline, isTask: hub.showingTask,
                    duration: event.resolvedDuration, onTap: { hub.activatePresentation(presentationID) },
                    onHoverChanged: { hover($0, presentationID: presentationID) }, side: edgeSide)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(GeometryReader { geometry in
                        // A frame converted through the entrance transition includes
                        // its temporary scale. Local size stays at the final layout.
                        let layout = alignedRect(for: geometry.size, in: panel)
                        let visual = IslandNotificationPill.visualFrame(for: layout, hovered: hovered,
                                                                         reduceMotion: reduceMotion, side: edgeSide)
                        // The outgoing card can still report geometry for the
                        // duration of its slide. It must not move its successor.
                        Color.clear.onAppear {
                            if hub.presentationID == presentationID { onRect(visual, layout.width) }
                        }
                        .onChange(of: visual) { _, value in
                            if hub.presentationID == presentationID { onRect(value, layout.width) }
                        }
                    })
                    .transition(EdgeSurfacePhase.transition(from: edgeSide, reduced: reduceMotion))
                    // Equal-size successors still need a first geometry report,
                    // a fresh hover state and a new countdown.
                    .id(presentationID)
            }
        }
    }

    private func hover(_ value: Bool, presentationID: UUID) {
        guard hub.presentationID == presentationID else { return }
        hoveredPresentationID = value ? presentationID : nil
        hub.setHovered(value)
    }
}

/// Mode and keyboard changes never take clicks. The meeting control uses
/// a separate, tightly sized nonactivating panel.
struct EdgeFeedbackView: View {
    let feedback: EdgeFeedback
    var position: CGFloat? = nil
    var accent: TranscriptionMode? = nil

    var body: some View {
        HStack(spacing: 8) {
            if feedback.smartOnly {
                Label("Output language needs Smart mode", systemImage: "globe")
                    .font(.system(size: 11, weight: .medium))
            }
            if let mode = feedback.mode {
                EdgeModeReadout(mode: mode, position: position ?? (mode == .smart ? 1 : 0), accent: accent)
            }
            if let keyboard = feedback.keyboard { IslandLayoutSwitchStatusView(status: keyboard) }
        }
        .lineLimit(1)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { EdgePanelSurface(radius: 13) }
        .allowsHitTesting(false)
    }
}

@MainActor
private final class EdgeFeedbackState: ObservableObject {
    @Published var value = EdgeFeedback()
    @Published var side: IslandPosition = .right
    @Published var reveal: CGFloat = 1
    @Published var position: CGFloat = 0
    @Published var accent: TranscriptionMode?
}

private struct EdgeFeedbackSurface: View {
    @ObservedObject var state: EdgeFeedbackState

    var body: some View {
        EdgeFeedbackView(feedback: state.value, position: state.position, accent: state.accent)
            .frame(width: state.value.size?.width, height: state.value.size?.height)
            .modifier(EdgeStatusSlide(side: state.side, progress: state.reveal))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
final class EdgeFeedbackPanel: NSPanel {
    private let state = EdgeFeedbackState()
    private lazy var host = NSHostingView(rootView: EdgeFeedbackSurface(state: state))
    private var dismissal: Task<Void, Never>?
    private(set) var hiding = false
    var current: EdgeFeedback { state.value }

    init(protected: Bool) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        level = .screenSaver
        sharingType = protected ? .none : .readOnly
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        animationBehavior = .none
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        contentView = host
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Lay out both symbols while Edge is idle, without ordering a window
    /// or publishing a mode change on the first shortcut's critical path.
    func prepareModeReadout(from side: IslandPosition) {
        guard !isVisible, state.value.size == nil else { return }
        let preview = EdgeFeedback(mode: .fast)
        guard let size = preview.size else { return }
        state.side = side
        state.value = preview
        state.reveal = 0
        setContentSize(EdgeStatusSlide.panelFrame(for: CGRect(origin: .zero, size: size), from: side).size)
        host.layoutSubtreeIfNeeded()
        state.value = EdgeFeedback()
    }

    func present(_ feedback: EdgeFeedback, at target: CGRect, from side: IslandPosition,
                 reduced: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        let first = !isVisible
        let switching = first || state.value.mode != feedback.mode || hiding
        let animate = !reduced
        let newReadout = first || state.value.mode == nil
        let destination: CGFloat = feedback.mode == .smart ? 1 : 0
        if switching {
            dismissal?.cancel()
            hiding = false
        }
        if state.side != side { state.side = side }
        if state.value != feedback { state.value = feedback }
        if first { state.reveal = animate ? 0 : 1 }
        if newReadout && feedback.mode != nil {
            state.position = animate ? 1 - destination : destination
            state.accent = nil
        }
        let bounds = EdgeStatusSlide.panelFrame(for: target, from: side)
        if frame != bounds { setFrame(bounds, display: true) }
        if first || (newReadout && animate && feedback.mode != nil) { host.layoutSubtreeIfNeeded() }
        if first { orderFrontRegardless() }

        // Clock ticks and companion layout changes must leave the switch alone.
        guard switching else { return }
        // On the right edge the panel moves left as Smart moves right. A
        // delayed highlight would visibly travel backwards before turning.
        withAnimation(animate ? .smooth(duration: 0.24) : nil) {
            state.reveal = 1
            state.position = destination
            state.accent = animate ? feedback.mode : nil
        }
    }

    func dismiss(animated: Bool) {
        guard isVisible else { return }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            dismissal?.cancel()
            hiding = false
            orderOut(nil)
            return
        }
        guard !hiding else { return }
        hiding = true
        dismissal?.cancel()
        withAnimation(.easeIn(duration: 0.14)) { state.reveal = 0 }
        dismissal = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let self, self.hiding else { return }
            self.hiding = false
            self.orderOut(nil)
        }
    }
}

/// A nonactivating notification card next to Whytap.
@MainActor
final class IslandNotificationPanel: NSPanel {
    private static var storage = IslandNotificationPanel(protected: PrivacyPreferences.shared.screenshotProtectionEnabled)
    static var shared: IslandNotificationPanel { storage }
    private let protected: Bool
    private let host: NotifyHostingView
    private var cancellable: AnyCancellable?
    private var layoutObservation: AnyCancellable?
    private var isEnabled = false
    private var pillWidth = IslandNotificationPill.pillMaxWidth
    private var companions: EdgePopupLayout?
    private var feedback = EdgeFeedback()
    private var feedbackPanel: EdgeFeedbackPanel?
    private var meetingPanel: EdgeMeetingControlPanel?

    var meetingFrame: CGRect? {
        guard let meetingPanel, meetingPanel.isVisible else { return nil }
        return meetingPanel.frame
    }
    private var exitTask: Task<Void, Never>?

    var adjacentFrame: CGRect? { isVisible ? frame : nil }

    func follow(_ layout: EdgePopupLayout?, feedback: EdgeFeedback = EdgeFeedback()) {
        guard layout != companions || self.feedback != feedback else { return }
        companions = layout
        self.feedback = feedback
        if isVisible || feedback.size != nil || feedbackPanel?.isVisible == true || meetingPanel?.isVisible == true
            || (isEnabled && layout != nil && feedbackPanel == nil) {
            reposition()
        }
    }

    private init(protected: Bool) {
        self.protected = protected
        let screen = IslandScreenResolver.currentDescriptor()
        let hub = LocalNotificationHub.shared
        host = NotifyHostingView.make(hub: hub, side: screen.edge.side)
        let frame = IslandFrameLayout.notificationPanelFrame(on: screen)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false; backgroundColor = .clear; hasShadow = false; isMovable = false
        hidesOnDeactivate = false; isFloatingPanel = true; ignoresMouseEvents = true
        appearance = NSAppearance(named: .darkAqua)
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        sharingType = protected ? .none : .readOnly
        level = .screenSaver
        host.frame = NSRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]
        contentView = host
        cancellable = hub.$current
            .handleEvents(receiveOutput: { [weak self, weak hub] event in
                // Measure before SwiftUI lays out the next card.
                guard let self else { return }
                self.host.clearInteractiveRect()
                guard let event, let hub else { return }
                self.pillWidth = IslandNotificationPill.fittedWidth(for: event, isTask: hub.showingTask)
            })
            .receive(on: RunLoop.main)
            .sink { [weak self, weak hub] _ in
                guard let self, let hub else { return }
                self.exitTask?.cancel()
                self.ignoresMouseEvents = hub.current == nil
                if hub.current != nil && self.isEnabled { self.reposition(); self.orderFrontRegardless() }
                else if hub.current == nil { self.dismissNotification() }
            }
        // $current fires in willSet. Resizing there can lay out the previous
        // card in the new window. The hub sets its deadline immediately after
        // committing the replacement, before the first drawing pass.
        layoutObservation = hub.$deadline.sink { [weak self] _ in self?.reposition() }
        for name in [IslandScreenCache.didRefreshNotification, IslandScreenResolver.selectionDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(reposition), name: name, object: nil)
        }
    }
    deinit { NotificationCenter.default.removeObserver(self) }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    func show() { isEnabled = true; reposition(); if LocalNotificationHub.shared.current != nil { orderFrontRegardless() } }
    func hide() {
        isEnabled = false
        exitTask?.cancel()
        feedbackPanel?.dismiss(animated: false)
        meetingPanel?.dismiss()
        orderOut(nil)
    }

    private func dismissNotification() {
        host.clearInteractiveRect()
        guard isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            orderOut(nil)
            reposition()
            return
        }
        // A new event interrupts this exit. Its predecessor stops taking
        // clicks immediately and must never order out the new card.
        exitTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(145)) } catch { return }
            guard let self, LocalNotificationHub.shared.current == nil else { return }
            self.orderOut(nil)
            self.reposition()
        }
    }
    static func setScreenshotProtectionEnabled(_ enabled: Bool) {
        guard storage.protected != enabled else { return }
        let wasEnabled = storage.isEnabled
        let companions = storage.companions
        let feedback = storage.feedback
        storage.hide(); storage.close(); storage = IslandNotificationPanel(protected: enabled)
        storage.follow(companions, feedback: feedback)
        if wasEnabled { storage.show() }
    }
    @objc private func reposition() {
        let screen = IslandScreenResolver.currentDescriptor()
        if host.rootView.edgeSide != screen.edge.side { host.rootView.edgeSide = screen.edge.side }
        let placement = companions.map { EdgeReadoutPlacement(feedback, layout: $0, area: screen.visibleFrame) }
        let target = IslandFrameLayout.notificationPanelFrame(on: screen, pillWidth: pillWidth, companions: placement?.reserved)
        if target != frame {
            setFrame(target, display: true)
            host.frame = NSRect(origin: .zero, size: target.size)
        }
        if isEnabled, feedbackPanel == nil {
            let panel = EdgeFeedbackPanel(protected: protected)
            if feedback.mode == nil { panel.prepareModeReadout(from: screen.edge.side) }
            feedbackPanel = panel
        }
        guard isEnabled, let placement else {
            feedbackPanel?.dismiss(animated: false)
            meetingPanel?.dismiss()
            return
        }
        let notification = LocalNotificationHub.shared.current != nil || isVisible ? target : nil
        if let frame = placement.meeting, let elapsed = feedback.elapsed {
            if meetingPanel == nil {
                meetingPanel = EdgeMeetingControlPanel(protected: protected, meter: AppState.shared.meetingMeter) {
                    guard AppState.shared.meetingRecordingActive else { return }
                    IslandPanel.shared.actions.stopMeetingRecording()
                }
            }
            meetingPanel?.present(elapsed: elapsed, paused: feedback.paused, at: frame,
                                  from: placement.reserved.anchor.side)
        } else if meetingPanel?.isVisible == true {
            meetingPanel?.dismiss()
        }
        if let frame = placement.status(in: screen.visibleFrame, avoiding: notification) {
            feedbackPanel?.present(placement.transient, at: frame, from: placement.reserved.anchor.side)
        } else {
            feedbackPanel?.dismiss(animated: true)
        }
    }
}
