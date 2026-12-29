import CoreGraphics
import Foundation

// WHY: .project-docs/decisions/2026-12-29-live-computer-feedback.md
/// Facts read directly from a control. A changed image is never a receipt
/// for a value, a focus change, or delivery of a message.
enum LiveMacFeedback: String, Sendable {
    case focused, checked, unchecked, expanded, collapsed, selected, deselected, unchanged
    case menuOpened = "menu_opened"
    case editorOpened = "editor_opened"

    struct State: Sendable {
        var focused = false
        var checked: Bool?
        var expanded: Bool?
        var selected: Bool?
        var menu = false

        func result(since before: Self) -> LiveMacFeedback? {
            if let checked, let old = before.checked {
                guard old != checked else { return .unchanged }
                return checked ? .checked : .unchecked
            }
            if menu && !before.menu { return .menuOpened }
            if let expanded, let old = before.expanded, old != expanded { return expanded ? .expanded : .collapsed }
            if let selected, let old = before.selected, old != selected { return selected ? .selected : .deselected }
            if focused && !before.focused { return .focused }
            return nil
        }
    }
}

/// The exact point on the display that received input. Keep only one
/// location for the next decision, never in conversation history.
struct LiveMacPointAction: Sendable {
    let pointer: LiveMacPointer
    let app: AgentMacAccess.App
    let bounds: CGRect
    let issuedAt: ContinuousClock.Instant
    var needsInspection: Bool

    func changed(from origin: LiveScreenFrame, to frame: LiveScreenFrame) -> Bool {
        frame.time > issuedAt && pointer.changed(near: origin, latest: frame, bounds: bounds)
    }
}

/// While the same spot still looks the same, a repeat has no new
/// evidence. Keep no pixels or user text here. A fresh instruction,
/// different target or visible transition can move the task forward.
struct LiveMacObstacle {
    enum Cause { case missed, boundary, uncertain }
    let app: AgentMacAccess.App
    let bounds: CGRect
    let pointer: LiveMacPointer
    let cause: Cause
    var since: ContinuousClock.Instant = .now

    func refusal(_ candidate: LiveMacPointer, in app: AgentMacAccess.App, bounds: CGRect) -> AgentWorkError? {
        guard self.app == app, self.bounds == bounds, pointer.kind == candidate.kind,
              pointer.delta.signum() == candidate.delta.signum(),
              abs(candidate.point.x - pointer.point.x) <= 4, abs(candidate.point.y - pointer.point.y) <= 4 else { return nil }
        switch cause {
        case .missed:
            return .issue("route_stalled", "This point was unavailable and has not changed. No input was issued. Use a matching named control or another normal route now.")
        case .boundary:
            return .issue("route_stalled", "This pane did not move. No further scroll was issued. Try the actual content pane or a different route.")
        case .uncertain:
            return .issue("unconfirmed", "The previous input may have taken effect. No second input was issued. Inspect the result. Never repeat an uncertain action.")
        }
    }
}
