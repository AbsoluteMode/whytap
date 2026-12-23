import AppKit
import Combine

enum IslandPlacement: String, CaseIterable {
    case notch = "Notch"
    case edge = "Edge"
}

enum IslandPosition: String {
    case notch, right, left, top, bottom
    var horizontal: Bool { self == .top || self == .bottom }
}

/// The position is local to this Mac, like the island's display choice.
@MainActor
final class EdgeFanPreferences: ObservableObject {
    static let shared = EdgeFanPreferences()
    private let defaults: UserDefaults
    private let center: NotificationCenter
    private static let positionKey = "sidekey.dynamicIsland.position"
    private static let fractionKey = "sidekey.dynamicIsland.edgeFraction"
    private static let lastEdgeKey = "sidekey.dynamicIsland.lastEdge"

    @Published private(set) var position: IslandPosition
    private(set) var fraction: CGFloat
    private var lastEdge: IslandPosition

    init(defaults: UserDefaults = .standard, center: NotificationCenter = .default) {
        self.defaults = defaults
        self.center = center
        position = IslandPosition(rawValue: defaults.string(forKey: Self.positionKey) ?? "") ?? .notch
        let previous = IslandPosition(rawValue: defaults.string(forKey: Self.lastEdgeKey) ?? "") ?? .right
        lastEdge = previous == .notch ? .right : previous
        let saved = defaults.object(forKey: Self.fractionKey) as? Double ?? 0.47
        fraction = saved.isFinite ? min(1, max(0, saved)) : 0.47
        if position != .notch { lastEdge = position }
    }

    var mode: IslandPlacement {
        get { position == .notch ? .notch : .edge }
        set { set(newValue == .notch ? .notch : lastEdge) }
    }

    func set(_ side: IslandPosition, fraction value: CGFloat? = nil) {
        let next = value.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil } ?? fraction
        guard side != position || next != fraction else { return }
        fraction = next
        if side != .notch { lastEdge = side }
        position = side
        defaults.set(lastEdge.rawValue, forKey: Self.lastEdgeKey)
        defaults.set(side.rawValue, forKey: Self.positionKey)
        defaults.set(Double(next), forKey: Self.fractionKey)
        center.post(name: IslandScreenResolver.selectionDidChangeNotification, object: nil)
    }

    var edge: EdgeAnchor? {
        position == .notch ? nil : EdgeAnchor(side: position, fraction: fraction)
    }
}

struct EdgeAnchor: Equatable {
    let side: IslandPosition
    let fraction: CGFloat

    /// Direction with more room for the answer, previews and secondary cards.
    var searchAtBottom: Bool { side == .bottom || (!side.horizontal && side != .notch && fraction < 0.5) }
    var opensRight: Bool { side == .left || (side.horizontal && fraction < 0.5) }
    var fanSize: CGSize {
        side.horizontal ? CGSize(width: 446, height: 190) : CGSize(width: 226, height: 314)
    }

    static func nearest(to cursor: CGPoint, in area: CGRect) -> EdgeAnchor {
        let distances: [(IslandPosition, CGFloat)] = [
            (.left, cursor.x - area.minX), (.right, area.maxX - cursor.x),
            (.bottom, cursor.y - area.minY), (.top, area.maxY - cursor.y)
        ]
        let side = distances.min { $0.1 < $1.1 }?.0 ?? .right
        let value = side.horizontal ? (cursor.x - area.minX) / max(1, area.width)
                                    : (cursor.y - area.minY) / max(1, area.height)
        return EdgeAnchor(side: side, fraction: min(1, max(0, value)))
    }

    func fanFrame(in area: CGRect) -> CGRect {
        let size = fanSize
        let x = area.minX + (area.width * fraction).rounded()
        let y = area.minY + (area.height * fraction).rounded()
        if side.horizontal {
            return CGRect(x: max(area.minX, min(x - size.width / 2, area.maxX - size.width)),
                          y: side == .top ? area.maxY - size.height : area.minY,
                          width: size.width, height: size.height)
        }
        return CGRect(x: side == .left ? area.minX : area.maxX - size.width,
                      y: max(area.minY, min(y - size.height / 2, area.maxY - size.height)),
                      width: size.width, height: size.height)
    }

    // The panel has room for all tools. Only the search button needs to
    // clear the corner, so its center can travel inside the clamped panel.
    func orbCenter(in area: CGRect) -> CGPoint {
        let x = area.minX + (area.width * fraction).rounded()
        let y = area.minY + (area.height * fraction).rounded()
        if side.horizontal {
            return CGPoint(x: min(area.maxX - 24, max(area.minX + 24, x)),
                           y: side == .top ? area.maxY : area.minY)
        }
        return CGPoint(x: side == .left ? area.minX : area.maxX,
                       y: min(area.maxY - 24, max(area.minY + 24, y)))
    }

    func compactFrame(in area: CGRect) -> CGRect {
        let width = IslandFrameLayout.leftSideWidth + IslandFrameLayout.syntheticNotchWidth
            + IslandFrameLayout.rightSideWidth
        let height: CGFloat = 38
        let room = height + IslandFrameLayout.agentWingGap + IslandFrameLayout.agentAnswerZoneHeight
        let orb = orbCenter(in: area)
        let inset: CGFloat = 30
        let proposedX = side.horizontal ? orb.x - width / 2
            : (side == .left ? area.minX + inset : area.maxX - width - inset)
        let margin = min(Self.answerWidth + 8, max(0, area.width - width - inset * 2))
        let x = max(area.minX + (opensRight ? inset : margin),
                    min(proposedX, area.maxX - width - (opensRight ? margin : inset)))
        let topLimit = area.maxY - (side == .top ? inset : 12)
        let proposedTop = side == .top ? topLimit : orb.y + 165
        let top = min(topLimit, max(area.minY + room + (side == .bottom ? inset : 12), proposedTop))
        return CGRect(x: x, y: top - height, width: width, height: height)
    }

    // The existing island host reserves 300 pt on either side. An explicit
    // drawer can share it with a completed answer, keeping both clickable.
    static let answerWidth = min(IslandFrameLayout.leftNotificationWidth,
                                 IslandFrameLayout.rightAgentZoneWidth) - 8

    func answerOffset(compactWidth: CGFloat) -> CGFloat {
        opensRight ? Self.answerWidth + 8 : -(compactWidth + 8)
    }

    func wingOffset(_ width: CGFloat) -> CGFloat { opensRight ? 0 : -width }

    /// Reserve the whole transcript before the first syllable. Starting a
    /// dictation never moves a link out from under the pointer.
    func answerFrame(_ size: CGSize, in area: CGRect, expanded: Bool) -> CGRect {
        EdgePopupLayout(anchor: self, expanded: expanded, voice: true)
            .place(size, in: area, kind: .answer)
    }
}

enum EdgeFanTarget: Hashable {
    case orb
    case closeAnswer
    case tool(HoverTool)
}

/// Local AppKit coordinates (y up). Rendering and pointer dispatch share
/// the exact same rectangles. Only the retention region spans gaps.
struct EdgeFanLayout: Equatable {
    static let toolRadius: CGFloat = 12
    let anchor: EdgeAnchor
    let tools: [HoverTool]
    private let axis: CGFloat

    init(anchor: EdgeAnchor, slots: [HoverTool], recording: Bool = false, in area: CGRect? = nil) {
        self.anchor = anchor
        if let area, !area.isEmpty {
            let orb = anchor.orbCenter(in: area)
            let frame = anchor.fanFrame(in: area)
            axis = anchor.side.horizontal ? orb.x - frame.minX : orb.y - frame.minY
        } else {
            axis = (anchor.side.horizontal ? anchor.fanSize.width : anchor.fanSize.height) / 2
        }
        var visible = Array(slots.prefix(5))
        if recording && !visible.contains(.meetingRecord) {
            visible.append(.meetingRecord)
        }
        tools = visible
    }

    var size: CGSize { anchor.fanSize }
    var targets: [EdgeFanTarget] { [.orb] + tools.map(EdgeFanTarget.tool) }

    func rect(_ target: EdgeFanTarget, open: Bool) -> CGRect {
        let side = anchor.side
        let w = size.width, h = size.height
        switch target {
        case .orb, .closeAnswer:
            let d: CGFloat = open ? 48 : 34
            let inset: CGFloat = open ? 24 : 0
            let x = side.horizontal ? axis : (side == .left ? inset : w - inset)
            let y = side.horizontal ? (side == .top ? h - inset : inset) : axis
            return CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d)
        case .tool(let tool):
            guard open, let i = tools.firstIndex(of: tool) else { return .zero }
            let width: CGFloat = 130
            if side.horizontal {
                if abs(axis - w / 2) > 46 {
                    // The button is near a corner. Arrange two rows inward
                    // from it, starting on the same side as the orb.
                    let column = CGFloat(i % 3)
                    let x = axis < w / 2 ? 83 + column * 140 : w - 83 - column * 140
                    let depth = CGFloat(i / 3) * 55 + 82 + 6 * column
                    return CGRect(x: x - width / 2, y: (side == .top ? h - depth : depth) - 21,
                                  width: width, height: 42)
                }
                let row = CGFloat(i) - CGFloat(min(5, tools.count) - 1) / 2
                let outer = abs(row) > 1
                let x = i == 5 ? w / 2 : (outer ? (row < 0 ? 77 : w - 77) : w / 2 + row * 140)
                let depth: CGFloat = i == 5 ? 159 : (outer ? 42 : 111 - 12 * abs(row))
                return CGRect(x: x - width / 2, y: (side == .top ? h - depth : depth) - 21,
                              width: width, height: 42)
            }
            let row = CGFloat(i) - CGFloat(tools.count - 1) / 2
            let spacing: CGFloat = tools.count == 6 ? 50 : 55
            let curve: CGFloat = tools.count == 6 ? 9 : 15
            let distance = (h / 2 - row * spacing - axis) / spacing
            let inset = max(18, (78 - curve * distance * distance).rounded())
            return CGRect(x: side == .left ? inset : w - inset - width,
                          y: h / 2 - 21 - row * spacing, width: width, height: 42)
        }
    }

    func target(at point: CGPoint, open: Bool, closesAnswer: Bool = false,
                drawerOpen: Bool = false, fullRing: Bool = false) -> EdgeFanTarget? {
        guard CGRect(origin: .zero, size: size).contains(point) else { return nil }
        // The pointer can be flush against the edge when the circle slides
        // inward. Keep the original half-disc clickable throughout the slide.
        if open && !closesAnswer && !drawerOpen {
            let parked = rect(.orb, open: false)
            if hypot(point.x - parked.midX, point.y - parked.midY) <= parked.width / 2 { return .orb }
        }
        let hit = targets.first { target in
            let r = rect(target, open: target == .orb ? (open || closesAnswer || drawerOpen || fullRing) : open && !drawerOpen)
            guard r.contains(point) else { return false }
            let radius = target == .orb ? r.height / 2 : Self.toolRadius
            let x = min(r.maxX - radius, max(r.minX + radius, point.x))
            let y = min(r.maxY - radius, max(r.minY + radius, point.y))
            return hypot(x - point.x, y - point.y) <= radius
        }
        return closesAnswer && hit == .orb ? .closeAnswer : hit
    }

    static func retainsFan(at point: CGPoint, frame: CGRect, notification: CGRect?) -> Bool {
        if frame.contains(point) { return true }
        // Keep the adjacent card in place while crossing the gap to it.
        return notification?.insetBy(dx: -16, dy: -12).contains(point) == true
    }
}

struct EdgePresentation: Equatable {
    let fan: EdgeFanStatus?
    let showsIsland: Bool
    let wide: Bool
    let leading: Bool
    var fullToolsHeight: CGFloat = 0
    var feedback = EdgeFeedback()
    var showsRow: Bool { showsIsland && fan == nil }
    var separateAnswer: Bool { showsIsland && fan != nil && fan?.drawerOpen != true }

    func row(in frame: CGRect) -> CGRect {
        guard !wide else { return frame }
        let width = IslandFrameLayout.leftSideWidth + IslandFrameLayout.rightSideWidth
        return CGRect(x: leading ? frame.minX : frame.maxX - width,
                      y: frame.minY, width: width, height: frame.height)
    }
}

/// Short-lived feedback has its own space. The agent, a meeting and a
/// notification may all be active when the user changes transcription mode.
struct EdgeFeedback: Equatable {
    var mode: TranscriptionMode?
    var keyboard: LayoutSwitchIslandStatus?
    var elapsed: String?
    var paused = false
    var smartOnly = false

    var size: CGSize? {
        guard mode != nil || keyboard != nil || elapsed != nil || smartOnly else { return nil }
        let width = (mode != nil ? 72 : 0) + (keyboard != nil ? 46 : 0) + (elapsed != nil ? 76 : 0)
        return CGSize(width: width + 14 + (smartOnly ? 215 : 0), height: 32)
    }
}

/// Visible screen-space rectangles, excluding transparent NSPanel margins.
/// A new readout never moves an existing notification out from under the pointer.
struct EdgePopupLayout: Equatable {
    let anchor: EdgeAnchor
    var expanded = false
    var voice = false
    var answerRing = false
    var occupied: [CGRect] = []

    enum Kind { case answer, request, notification, status }

    func place(_ size: CGSize, in area: CGRect, avoiding notification: CGRect? = nil,
               kind: Kind = .notification) -> CGRect {
        let origin = anchor.orbCenter(in: area)
        let side = anchor.side
        let inward: CGFloat = side == .left || side == .bottom ? 1 : -1
        let bounds = area.insetBy(dx: 10, dy: 3)
        var blocked = occupied
        if expanded { blocked.append(anchor.fanFrame(in: area)) }
        // An action stays still when dictation starts mid-click. Passive
        // messages take the remaining space and never displace a request.
        let reserveVoice = voice || kind == .request || kind == .answer
        let distance: CGFloat = reserveVoice ? (side.horizontal ? 100 : 56) : (answerRing ? 48 : 17)
        let x = origin.x + (side.horizontal ? 0 : inward * (distance + 12 + size.width / 2))
        let y = origin.y + (side.horizontal ? inward * (distance + 12 + size.height / 2) : 0)
        var base = CGRect(x: x - size.width / 2, y: y - size.height / 2,
                          width: size.width, height: size.height)
        if reserveVoice && !side.horizontal {
            // The transcript grows toward the desktop. Keep the two
            // auxiliary rows clear of even its longest live partial.
            blocked.append(CGRect(x: side == .left ? origin.x : origin.x - 212,
                                  y: origin.y - 24, width: 212, height: 48))
            base.origin.x = side == .left ? origin.x + 8 : origin.x - size.width - 8
            if kind == .status { base.origin.y -= 24 + 9 + size.height / 2 }
        }
        if let notification { blocked.append(notification) }
        // Put both cards on the inside of a horizontal edge, including
        // when there isn't space to stack them on both sides of the orb.
        if side.horizontal {
            // Leave room beside the transcript on displays too short to
            // stack a full reply underneath it.
            let span = reserveVoice ? min(area.width, 290) : area.width
            let left = min(area.maxX - span, max(area.minX, origin.x - span / 2))
            if reserveVoice {
                blocked.append(CGRect(x: origin.x - 24, y: side == .top ? origin.y - 56 : origin.y,
                                      width: 48, height: 56))
                blocked.append(CGRect(x: left, y: side == .top ? origin.y - 100 : origin.y + 64,
                                      width: span, height: 36))
            } else {
                blocked.append(CGRect(x: left, y: side == .top ? origin.y - distance : origin.y,
                                      width: span, height: distance))
            }
            if (kind == .status || kind == .notification) && reserveVoice {
                // A top/bottom anchor has two shoulders beside the ring.
                // Keep the compact recorder and mode readout on that axis.
                base.origin.y = side == .top ? area.maxY - 32 - size.height / 2 : area.minY + 32 - size.height / 2
                let right = kind == .status ? anchor.opensRight : !anchor.opensRight
                base.origin.x = right ? origin.x + 42 : origin.x - 42 - size.width
            }
        } else if !reserveVoice {
            blocked.append(CGRect(x: side == .left ? origin.x : origin.x - distance,
                                  y: origin.y - (answerRing ? 24 : 17), width: distance, height: answerRing ? 48 : 34))
        }
        let obstacles = blocked.map { $0.insetBy(dx: -12, dy: -9) }
        let xs = [base.minX] + obstacles.flatMap { [$0.minX - size.width, $0.maxX] }
        let ys = [base.minY] + obstacles.flatMap { [$0.maxY, $0.minY - size.height] }
        var best = base
        var bestScore = CGFloat.infinity
        for px in xs {
            for py in ys {
                let rect = CGRect(x: max(bounds.minX, min(bounds.maxX - size.width, px)),
                                  y: max(bounds.minY, min(bounds.maxY - size.height, py)),
                                  width: size.width, height: size.height)
                let overlap = obstacles.reduce(CGFloat.zero) { total, obstacle in
                    let hit = obstacle.intersection(rect)
                    return total + (hit.isNull ? 0 : hit.width * hit.height)
                }
                let score = overlap * 1000 + hypot(rect.minX - base.minX, rect.minY - base.minY)
                if score < bestScore { best = rect; bestScore = score }
            }
        }
        return best
    }
}
