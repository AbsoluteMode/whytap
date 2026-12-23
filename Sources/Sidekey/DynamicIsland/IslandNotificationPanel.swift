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
    let onRect: (CGRect, CGFloat) -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let event = hub.current, let deadline = hub.deadline {
                IslandNotificationPill(event: event, deadline: deadline,
                    duration: event.resolvedDuration, onTap: { activate(event) },
                    onHoverChanged: { hover($0, event: event) })
                    .fixedSize(horizontal: true, vertical: false)
                    .background(GeometryReader { geometry in
                        let layout = geometry.frame(in: .named("notify-panel"))
                        let visual = IslandNotificationPill.visualFrame(for: layout, hovered: hovered, reduceMotion: reduceMotion)
                        // The outgoing card can still report geometry for the
                        // duration of its slide. It must not move its successor.
                        Color.clear.onAppear {
                            if hub.isPresented(event.id) { onRect(visual, layout.width) }
                        }
                        .onChange(of: visual) { _, value in
                            if hub.isPresented(event.id) { onRect(value, layout.width) }
                        }
                    })
                    .padding(.trailing, 8)
                    .transition(reduceMotion ? .opacity
                        : .move(edge: .trailing).combined(with: .opacity))
                    .id(event.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.leading, IslandNotificationPill.panelLeadingOverflow)
        .padding(.bottom, IslandNotificationPill.panelBottomOverflow)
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

/// Only the notification is interactive. The status has its own click-through
/// window so transparent space between surfaces never owns pointer events.
struct EdgeFeedbackView: View {
    let feedback: EdgeFeedback
    var position: CGFloat? = nil
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        HStack(spacing: 8) {
            if let elapsed = feedback.elapsed {
                HStack(spacing: 5) {
                    Image(systemName: feedback.paused ? "pause.fill" : "circle.fill")
                        .font(.system(size: 8)).foregroundStyle(feedback.paused ? Color.yellow : .red)
                    Text(elapsed).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel((feedback.paused ? "Meeting paused " : "Recording meeting ") + elapsed)
            }
            if feedback.smartOnly {
                Label("Output language needs Smart mode", systemImage: "globe")
                    .font(.system(size: 11, weight: .medium))
            }
            if let mode = feedback.mode {
                EdgeModeReadout(mode: mode, position: position ?? (mode == .smart ? 1 : 0))
            }
            if let keyboard = feedback.keyboard { IslandLayoutSwitchStatusView(status: keyboard) }
        }
        .lineLimit(1)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if feedback.mode == nil {
                Capsule().fill(.black.opacity(0.94))
            } else {
                let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
                shape.fill(EdgeControlSurface.tint(opaque: opaque))
                    .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
            }
        }
        .allowsHitTesting(false)
    }
}

@MainActor
private final class EdgeFeedbackState: ObservableObject {
    @Published var value = EdgeFeedback()
    @Published var side: IslandPosition = .right
    @Published var reveal: CGFloat = 1
    @Published var position: CGFloat = 0
}

private struct EdgeFeedbackSurface: View {
    @ObservedObject var state: EdgeFeedbackState

    var body: some View {
        EdgeFeedbackView(feedback: state.value, position: state.position)
            .frame(width: state.value.size?.width, height: state.value.size?.height)
            .modifier(EdgeStatusSlide(side: state.side, progress: state.reveal))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
final class EdgeFeedbackPanel: NSPanel {
    private let state = EdgeFeedbackState()
    private lazy var host = NSHostingView(rootView: EdgeFeedbackSurface(state: state))
    private var transition: Task<Void, Never>?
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
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        contentView = host
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func present(_ feedback: EdgeFeedback, at target: CGRect, from side: IslandPosition,
                 reduced: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        let first = !isVisible
        let changed = state.value.mode != feedback.mode
        let entering = first && !reduced && feedback.mode != nil
        let destination: CGFloat = feedback.mode == .smart ? 1 : 0
        let resume = hiding
        if first || changed || resume {
            transition?.cancel()
            hiding = false
        }
        if state.side != side { state.side = side }
        if state.value != feedback { state.value = feedback }
        if first {
            state.reveal = entering ? 0 : 1
            state.position = entering ? 1 - destination : destination
        }
        let bounds = feedback.mode == nil ? target : EdgeStatusSlide.panelFrame(for: target, from: side)
        if frame != bounds { setFrame(bounds, display: true) }
        if first {
            host.layoutSubtreeIfNeeded()
            orderFrontRegardless()
        }
        // Updating the meeting clock or moving another window must not
        // replay the entrance or cancel a switch still in flight.
        guard first || changed || resume else { return }
        guard !reduced, feedback.mode != nil else {
            state.reveal = 1
            state.position = destination
            return
        }
        transition = Task { @MainActor [weak self] in
            if entering { await Task.yield() }
            guard !Task.isCancelled, let self else { return }
            withAnimation(.smooth(duration: 0.22)) { self.state.reveal = 1 }
            withAnimation(.smooth(duration: 0.27).delay(entering ? 0.05 : 0)) {
                self.state.position = destination
            }
        }
    }

    func dismiss(animated: Bool) {
        guard isVisible else { return }
        guard animated, state.value.mode != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            transition?.cancel()
            hiding = false
            orderOut(nil)
            return
        }
        guard !hiding else { return }
        hiding = true
        transition?.cancel()
        withAnimation(.easeIn(duration: 0.14)) { state.reveal = 0 }
        transition = Task { @MainActor [weak self] in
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

    var adjacentFrame: CGRect? { isVisible ? frame : nil }

    func follow(_ layout: EdgePopupLayout?, feedback: EdgeFeedback = EdgeFeedback()) {
        guard layout != companions || self.feedback != feedback else { return }
        companions = layout
        self.feedback = feedback
        if isVisible || feedback.size != nil || feedbackPanel?.isVisible == true { reposition() }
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
        host.rootView = NotifyPanelRoot(hub: .shared, onRect: { [weak self] rect, width in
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
            self.ignoresMouseEvents = event == nil
            if event != nil && self.isEnabled { self.reposition(); self.orderFrontRegardless() }
            else if event == nil { self.host.interactiveRect = .zero; self.orderOut(nil); self.reposition() }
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
    func hide() { isEnabled = false; feedbackPanel?.dismiss(animated: false); orderOut(nil) }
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
        let target = IslandFrameLayout.notificationPanelFrame(on: screen, pillWidth: pillWidth, companions: companions)
        if target != frame {
            setFrame(target, display: true)
            host.frame = NSRect(origin: .zero, size: target.size)
        }
        guard isEnabled, screen.edge != nil, let companions, let size = feedback.size else {
            feedbackPanel?.dismiss(animated: isEnabled && screen.edge != nil && companions != nil)
            return
        }
        let panel = feedbackPanel ?? EdgeFeedbackPanel(protected: protected)
        feedbackPanel = panel
        let notification = LocalNotificationHub.shared.current == nil ? nil : target
        panel.present(feedback, at: companions.place(size, in: screen.visibleFrame, avoiding: notification,
                                                    kind: .status), from: companions.anchor.side)
    }
}
