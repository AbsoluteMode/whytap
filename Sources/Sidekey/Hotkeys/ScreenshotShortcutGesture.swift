import Foundation

/// Only two distinct presses of the configured Shot binding can expand a
/// capture. A click, repeat, or stale press from a closed session cannot.
struct ScreenshotShortcutGesture {
    enum Request: Equatable { case area, fullDisplay, ignore }

    private var firstPress: TimeInterval?
    private var held = false

    mutating func request(fromShortcut: Bool, captureActive: Bool, at time: TimeInterval,
                          interval: TimeInterval) -> Request {
        guard fromShortcut else {
            firstPress = nil
            return .area
        }
        guard !held else { return .ignore }
        held = true
        if let firstPress, captureActive, time >= firstPress, time - firstPress <= interval {
            self.firstPress = nil
            return .fullDisplay
        }
        firstPress = time
        return .area
    }

    mutating func release() { held = false }
}
