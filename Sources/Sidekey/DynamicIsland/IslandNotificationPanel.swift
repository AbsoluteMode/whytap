import AppKit
import Combine
import SwiftUI

private final class NotifyHostingView<Content: View>: NSHostingView<Content> {
    var interactiveRect: NSRect = .zero
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard interactiveRect.contains(point) else { return nil }
        return super.hitTest(point)
    }
}

struct NotifyPanelRoot: View {
    @ObservedObject var hub: LocalNotificationHub
    var edgeSide: IslandPosition?
    let onRect: (CGRect, CGFloat) -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let event = hub.current, let deadline = hub.deadline {
                IslandNotificationPill(event: event, deadline: deadline, isTask: hub.showingTask,
                    duration: event.resolvedDuration, onTap: { activate(event) },
                    onHoverChanged: { hover($0, event: event) }, side: edgeSide)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(GeometryReader { geometry in
                        let layout = geometry.frame(in: .named("notify-panel"))
                        let visual = IslandNotificationPill.visualFrame(for: layout, hovered: hovered,
                                                                         reduceMotion: reduceMotion, side: edgeSide)
                        // The outgoing card can still report geometry for the
                        // duration of its slide. It must not move its successor.
                        Color.clear.onAppear {
                            if hub.isPresented(event.id) { onRect(visual, layout.width) }
                        }
                        .onChange(of: visual) { _, value in
                            if hub.isPresented(event.id) { onRect(value, layout.width) }
                        }
                    })
                    .transition(edgeSide.map { EdgeSurfacePhase.transition(from: $0, reduced: reduceMotion) }
                        ?? (reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity)))
                    .id(event.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(IslandNotificationPill.panelInsets(side: edgeSide))
        .coordinateSpace(name: "notify-panel")
        .onChange(of: hub.current?.id) { _, _ in hovered = false }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: hub.current?.id)
        .ignoresSafeArea()
    }

    private func activate(_ event: LocalNotificationEvent) {
        guard hub.isPresented(event.id) else { return }
        hub.activate(event)
        hub.dismiss(id: event.id)
    }
    private func dismiss(_ event: LocalNotificationEvent) {
        hub.dismiss(id: event.id)
    }
    private func hover(_ value: Bool, event: LocalNotificationEvent) {
        guard hub.current?.id == event.id else { return }
        hovered = value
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
    private var host: NotifyHostingView<NotifyPanelRoot>!
    private var cancellable: AnyCancellable?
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
        let frame = IslandFrameLayout.notificationPanelFrame(on: IslandScreenResolver.currentDescriptor())
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false; backgroundColor = .clear; hasShadow = false; isMovable = false
        hidesOnDeactivate = false; isFloatingPanel = true; ignoresMouseEvents = true
        appearance = NSAppearance(named: .darkAqua)
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        sharingType = protected ? .none : .readOnly
        level = .screenSaver
        let host = NotifyHostingView(rootView: NotifyPanelRoot(hub: .shared, onRect: { _, _ in }))
        self.host = host
        host.rootView = NotifyPanelRoot(hub: .shared, edgeSide: IslandScreenResolver.currentDescriptor().edge?.side,
                                         onRect: { [weak self] rect, width in
            guard let self else { return }
            self.host.interactiveRect = NSRect(x: rect.minX, y: self.host.isFlipped ? rect.minY : self.host.bounds.height - rect.maxY,
                                               width: rect.width, height: rect.height)
            let measured = min(IslandNotificationPill.pillMaxWidth, ceil(width))
            if measured > 0, self.pillWidth != measured {
                self.pillWidth = measured
                DispatchQueue.main.async { [weak self] in self?.reposition() }
            }
        })
        host.sizingOptions = []; host.frame = NSRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]; contentView = host
        cancellable = LocalNotificationHub.shared.$current.receive(on: RunLoop.main).sink { [weak self] event in
            guard let self else { return }
            self.exitTask?.cancel()
            self.ignoresMouseEvents = event == nil
            if event != nil && self.isEnabled { self.reposition(); self.orderFrontRegardless() }
            else if event == nil { self.dismissNotification() }
        }
        for name in [NSApplication.didChangeScreenParametersNotification, IslandScreenResolver.selectionDidChangeNotification] {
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
        host.interactiveRect = .zero
        guard isVisible, host.rootView.edgeSide != nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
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
        if host.rootView.edgeSide != screen.edge?.side { host.rootView.edgeSide = screen.edge?.side }
        let placement = companions.map { EdgeReadoutPlacement(feedback, layout: $0, area: screen.visibleFrame) }
        let target = IslandFrameLayout.notificationPanelFrame(on: screen, pillWidth: pillWidth, companions: placement?.reserved)
        if target != frame {
            setFrame(target, display: true)
            host.frame = NSRect(origin: .zero, size: target.size)
        }
        if isEnabled, let edge = screen.edge, feedbackPanel == nil {
            let panel = EdgeFeedbackPanel(protected: protected)
            if feedback.mode == nil { panel.prepareModeReadout(from: edge.side) }
            feedbackPanel = panel
        }
        guard isEnabled, screen.edge != nil, let placement else {
            feedbackPanel?.dismiss(animated: false)
            meetingPanel?.dismiss()
            return
        }
        let notification = LocalNotificationHub.shared.current != nil || isVisible ? target : nil
        if let frame = placement.meeting, let elapsed = feedback.elapsed {
            if meetingPanel == nil {
                meetingPanel = EdgeMeetingControlPanel(protected: protected) {
                    guard AppState.shared.meetingRecordingActive else { return }
                    IslandPanel.shared.actions.stopMeetingRecording()
                }
            }
            meetingPanel?.present(elapsed: elapsed, paused: feedback.paused, at: frame)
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
