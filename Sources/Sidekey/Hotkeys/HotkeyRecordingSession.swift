import AppKit
import Carbon.HIToolbox
import SwiftUI

/// One shortcut recording at a time, shared by Settings -> Hotkeys and the
/// Hotkey block of Settings -> Toolbox: the same recorder, Escape-to-cancel
/// and `AppState.hotkeyRecordingActive` gate, so both places record alike.
// WHY: .project-docs/decisions/2026-11-22-toolbox-tool-hotkey.md
@MainActor
final class HotkeyRecordingSession<Target: Equatable>: ObservableObject {
    @Published private(set) var target: Target?
    @Published private(set) var contents: [KeycapContent] = []

    private var recorder = HotkeyShortcutRecorder()
    private let registration = HotkeyRecordingRegistration()
    private var onRecord: ((HotkeyShortcut, Target) -> Void)?

    /// Starts recording for `target`, seeded with its current shortcut.
    /// `onRecord` receives each committed shortcut; recording stays open until
    /// the caller stops it, so a rejected shortcut can simply be re-pressed.
    /// `onStop` runs once whenever recording ends: Escape, `stop()` or a new
    /// `start`. Tests pass `monitorsEvents: false` and call `monitorHandler()`.
    func start(_ target: Target, current: HotkeyShortcut?, monitorsEvents: Bool = true,
               allowsModifiedReturn: Bool = false, onStop: (() -> Void)? = nil,
               onRegistered: HotkeyRecordingCapture.Receiver? = nil,
               onRecord: @escaping (HotkeyShortcut, Target) -> Void) {
        stop()
        recorder = HotkeyShortcutRecorder(shortcut: current)
        recorder.allowsModifiedReturn = allowsModifiedReturn
        contents = current?.contents ?? []
        self.target = target
        self.onRecord = onRecord
        registration.onStop = onStop
        let id = UUID()
        registration.id = id
        HotkeyRecordingCapture.begin(owner: id, cancel: { [weak self] in self?.stop() }) { [weak self] code, modifiers, down in
            guard let self, self.registration.id == id else { return }
            if let onRegistered { onRegistered(code, modifiers, down) }
            else { self.handleRegistered(code: code, modifiers: modifiers, down: down) }
        }
        guard monitorsEvents, registration.id == id else { return }
        registration.eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp, .flagsChanged], handler: monitorHandler())
        guard registration.eventMonitor != nil else { stop(); return }
        if let window = NSApp.keyWindow {
            registration.lostFocus = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
        }
    }

    /// The handler installed as the local key monitor. A live session returns
    /// `handle`'s result unchanged: nil swallows the event (Escape included)
    /// instead of falling back to it, which a nil-coalescing handler
    /// did. Only a released session passes events through.
    func monitorHandler() -> (NSEvent) -> NSEvent? {
        { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func stop() {
        registration.stop {
            target = nil
            onRecord = nil
            contents = []
        }
    }

    /// Consumes every key event while recording. Escape cancels.
    @discardableResult
    func handle(_ event: NSEvent) -> NSEvent? {
        guard let target else { return event }
        if event.type == .keyDown, event.keyCode == UInt16(kVK_Escape) {
            stop()
            return nil
        }
        guard event.type == .keyDown || event.type == .keyUp || event.type == .flagsChanged else { return nil }
        update(recorder.record(event), for: target)
        return nil
    }

    func handleRegistered(code: UInt32, modifiers: UInt32, down: Bool) {
        guard let target else { return }
        update(recorder.recordKey(code: code, modifiers: modifiers, down: down), for: target)
    }

    var isBuilding: Bool { recorder.isBuilding }

    private func update(_ shortcut: HotkeyShortcut?, for target: Target) {
        if let shortcut { onRecord?(shortcut, target) }
        // `onRecord` may have stopped the session.
        if self.target != nil { contents = recorder.contents }
    }

    func isRecording(_ candidate: Target) -> Bool { target == candidate }
}

// Swift 6.3.1 crashes in EarlyPerfInliner on an isolated deinit in a generic
// class. Keep the main-actor resources and their teardown together here.
@MainActor
private final class HotkeyRecordingRegistration {
    var id: UUID?
    var eventMonitor: Any?
    var lostFocus: NSObjectProtocol?
    var onStop: (() -> Void)?

    isolated deinit { stop() }

    func stop(reset: () -> Void = {}) {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        if let lostFocus { NotificationCenter.default.removeObserver(lostFocus) }
        lostFocus = nil
        guard let id else { return }
        self.id = nil
        let stopped = onStop
        onStop = nil
        reset()
        HotkeyRecordingCapture.end(owner: id)
        stopped?()
    }
}
