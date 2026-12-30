import Foundation

/// Only two distinct presses of the configured Shot binding can expand a
/// capture. A click, repeat, or stale press from a closed session cannot.
struct ScreenshotShortcutGesture {
    enum Request: Equatable { case area, fullDisplay, ignore }

    private var firstPress: TimeInterval?
    private var held = false

    mutating func request(fromShortcut: Bool, captureActive: Bool, at time: TimeInterval,
                          interval: TimeInterval, hintVisible: Bool = false) -> Request {
        guard fromShortcut else {
            firstPress = nil
            return .area
        }
        guard !held else { return .ignore }
        held = true
        // The prompt must still work after the user takes time to read it.
        // WHY: docs/decisions/2026-12-26-shot-scroll-redact.md
        let rapidPair = firstPress.map { time >= $0 && time - $0 <= interval } ?? false
        if captureActive && (hintVisible || rapidPair) {
            self.firstPress = nil
            return .fullDisplay
        }
        firstPress = time
        return .area
    }

    mutating func release() { held = false }
}
