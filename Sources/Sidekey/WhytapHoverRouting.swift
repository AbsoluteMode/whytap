import AppKit
import Combine
import CoreGraphics
import os

/// Only immutable window numbers cross to the event thread. The WindowServer
/// already resolves stacking, transparent pixels and click-through windows.
final class WhytapHoverWindows: Sendable {
    private let numbers = OSAllocatedUnfairLock(initialState: Set<Int64>())
    static let mask = CGEventMask(1) << CGEventType.mouseMoved.rawValue

    func replace(with windows: Set<Int64>) {
        numbers.withLock { $0 = windows }
    }

    func blocksCopy(of type: CGEventType, event: CGEvent) -> Bool {
        guard type == .mouseMoved else { return false }
        let receiver = event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)
        return receiver > 0 && numbers.withLock { $0.contains(receiver) }
    }
}

/// An inactive Whytap window and the active application can both receive a
/// move. Consuming it in NSWindow.sendEvent cannot stop the other delivery.
/// WHY: docs/decisions/2026-12-29-hover-through-windows.md
@MainActor
final class WhytapHoverRouting {
    typealias Install = (pid_t, WhytapHoverWindows) -> AnyCancellable?
    private let frontmostPID: () -> pid_t?
    private let install: Install
    private let receivers = WhytapHoverWindows()
    private var observations = Set<AnyCancellable>()
    private var tracking = [ObjectIdentifier: NSKeyValueObservation]()
    private var interactive = [ObjectIdentifier: Int64]()
    private var active: (pid: pid_t, tap: AnyCancellable)?

    init(frontmostPID: @escaping () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
         install: @escaping Install = WhytapHoverRouting.installTap) {
        self.frontmostPID = frontmostPID
        self.install = install
    }

    func start() {
        start(windows: NSApp.windows, center: .default, workspace: NSWorkspace.shared.notificationCenter)
    }

    func start(windows: [NSWindow], center: NotificationCenter, workspace: NotificationCenter) {
        guard observations.isEmpty else { return }
        center.publisher(for: NSWindow.didChangeOcclusionStateNotification)
            .sink { [weak self] note in
                if let window = note.object as? NSWindow { self?.refresh(window) }
            }.store(in: &observations)
        center.publisher(for: NSWindow.willCloseNotification)
            .sink { [weak self] note in
                if let window = note.object as? NSWindow { self?.remove(window) }
            }.store(in: &observations)
        workspace.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateTarget() }
            .store(in: &observations)
        for window in windows { refresh(window) }
    }

    func stop() {
        observations.removeAll()
        tracking.removeAll()
        interactive.removeAll()
        receivers.replace(with: [])
        active = nil
    }

    private func refresh(_ window: NSWindow) {
        guard window.isVisible, window.occlusionState.contains(.visible) else {
            remove(window)
            return
        }
        let key = ObjectIdentifier(window)
        // Edge switches hit testing without showing or hiding its panel.
        if tracking[key] == nil {
            tracking[key] = window.observe(\.ignoresMouseEvents) { [weak self] window, _ in
                MainActor.assumeIsolated { self?.refresh(window) }
            }
        }
        let number = !window.ignoresMouseEvents && window.windowNumber > 0 ? Int64(window.windowNumber) : nil
        guard interactive[key] != number else { return }
        interactive[key] = number
        updateTarget()
    }

    private func remove(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        tracking[key] = nil
        if interactive.removeValue(forKey: key) != nil { updateTarget() }
    }

    private func updateTarget() {
        receivers.replace(with: Set(interactive.values))
        guard !interactive.isEmpty, let pid = frontmostPID(), pid > 0, pid != getpid() else {
            active = nil
            return
        }
        guard active?.pid != pid else { return }
        active = nil
        if let tap = install(pid, receivers) { active = (pid, tap) }
    }

    private nonisolated static func installTap(pid: pid_t, windows: WhytapHoverWindows) -> AnyCancellable? {
        // No permission prompt, global fallback or synthetic mouse events.
        guard AXIsProcessTrusted(),
              let port = CGEvent.tapCreateForPid(
                pid: pid, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: WhytapHoverWindows.mask,
                callback: { _, type, event, context in
                    if let context {
                        let windows = Unmanaged<WhytapHoverWindows>.fromOpaque(context).takeUnretainedValue()
                        if windows.blocksCopy(of: type, event: event) { return nil }
                    }
                    return Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(windows).toOpaque()
              ) else { return nil }
        let thread = SpaceHoldMonitor.TapThread(queueLabel: "com.rootwise.sidekey.hover-routing")
        guard thread.attach(port, retaining: windows) != nil else { return nil }
        return AnyCancellable { thread.enableTap(false) }
    }
}
