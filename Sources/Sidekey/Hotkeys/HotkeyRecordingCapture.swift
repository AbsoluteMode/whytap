import os

/// While the island is key, registered shortcuts go to its recorder. Carbon
/// owns those keys before AppKit can produce local key events. Keep the
/// registrations intact and never install another system keyboard tap.
// WHY: docs/decisions/2026-12-15-hover-set-hotkey.md
enum HotkeyRecordingCapture {
    typealias Receiver = @MainActor @Sendable (_ code: UInt32, _ modifiers: UInt32, _ down: Bool) -> Void
    private static let receiver = OSAllocatedUnfairLock<Receiver?>(initialState: nil)

    /// Drop and Switch also read this on their own tap threads.
    static var isActive: Bool { receiver.withLock { $0 != nil } }

    @MainActor static func setReceiver(_ callback: Receiver?) {
        receiver.withLock { $0 = callback }
    }

    /// Carbon dispatches on the main application event target.
    static func redirect(code: UInt32, modifiers: UInt32, down: Bool) -> Bool {
        guard let receive = receiver.withLock({ $0 }) else { return false }
        MainActor.assumeIsolated { receive(code, modifiers, down) }
        return true
    }
}
