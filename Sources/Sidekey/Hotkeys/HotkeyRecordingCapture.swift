import Foundation
import os

/// The active recorder owns local events and Carbon shortcuts. Tap threads
/// only read the generation. No callbacks run while the lock is held.
// WHY: docs/decisions/2026-12-15-hover-set-hotkey.md
enum HotkeyRecordingCapture {
    typealias Receiver = @MainActor @Sendable (_ code: UInt32, _ modifiers: UInt32, _ down: Bool) -> Void
    private struct State {
        var generation: UInt64 = 0
        var owner: UUID?
        var receiver: Receiver?
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())
    @MainActor private static var cancel: (() -> Void)?

    static var isActive: Bool { state.withLock { $0.receiver != nil } }

    /// A press can trigger its action only if no recording opened since it
    /// began, even if the recorder closed before the callback reached main.
    static var actionGeneration: UInt64? {
        state.withLock { $0.receiver == nil ? $0.generation : nil }
    }

    /// Some hotkeys have a second hop to the main actor after delivery.
    /// Apply the same check there as in the Carbon dispatch.
    static func enqueueAction(_ action: @escaping @MainActor () async -> Void) {
        guard let generation = actionGeneration else { return }
        Task { @MainActor in
            guard generation == actionGeneration else { return }
            await action()
        }
    }

    @MainActor static func begin(owner: UUID, cancel: @escaping () -> Void, receive: @escaping Receiver) {
        let previous = self.cancel
        self.cancel = cancel
        state.withLock {
            $0.generation &+= 1
            $0.owner = owner
            $0.receiver = receive
        }
        if previous == nil { AppState.shared.hotkeyRecordingActive = true }
        previous?()
    }

    @MainActor static func end(owner: UUID) {
        let released = state.withLock {
            guard $0.owner == owner else { return false }
            $0.owner = nil
            $0.receiver = nil
            return true
        }
        if released {
            cancel = nil
            AppState.shared.hotkeyRecordingActive = false
        }
    }

    /// Keep the release attached to the recorder that took the press, even
    /// when the person switches to a different field before releasing.
    static var receiver: Receiver? { state.withLock { $0.receiver } }

    static func redirect(code: UInt32, modifiers: UInt32, down: Bool) -> Bool {
        guard let receive = receiver else { return false }
        MainActor.assumeIsolated { receive(code, modifiers, down) }
        return true
    }
}
