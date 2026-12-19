import AppKit
import Combine

enum IslandPosition: String, CaseIterable {
    case notch, right, left, top, bottom

    var title: String {
        switch self {
        case .notch: "Notch"
        case .right: "Right edge"
        case .left: "Left edge"
        case .top: "Top edge"
        case .bottom: "Bottom edge"
        }
    }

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

    @Published private(set) var position: IslandPosition
    private(set) var fraction: CGFloat

    init(defaults: UserDefaults = .standard, center: NotificationCenter = .default) {
        self.defaults = defaults
        self.center = center
        position = IslandPosition(rawValue: defaults.string(forKey: Self.positionKey) ?? "") ?? .notch
        let saved = defaults.object(forKey: Self.fractionKey) as? Double ?? 0.47
        fraction = saved.isFinite ? min(1, max(0, saved)) : 0.47
    }

    func set(_ side: IslandPosition, fraction value: CGFloat? = nil) {
        let next = value.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil } ?? fraction
        guard side != position || next != fraction else { return }
        fraction = next
        position = side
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

    func compactFrame(in area: CGRect) -> CGRect {
        let width = IslandFrameLayout.leftSideWidth + IslandFrameLayout.syntheticNotchWidth
            + IslandFrameLayout.rightSideWidth
        let height: CGFloat = 38
        let room = height + IslandFrameLayout.agentWingGap + IslandFrameLayout.agentAnswerZoneHeight
        let fan = fanFrame(in: area)
        let inset: CGFloat = 30
        let proposedX = side.horizontal ? fan.midX - width / 2
            : (side == .left ? area.minX + inset : area.maxX - width - inset)
        let margin = min(Self.answerWidth + 8, max(0, area.width - width - inset * 2))
        let x = max(area.minX + (opensRight ? inset : margin),
                    min(proposedX, area.maxX - width - (opensRight ? margin : inset)))
        let topLimit = area.maxY - (side == .top ? inset : 12)
        let proposedTop = side == .top ? topLimit : fan.midY + 165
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
}

enum EdgeFanTarget: Hashable {
    case orb
    case tool(HoverTool)
}

/// Local AppKit coordinates (y up). Rendering and pointer dispatch share
/// the exact same rectangles. Only the retention region spans gaps.
struct EdgeFanLayout: Equatable {
    let anchor: EdgeAnchor
    let tools: [HoverTool]

    init(anchor: EdgeAnchor, slots: [HoverTool], recording: Bool = false) {
        self.anchor = anchor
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
        case .orb:
            let d: CGFloat = open ? 48 : 34
            let inset: CGFloat = open ? 24 : 0
            let x = side.horizontal ? w / 2 : (side == .left ? inset : w - inset)
            let y = side.horizontal ? (side == .top ? h - inset : inset) : h / 2
            return CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d)
        case .tool(let tool):
            guard open, let i = tools.firstIndex(of: tool) else { return .zero }
            let width: CGFloat = 130
            if side.horizontal {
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
            let inset = (78 - curve * row * row).rounded()
            return CGRect(x: side == .left ? inset : w - inset - width,
                          y: h / 2 - 21 - row * spacing, width: width, height: 42)
        }
    }

    func target(at point: CGPoint, open: Bool) -> EdgeFanTarget? {
        guard CGRect(origin: .zero, size: size).contains(point) else { return nil }
        return targets.first { target in
            let r = rect(target, open: open)
            guard r.contains(point) else { return false }
            let radius = r.height / 2
            let x = min(r.maxX - radius, max(r.minX + radius, point.x))
            return hypot(x - point.x, r.midY - point.y) <= radius
        }
    }
}

struct EdgePresentation: Equatable {
    let fan: EdgeFanStatus?
    let showsIsland: Bool
    let wide: Bool
    let leading: Bool

    func row(in frame: CGRect) -> CGRect {
        guard !wide else { return frame }
        let width = IslandFrameLayout.leftSideWidth + IslandFrameLayout.rightSideWidth
        return CGRect(x: leading ? frame.minX : frame.maxX - width,
                      y: frame.minY, width: width, height: frame.height)
    }
}
