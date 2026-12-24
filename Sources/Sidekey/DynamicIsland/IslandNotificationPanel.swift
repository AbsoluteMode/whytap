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

private struct NotifyPanelRoot: View {
    @ObservedObject var hub: LocalNotificationHub
    let onRect: (CGRect) -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let event = hub.current, let deadline = hub.deadline {
                IslandNotificationPill(event: event, deadline: deadline, isTask: hub.showingTask,
                    duration: event.resolvedDuration, onTap: { activate(event) },
                    onHoverChanged: { hover($0, event: event) })
                    .background(GeometryReader { geometry in
                        let layout = geometry.frame(in: .named("notify-panel"))
                        let visual = IslandNotificationPill.visualFrame(for: layout, hovered: hovered, reduceMotion: reduceMotion)
                        Color.clear.onAppear { onRect(visual) }
                            .onChange(of: visual) { _, value in onRect(value) }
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

/// A nonactivating notification card to the left of the island.
@MainActor
final class IslandNotificationPanel: NSPanel {
    private static var storage = IslandNotificationPanel(protected: PrivacyPreferences.shared.screenshotProtectionEnabled)
    static var shared: IslandNotificationPanel { storage }
    private let protected: Bool
    private var host: NotifyHostingView<NotifyPanelRoot>!
    private var cancellable: AnyCancellable?
    private var isEnabled = false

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
        let host = NotifyHostingView(rootView: NotifyPanelRoot(hub: .shared, onRect: { _ in }))
        self.host = host
        host.rootView = NotifyPanelRoot(hub: .shared, onRect: { [weak self] rect in
            guard let self else { return }
            self.host.interactiveRect = NSRect(x: rect.minX, y: self.host.isFlipped ? rect.minY : self.host.bounds.height - rect.maxY,
                                               width: rect.width, height: rect.height)
        })
        host.sizingOptions = []; host.frame = NSRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]; contentView = host
        cancellable = LocalNotificationHub.shared.$current.receive(on: RunLoop.main).sink { [weak self] event in
            guard let self else { return }
            self.ignoresMouseEvents = event == nil
            if event != nil && self.isEnabled { self.reposition(); self.orderFrontRegardless() }
            else if event == nil { self.host.interactiveRect = .zero; self.orderOut(nil) }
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
    func hide() { isEnabled = false; orderOut(nil) }
    static func setScreenshotProtectionEnabled(_ enabled: Bool) {
        guard storage.protected != enabled else { return }
        let wasEnabled = storage.isEnabled
        storage.hide(); storage.close(); storage = IslandNotificationPanel(protected: enabled)
        if wasEnabled { storage.show() }
    }
    @objc private func reposition() {
        let screen = IslandScreenResolver.currentDescriptor()
        let frame = IslandFrameLayout.notificationPanelFrame(on: screen)
        setFrame(frame, display: true); host.frame = NSRect(origin: .zero, size: frame.size)
    }
}
