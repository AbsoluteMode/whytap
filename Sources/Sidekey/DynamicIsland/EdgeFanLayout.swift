import AppKit
import Combine

enum IslandPosition: String {
    case right, left, top, bottom
    var horizontal: Bool { self == .top || self == .bottom }
}

/// The position is local to this Mac, like the island's display choice.
@MainActor
final class EdgeFanPreferences: ObservableObject {
    static let shared = EdgeFanPreferences()
    private let defaults: UserDefaults
    private let center: NotificationCenter
    private nonisolated static let positionKey = "sidekey.dynamicIsland.position"
    private nonisolated static let freeKey = "sidekey.dynamicIsland.freePosition"
    private nonisolated static let fractionKey = "sidekey.dynamicIsland.edgeFraction"
    private nonisolated static let lastEdgeKey = "sidekey.dynamicIsland.lastEdge"

    /// Temporary, scoped to the last page of the active setup window.
    @Published var showsOnboardingHint = false
    @Published private(set) var position: IslandPosition
    private(set) var fraction: CGFloat

    private nonisolated static func initialPlacement(in defaults: UserDefaults) -> EdgeAnchor? {
        guard !OnboardingLaunch.hasRunBefore(in: defaults),
              [positionKey, lastEdgeKey, fractionKey, freeKey].allSatisfy({ defaults.object(forKey: $0) == nil })
        else { return nil }
        // AppKit measures a vertical edge from the bottom. Start 16% below the top.
        return EdgeAnchor(side: .left, fraction: 0.84)
    }

    /// The first launch marker would otherwise turn an untouched new profile
    /// into a legacy one on restart. Keep its placement local like a drag.
    nonisolated static func prepareForFirstLaunch(in defaults: UserDefaults) {
        guard let anchor = initialPlacement(in: defaults) else { return }
        defaults.set(anchor.side.rawValue, forKey: positionKey)
        defaults.set(Double(anchor.fraction), forKey: fractionKey)
    }

    init(defaults: UserDefaults = .standard, center: NotificationCenter = .default) {
        self.defaults = defaults
        self.center = center
        // Edge may be rendered before the first launch is consumed.
        if let initial = Self.initialPlacement(in: defaults) {
            position = initial.side
            fraction = initial.fraction
            return
        }
        // Older builds stored "notch" (or no position at all) and kept the
        // previous edge separately. Resolve it without rewriting either key
        // on launch. The next drag saves the user's new choice.
        position = defaults.string(forKey: Self.positionKey).flatMap(IslandPosition.init(rawValue:))
            ?? defaults.string(forKey: Self.lastEdgeKey).flatMap(IslandPosition.init(rawValue:))
            ?? EdgeAnchor.defaultPosition.side
        let saved = defaults.object(forKey: Self.fractionKey) as? Double
        fraction = saved.flatMap { $0.isFinite ? min(1, max(0, CGFloat($0))) : nil }
            ?? EdgeAnchor.defaultPosition.fraction
        if let saved = defaults.array(forKey: Self.freeKey) as? [Double], saved.count == 2,
           saved.allSatisfy({ $0.isFinite && (0...1).contains($0) }) {
            // Recover the old light on the selected display without asking
            // currentDescriptor() for the preferences being initialized here.
            let area = IslandScreenCache.shared.selectedDescriptor().visibleFrame
            let anchor = EdgeAnchor.legacyPlacement(x: saved[0], y: saved[1], in: area)
            position = anchor.side
            fraction = anchor.fraction
        }
    }

    func set(_ side: IslandPosition, fraction value: CGFloat? = nil) {
        let next = value.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil } ?? fraction
        set(EdgeAnchor(side: side, fraction: next))
    }

    func set(_ anchor: EdgeAnchor) {
        guard anchor != edge else { return }
        let side = anchor.side
        let next = anchor.fraction
        defaults.removeObject(forKey: Self.freeKey)
        fraction = next
        position = side
        defaults.set(side.rawValue, forKey: Self.lastEdgeKey)
        defaults.set(side.rawValue, forKey: Self.positionKey)
        defaults.set(Double(next), forKey: Self.fractionKey)
        IslandScreenResolver.announcePlacementChange(in: center)
    }

    var edge: EdgeAnchor {
        EdgeAnchor(side: position, fraction: fraction)
    }
}

struct EdgeAnchor: Equatable {
    static let defaultPosition = EdgeAnchor(side: .right, fraction: 0.47)
    let side: IslandPosition
    let fraction: CGFloat

    /// Direction with more room for the answer, previews and secondary cards.
    var alignsToBottom: Bool { side == .bottom || (!side.horizontal && fraction < 0.5) }
    var opensRight: Bool { side == .left || (side.horizontal && fraction < 0.5) }
    var fanSize: CGSize {
        side.horizontal ? CGSize(width: 548, height: 200) :
            CGSize(width: EdgeInputLayout.requiredWidth, height: 314)
    }

    static func nearest(to cursor: CGPoint, in area: CGRect, preferring previous: IslandPosition? = nil) -> EdgeAnchor {
        let distances: [(IslandPosition, CGFloat)] = [
            (.left, cursor.x - area.minX), (.right, area.maxX - cursor.x),
            (.bottom, cursor.y - area.minY), (.top, area.maxY - cursor.y)
        ]
        let side = distances.min { lhs, rhs in
            if lhs.1 == rhs.1 { return lhs.0 == previous && rhs.0 != previous }
            return lhs.1 < rhs.1
        }?.0 ?? .right
        let value = side.horizontal ? (cursor.x - area.minX) / max(1, area.width)
                                    : (cursor.y - area.minY) / max(1, area.height)
        return EdgeAnchor(side: side, fraction: min(1, max(0, value)))
    }

    func fanFrame(in area: CGRect, size proposed: CGSize? = nil) -> CGRect {
        let span = proposed ?? fanSize
        let size = CGSize(width: min(area.width, span.width), height: min(area.height, span.height))
        let x = area.minX + (area.width * fraction).rounded()
        let y = area.minY + (area.height * fraction).rounded()
        if side.horizontal {
            return CGRect(x: max(area.minX, min(x - size.width / 2, area.maxX - size.width)),
                          y: side == .top ? area.maxY - size.height : area.minY,
                          width: size.width, height: size.height)
        }
        // A taller search surface grows down from the current top. SwiftUI's
        // top-leading origin then stays in place during the field transition.
        let top = min(area.maxY, y + min(fanSize.height, size.height) / 2)
        return CGRect(x: side == .left ? area.minX : area.maxX - size.width,
                      y: max(area.minY, top - size.height),
                      width: size.width, height: size.height)
    }

    // The panel has room for all tools. Only the ring needs to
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

    func inputLayout(in area: CGRect) -> EdgeInputLayout {
        EdgeInputLayout(side: side, origin: orbCenter(in: area), bounds: area)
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
        let margin = min(Self.answerWidth + 8 + IslandFrameLayout.answerCloseReach, max(0, area.width - width - inset * 2))
        let x = max(area.minX + (opensRight ? inset : margin),
                    min(proposedX, area.maxX - width - (opensRight ? margin : inset)))
        let topLimit = area.maxY - (side == .top ? inset : 12)
        let proposedTop = side == .top ? topLimit : orb.y + 165
        let top = min(topLimit, max(area.minY + room + (side == .bottom ? inset : 12), proposedTop))
        return CGRect(x: x, y: top - height, width: width, height: height)
    }

    // The host reserves room for the answer and its left close button. A
    // drawer can share it with a completed answer, keeping both clickable.
    static let answerWidth = min(IslandFrameLayout.leftNotificationWidth,
                                 IslandFrameLayout.rightAgentZoneWidth) - 8

    func answerOffset(compactWidth: CGFloat) -> CGFloat {
        opensRight ? Self.answerWidth + 8 + IslandFrameLayout.answerCloseReach : -(compactWidth + 8)
    }

    func wingOffset(_ width: CGFloat) -> CGFloat { opensRight ? 0 : -width }

    /// The close target sits outside the card on the left.
    /// Reserve its reach before moving the host, even while the pointer is away.
    func answerFootprint(_ card: CGRect) -> CGRect {
        guard !card.isNull else { return card }
        let reach = IslandFrameLayout.answerCloseReach
        return CGRect(x: card.minX - reach, y: card.minY,
                      width: card.width + reach, height: card.height)
    }

    func answerFrame(_ size: CGSize, in area: CGRect, expanded: Bool, voice: Bool,
                     expandedBounds: CGRect? = nil, occupied: [CGRect] = [], dropSlot: CGRect? = nil) -> CGRect {
        EdgePopupLayout(anchor: self, expanded: expanded, voice: voice, answerClose: true,
                        occupied: occupied, expandedBounds: expandedBounds, dropSlot: dropSlot)
            .place(size, in: area, kind: .answer)
    }
}

enum EdgeFanTarget: Hashable {
    case orb
    case closeAnswer
    case search
    case tool(HoverTool)
    case add
    case hotkey(HoverTool) // A menu action, never a separate visible button.
}

/// AppKit coordinates (y up). Layout is measured only when the screen,
/// bindings or selection changes. Hover never reflows a neighboring tool.
struct EdgeFanLayout: Equatable {
    static let lightWidth: CGFloat = 4
    static let lightInset = lightWidth / 2 + 2
    static let lightLength: CGFloat = 30
    /// Between the halves when a meeting shares the light.
    static let lightGap: CGFloat = 2
    static let triggerRadius: CGFloat = 17
    // WHY: .project-docs/decisions/2026-12-30-edge-component-spacing.md
    static let lightDepth = lightInset + lightWidth / 2
    static let passiveInset = max(triggerRadius + 1, lightDepth + EdgeInputLayout.gap)
    static let toolRadius: CGFloat = 10
    static let buttonHeight: CGFloat = 32
    static let magnification: CGFloat = 1.10
    static let searchWidth: CGFloat = 184
    /// The × of a finished answer stands between the light and the card.
    static let closeSize = CGSize(width: 38, height: 44)
    static let closeRadius: CGFloat = 13
    private static let columnStep: CGFloat = 42
    private static let nearInset = EdgeInputLayout.diameter + EdgeInputLayout.gap
    private static let firstRow = nearInset + buttonHeight / 2

    private static func columnInset(fromAxis delta: CGFloat) -> CGFloat {
        let steps = delta / columnStep
        // The open tool ring is flush, unlike the voice ring. Keep the
        // centre card (or the two straddling the axis) a gap from its rim.
        return max(16, nearInset - 7 * max(0, steps * steps - 0.25))
    }

    /// Keep a vertically dragged card on the same curve as its neighbours.
    func columnShift(from y: CGFloat, by dy: CGFloat) -> CGFloat {
        let shift = Self.columnInset(fromAxis: y + dy - axis) - Self.columnInset(fromAxis: y - axis)
        return anchor.side == .right ? -shift : shift
    }
    private static let rowStep: CGFloat = 45
    private static let gap: CGFloat = 10
    private static let margin: CGFloat = 12

    let anchor: EdgeAnchor
    let window: EdgeFanWindow
    let tools: [HoverTool]
    let mirrored: Bool
    let singleColumn: Bool
    let searchOpen: Bool
    let emptyResult: CGRect?
    let labels: [HoverTool: EdgeShortcutLabel]
    let frame: CGRect
    var size: CGSize { frame.size }
    let dropSlot: CGRect?
    private let axis: CGFloat
    private let resting: [EdgeFanTarget: CGRect]
    let buttons: [EdgeFanTarget]
    // A card crossing a line break should fade
    // into the new group, never fly diagonally across other labels.
    let motionGroup: [EdgeFanTarget: Int]
    let targets: [EdgeFanTarget]
    private(set) var menuBounds = CGRect.zero
    private(set) var surfaceBounds = CGRect.zero

    @MainActor
    init(anchor: EdgeAnchor, slots: [HoverTool], recording: Bool = false, in area: CGRect? = nil,
         selected: [HoverTool]? = nil, mode: TranscriptionMode = .fast,
         bindings: [HoverTool: HotkeyShortcut] = [:], offset: Int = 0, search: EdgeFanSearch? = nil,
         dropAvoiding: [CGRect] = []) {
        self.anchor = anchor
        searchOpen = search != nil
        let window = EdgeFanWindow(selection: selected ?? slots, recording: recording, offset: offset,
                                   matches: search?.matches)
        self.window = window
        let visible = window.tools
        tools = visible
        let measured = searchOpen ? EdgeFanWindow.available(HoverTool.allCases, recording: recording) : window.allTools
        let labels = Dictionary(uniqueKeysWithValues: measured.map { tool in
            (tool, EdgeShortcutLabel(tool: tool, mode: mode, shortcut: bindings[tool],
                                     query: search?.results?.shotQuery ?? ""))
        })
        self.labels = labels
        let horizontal = anchor.side.horizontal
        let searchWidth: CGFloat = search == nil ? 40 : Self.searchWidth
        let empty = window.filtering && visible.isEmpty
        var cards = visible.map(EdgeFanTarget.tool)
        var widths = visible.map { labels[$0]?.width ?? 0 }
        if !horizontal {
            cards.insert(.search, at: 0)
            widths.insert(searchWidth, at: 0)
        }
        // The empty message borrows the add slot for measurement only.
        if !window.filtering || empty {
            cards.append(.add)
            widths.append(empty ? 126 : 40)
        }
        // A shorter query must not flip the horizontal reading direction,
        // change the row count under the editor, or move the panel.
        let reserved = measured.map { tool -> CGFloat in
            let width = labels[tool]?.width ?? 0
            guard search != nil && tool == .screenshot else { return width }
            return max(width, EdgeShortcutLabel(tool: tool, mode: mode,
                                                shortcut: bindings[tool], query: "ocr").width)
        }
        let largest = max(widths.max() ?? 40, reserved.max() ?? 0)
        let work = area.flatMap { $0.isEmpty ? nil : $0 }
        let maxWidth = work?.width ?? 1024
        let maxHeight = work?.height ?? 640
        // Keep the host frame and reading direction fixed while scrolling. On
        // small displays allow room for the widest possible group after a swap.
        var longestRow: CGFloat = ceil(40 * Self.magnification)
        for width in reserved.sorted(by: >).prefix(EdgeFanWindow.limit) {
            longestRow += ceil(width * Self.magnification) + Self.gap
        }
        // Search and add occupy opposite ends of a column. Horizontal
        // layouts give the search bar its own band above the commands.
        let slotCount = searchOpen ? EdgeFanWindow.limit + (horizontal ? 1 : 2) : cards.count
        let across = Int((maxWidth - 2 * Self.margin + Self.gap) / (ceil(largest * Self.magnification) + Self.gap))
        let perRow: Int = longestRow + 2 * Self.margin <= maxWidth ? slotCount : max(1, min(3, across))
        let perColumn = max(1, min(11, Int((maxHeight - 2 * Self.margin) / Self.columnStep)))
        let perLine = horizontal ? perRow : perColumn
        let lines = (slotCount + perLine - 1) / perLine
        singleColumn = !horizontal && lines == 1
        let count = (slotCount + lines - 1) / lines
        // A compact fan stays centred on the ring. Leave enough transparent
        // room below it for five matches so opening search keeps the loupe
        // under the pointer unless the screen itself ends there.
        let missing = searchOpen && singleColumn ? max(0, EdgeFanWindow.limit - window.savedTools.count) : 0
        let extraBelow = CGFloat(missing) * Self.columnStep / 2
        let columnWidth = ceil(largest * Self.magnification) + Self.gap
        let rowWidth = lines == 1 ? longestRow : CGFloat(count) * columnWidth
        // On a narrow top edge the editor can cover the ring on either
        // side. Reserve its own row for the whole session, including no hits.
        let stackedSearch = anchor.side == .top && searchOpen && work.map { area in
            let center = anchor.orbCenter(in: area).x
            let space = anchor.opensRight ? area.maxX - center : center - area.minX
            return space < 36 + searchWidth + Self.margin
        } == true
        let rowOffset: CGFloat = stackedSearch ? Self.rowStep : 0
        let needed = horizontal
            ? CGSize(width: rowWidth + 2 * Self.margin, height: 152 + rowOffset + CGFloat(lines - 1) * Self.rowStep)
            : CGSize(width: 76 + CGFloat(lines) * columnWidth,
                     height: max(anchor.fanSize.height, CGFloat(count) * Self.columnStep + 16) + extraBelow)
        let span = CGSize(width: min(maxWidth, max(anchor.fanSize.width, needed.width)),
                          height: min(maxHeight, max(anchor.fanSize.height, needed.height)))
        let base = work.map { anchor.fanFrame(in: $0, size: span) } ?? CGRect(origin: .zero, size: span)
        // A second panel can push the strip past the usual transparent
        // host. Grow only the necessary edges, keeping the ring anchored.
        let dropSlot = work.flatMap { anchor.inputLayout(in: $0).displacedDropSlot(avoiding: dropAvoiding) }
        self.dropSlot = dropSlot
        let frame = dropSlot.map { base.union($0) } ?? base
        self.frame = frame
        let size = frame.size
        let axis: CGFloat
        if let work {
            let orb = anchor.orbCenter(in: work)
            axis = horizontal ? orb.x - frame.minX : orb.y - frame.minY
        } else {
            axis = (horizontal ? size.width : size.height) / 2
        }
        self.axis = axis
        let mirrored = horizontal && axis > size.width / 2 && axis > size.width - rowWidth / 2 - Self.margin
        self.mirrored = mirrored
        var frames: [EdgeFanTarget: CGRect] = [:]
        var groups: [EdgeFanTarget: Int] = [:]
        for (i, card) in cards.enumerated() {
            groups[card] = i / count + 1
        }
        groups[.search] = 0
        motionGroup = groups
        for first in stride(from: 0, to: cards.count, by: count) {
            let indices = first..<min(first + count, cards.count)
            let line = CGFloat(first / count)
            if horizontal {
                let lengths = indices.map { ceil(widths[$0] * Self.magnification) }
                let span = lengths.reduce(0, +) + Self.gap * CGFloat(indices.count - 1)
                let left = max(Self.margin, min(size.width - span - Self.margin, axis - span / 2))
                var start = mirrored ? left + span : left
                for (i, length) in zip(indices, lengths) {
                    let center = start + (mirrored ? -length : length) / 2
                    let distance = max(0, abs(center - axis) - length / 2 - Self.gap / 2)
                    let depth = Self.firstRow + rowOffset + line * Self.rowStep - min(8, distance / 16).rounded()
                    let y = anchor.side == .top ? size.height - depth : depth
                    frames[cards[i]] = CGRect(x: (center - widths[i] / 2).rounded(), y: y - Self.buttonHeight / 2,
                                              width: widths[i], height: Self.buttonHeight)
                    start += (mirrored ? -1 : 1) * (length + Self.gap)
                }
            } else {
                let half = CGFloat(min(count, slotCount - first) - 1) * Self.columnStep / 2
                let center = max(half + 24, min(size.height - half - 24, axis - extraBelow))
                for i in indices {
                    let y = (center + half - CGFloat(i - first) * Self.columnStep).rounded()
                    let inset = line == 0 ? Self.columnInset(fromAxis: y - axis).rounded()
                                          : Self.nearInset + line * columnWidth
                    let x = anchor.side == .left ? inset : size.width - inset - widths[i]
                    frames[cards[i]] = CGRect(x: x, y: y - Self.buttonHeight / 2,
                                              width: widths[i], height: Self.buttonHeight)
                }
            }
        }
        if horizontal {
            // Above a top-edge row, share the ring's band and open away
            // from it. At the bottom the field sits above the highest row.
            let top = anchor.side == .top
            let start = top && !stackedSearch
                ? (anchor.opensRight ? axis + 36 : axis - 36 - searchWidth)
                : axis - searchWidth / 2
            let x = min(size.width - searchWidth - Self.margin, max(Self.margin, start))
            let y = top ? size.height - (stackedSearch ? Self.firstRow : 24)
                        : Self.firstRow + CGFloat(lines) * Self.rowStep
            frames[.search] = CGRect(x: x.rounded(), y: y - Self.buttonHeight / 2,
                                     width: searchWidth, height: Self.buttonHeight)
            cards.insert(.search, at: 0)
        }
        emptyResult = empty ? frames.removeValue(forKey: .add) : nil
        if empty { cards.removeLast() }
        resting = frames
        buttons = cards
        targets = [.orb] + cards
        // Pointer routing runs on every mouse move. No remeasuring, creating
        // arrays or joining per-command hit rectangles along that path.
        let bounds = CGRect(origin: .zero, size: size)
        var hull = cards.reduce(rect(.orb, open: true)) { $0.union(rect($1, open: true, magnified: true)) }
        // A shorter page must not close the fan or move nearby notifications
        // while the mouse is still. Hit testing still uses only visible cards.
        if window.maxOffset > 0 || searchOpen {
            let halfHeight = ceil(Self.buttonHeight * Self.magnification / 2)
            if horizontal {
                let left = max(Self.margin, min(size.width - rowWidth - Self.margin, axis - rowWidth / 2))
                let depth = Self.firstRow + rowOffset + CGFloat(lines - 1) * Self.rowStep + halfHeight
                hull = CGRect(x: left, y: anchor.side == .top ? size.height - depth : 0,
                              width: rowWidth, height: depth)
            } else if let field = frames[.search] {
                let depth = Self.nearInset + CGFloat(lines) * columnWidth - Self.gap
                let height = CGFloat(count - 1) * Self.columnStep + 2 * halfHeight
                hull = CGRect(x: anchor.side == .left ? 0 : size.width - depth,
                              y: field.midY + halfHeight - height, width: depth, height: height)
            }
        }
        if let emptyResult { hull = hull.union(emptyResult) }
        // Keep the magnified cards and the stable search envelope reserved.
        // The pointer can also cross a transparent border around them, but
        // a popup must not add its own gutter on top of that border.
        surfaceBounds = hull.union(rect(.orb, open: true)).union(rect(.search, open: true, magnified: true))
            .intersection(bounds)
        // Preserve the side menu's former hover reach as the buttons move
        // closer. This space keeps the menu open but never takes a click.
        let hover = Self.gap + (horizontal ? 0 : EdgeInputLayout.margin)
        menuBounds = surfaceBounds.insetBy(dx: -hover, dy: -Self.gap).intersection(bounds)
    }

    // The trigger and voice input stay anchored to the screen boundary.
    // Moving the light inward must not move either of them.
    private var boundary: CGPoint {
        let side = anchor.side
        return CGPoint(x: side.horizontal ? axis : (side == .left ? 0 : size.width),
                       y: side.horizontal ? (side == .top ? size.height : 0) : axis)
    }

    var input: EdgeInputLayout {
        EdgeInputLayout(side: anchor.side, origin: boundary, bounds: CGRect(origin: .zero, size: size),
                        dropSlot: dropSlot?.offsetBy(dx: -frame.minX, dy: -frame.minY))
    }

    /// Keep the passive legend clear of the whole pointer target. Only
    /// the legend can slide along the boundary to clear a corner.
    func editFrame(for legend: CGSize) -> CGRect {
        let side = anchor.side
        let gap = Self.passiveInset
        let x = side.horizontal ? min(size.width - legend.width - 4, max(4, (axis - legend.width / 2).rounded()))
            : (side == .left ? gap : size.width - gap - legend.width)
        let y = side.horizontal ? (side == .top ? size.height - gap - legend.height : gap)
            : (axis - legend.height / 2).rounded()
        return CGRect(x: x, y: y, width: legend.width, height: legend.height)
    }

    func rect(_ target: EdgeFanTarget, open: Bool, magnified: Bool = false) -> CGRect {
        let side = anchor.side
        switch target {
        case .closeAnswer:
            // Where the voice ring opens, clear of the light and its levels.
            // WHY: .project-docs/decisions/2026-12-30-edge-stays-beside-answer.md
            let close = Self.closeSize
            let inset = Self.passiveInset + (side.horizontal ? close.height : close.width) / 2
            let x = side.horizontal ? axis : (side == .left ? inset : size.width - inset)
            let y = side.horizontal ? (side == .top ? size.height - inset : inset) : axis
            return CGRect(x: x - close.width / 2, y: y - close.height / 2, width: close.width, height: close.height)
        case .orb:
            let depth = open ? EdgeInputLayout.diameter : Self.lightWidth
            let length = open ? depth : Self.lightLength
            let inset = open ? depth / 2 : Self.lightInset
            let x = side.horizontal ? axis : (side == .left ? inset : size.width - inset)
            let y = side.horizontal ? (side == .top ? size.height - inset : inset) : axis
            let width = side.horizontal ? length : depth
            let height = side.horizontal ? depth : length
            return CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
        case .hotkey: return .zero
        case .tool, .add, .search:
            guard open, let rect = resting[target] else { return .zero }
            guard magnified, target != .search || !searchOpen else { return rect }
            // Keep the settled title, symbol and keycaps on whole points.
            let dx = (rect.width * (Self.magnification - 1)).rounded()
            let dy = (rect.height * (Self.magnification - 1) / 2).rounded() * 2
            let offset = side.horizontal ? (dx / 2).rounded() : (side == .right ? dx : 0)
            return CGRect(x: rect.minX - offset, y: rect.minY - dy / 2,
                          width: rect.width + dx, height: rect.height + dy)
        }
    }

    func target(at point: CGPoint, open: Bool, closesAnswer: Bool = false,
                drawerOpen: Bool = false, fullRing: Bool = false,
                magnified: EdgeFanTarget? = nil) -> EdgeFanTarget? {
        // AppKit places the pointer exactly on maxX/maxY at the right and top
        // edges. CGRect.contains excludes both of those coordinates.
        guard (0...size.width).contains(point.x), (0...size.height).contains(point.y) else { return nil }
        func covers(_ r: CGRect, radius: CGFloat) -> Bool {
            guard r.contains(point) else { return false }
            let x = min(r.maxX - radius, max(r.minX + radius, point.x))
            let y = min(r.maxY - radius, max(r.minY + radius, point.y))
            return hypot(x - point.x, y - point.y) <= radius
        }
        // The × gives way to open tools and to the voice ring.
        if closesAnswer && !open && !drawerOpen && !fullRing,
           covers(rect(.closeAnswer, open: false), radius: Self.closeRadius) { return .closeAnswer }
        // Keep the 17 pt edge target under the pointer as the light opens.
        // An open command has its own full-size close button.
        if !drawerOpen && (open || !fullRing) {
            if hypot(point.x - boundary.x, point.y - boundary.y) <= Self.triggerRadius { return .orb }
            if !open { return nil }
        }
        return targets.first { target in
            let shown = target == .orb ? (open || drawerOpen || fullRing) : open && !drawerOpen
            let r = rect(target, open: shown, magnified: target == magnified)
            return covers(r, radius: target == .orb ? r.height / 2
                : Self.toolRadius * (target == magnified ? Self.magnification : 1))
        }
    }

    static func retainsFan(at point: CGPoint, frame: CGRect, notification: CGRect?, meeting: CGRect? = nil) -> Bool {
        if (frame.minX...frame.maxX).contains(point.x), (frame.minY...frame.maxY).contains(point.y) { return true }
        // Keep the adjacent card in place while crossing the gap to it.
        if notification?.insetBy(dx: -16, dy: -12).contains(point) == true { return true }
        guard let meeting else { return false }
        let control = meeting.insetBy(dx: -16, dy: -12)
        if control.contains(point) { return true }
        // Near a corner Stop may sit beside the fan. Keep the fan open
        // along any straight path to it, without capturing gap clicks.
        // Interpolate the four bounds from fan (0) to control (1).
        var low: CGFloat = 0, high: CGFloat = 1
        func inside(_ start: CGFloat, _ end: CGFloat) -> Bool {
            if start >= 0 && end >= 0 { return true }
            if start < 0 && end < 0 { return false }
            let crossing = start / (start - end)
            if start < 0 { low = max(low, crossing) } else { high = min(high, crossing) }
            return low <= high
        }
        return inside(point.x - frame.minX, point.x - control.minX)
            && inside(frame.maxX - point.x, control.maxX - point.x)
            && inside(point.y - frame.minY, point.y - control.minY)
            && inside(frame.maxY - point.y, control.maxY - point.y)
    }
}

struct EdgePresentation: Equatable {
    let fan: EdgeFanStatus?
    let showsIsland: Bool
    let wide: Bool
    let leading: Bool
    // A pinned editor and other auxiliary rows keep their own controls.
    // Their boundary indicator only reports state and never handles a click.
    var indicator: EdgeFanStatus?
    var update: IslandUpdateGeometry?
    var displayedFan: EdgeFanStatus? { fan ?? indicator }
    var rowBesideLight: Bool {
        showsRow && !pinnedEditor && indicator?.showsFullRing == false
    }

    // Only the pinned key editor must keep its location during recording.
    var pinnedEditor = false
    var boundaryInset: CGFloat {
        if let indicator {
            return pinnedEditor || indicator.showsFullRing
                ? EdgeInputLayout.margin + EdgeCommandLayout.ringInset : EdgeFanLayout.passiveInset
        }
        return fan != nil ? EdgeCommandLayout.ringInset : EdgeCommandLayout.outerInset
    }
    var markOnly = false
    var feedback = EdgeFeedback()
    // SwiftUI coordinates. At the bottom, Retry moves below the answer
    // inside the same host. AppKit inverts only the vertical coordinate.
    var rowOffset: CGSize = .zero
    // Approval prompts use only the close action in their row.
    var reservesCardClose = true

    func answerFootprint(_ card: CGRect, at anchor: EdgeAnchor) -> CGRect {
        reservesCardClose ? anchor.answerFootprint(card) : card
    }
    var showsRow: Bool { showsIsland && fan == nil }
    var separateAnswer: Bool { showsIsland && fan != nil && fan?.drawerOpen != true }

    func rowWidth(in width: CGFloat) -> CGFloat {
        if let update { return update.width }
        if wide { return width }
        return IslandFrameLayout.rightSideWidth
    }

    func row(in frame: CGRect) -> CGRect {
        let frame = frame.offsetBy(dx: rowOffset.width, dy: -rowOffset.height)
        let width = rowWidth(in: frame.width)
        return CGRect(x: leading ? frame.minX : frame.maxX - width,
                      y: frame.maxY - (update?.canvas.height ?? frame.height),
                      width: width, height: update?.height ?? frame.height)
    }
}

/// Short-lived feedback has its own space. The agent, a meeting and a
/// notification may all be active when the user changes transcription mode.
struct EdgeFeedback: Equatable {
    static let modeWidth: CGFloat = 142
    var mode: TranscriptionMode?
    var keyboard: LayoutSwitchIslandStatus?
    var elapsed: String?
    var paused = false
    var smartOnly = false
    var actionCompleted = false

    var size: CGSize? {
        guard mode != nil || keyboard != nil || elapsed != nil || smartOnly || actionCompleted else { return nil }
        var width: CGFloat = (keyboard != nil ? 46 : 0) + (elapsed != nil ? 76 : 0) + (smartOnly ? 215 : 0)
        if actionCompleted { width += 24 + (width == 0 && mode == nil ? 0 : 8) }
        let margin: CGFloat = width == 0 ? 8 : 14
        if mode != nil { width += Self.modeWidth }
        return CGSize(width: width + margin, height: mode == nil ? 32 : 36)
    }
}

/// Visible screen-space rectangles, excluding transparent NSPanel margins.
/// A new readout never moves an existing notification out from under the pointer.
struct EdgePopupLayout: Equatable {
    let anchor: EdgeAnchor
    var expanded = false
    var voice = false
    var answerRing = false
    /// A passive indicator paints the voice ring without the transcript lane.
    var indicatorVoice = false
    var answerClose = false
    var occupied: [CGRect] = []
    var expandedBounds: CGRect?
    var dropSlot: CGRect?

    func voiceFrame(in area: CGRect) -> CGRect {
        if let dropSlot { return dropSlot }
        let input = anchor.inputLayout(in: area)
        return input.strip(width: input.maximumWidth)
    }

    /// The actual controls are also obstacles for clients placing their
    /// own windows (translations, readouts, detached tools and row previews).
    func obstacles(in area: CGRect, hitZone: Bool = true) -> [CGRect] {
        var result = occupied
        if expanded {
            result.append(expandedBounds ?? anchor.fanFrame(in: area))
        } else {
            result.append(boundary(in: area, hitZone: hitZone))
            if voice { result.append(voiceFrame(in: area)) }
        }
        return result
    }

    private func boundaryDepth(hitZone: Bool) -> CGFloat {
        if voice || indicatorVoice { return EdgeInputLayout.diameter + EdgeInputLayout.margin }
        if answerClose {
            let close = EdgeFanLayout.closeSize
            return EdgeFanLayout.passiveInset + (anchor.side.horizontal ? close.height : close.width)
        }
        if answerRing { return EdgeInputLayout.diameter }
        return hitZone ? EdgeFanLayout.passiveInset : EdgeFanLayout.lightDepth
    }

    func boundary(in area: CGRect, hitZone: Bool = true) -> CGRect {
        if voice || indicatorVoice { return anchor.inputLayout(in: area).ring }
        let origin = anchor.orbCenter(in: area)
        let depth = boundaryDepth(hitZone: hitZone)
        let span = answerClose || answerRing ? EdgeInputLayout.diameter : EdgeFanLayout.lightLength
        switch anchor.side {
        case .left: return CGRect(x: origin.x, y: origin.y - span / 2, width: depth, height: span)
        case .right: return CGRect(x: origin.x - depth, y: origin.y - span / 2, width: depth, height: span)
        case .bottom: return CGRect(x: origin.x - span / 2, y: origin.y, width: span, height: depth)
        case .top: return CGRect(x: origin.x - span / 2, y: origin.y - depth, width: span, height: depth)
        }
    }

    enum Kind { case answer, request, notification, status }

    func place(_ size: CGSize, in area: CGRect, avoiding notification: CGRect? = nil,
               kind: Kind = .notification, iconWidth: CGFloat? = nil) -> CGRect {
        let origin = anchor.orbCenter(in: area)
        let side = anchor.side
        let inward: CGFloat = side == .left || side == .bottom ? 1 : -1
        let bounds = area.insetBy(dx: 10, dy: 3)
        var blocked = occupied
        if expanded { blocked.append(expandedBounds ?? anchor.fanFrame(in: area)) }
        if let notification { blocked.append(notification) }
        // Only a live input needs the transcript lane. Reserve its maximum
        // width once, so individual words never nudge a button or link.
        // WHY: docs/decisions/2026-12-24-edge-panel-motion.md
        let input = anchor.inputLayout(in: area)
        let hasInput = voice && !expanded
        let distance = boundaryDepth(hitZone: false)
        let x = origin.x + (side.horizontal ? 0 : inward * (distance + EdgeInputLayout.gap + size.width / 2))
        let y = origin.y + (side.horizontal ? inward * (distance + EdgeInputLayout.gap + size.height / 2) : 0)
        var base = CGRect(x: x - size.width / 2, y: y - size.height / 2,
                          width: size.width, height: size.height)
        // Secure Input expands along a horizontal edge. The resting icon,
        // not the centre of its hidden explanation, belongs on the axis.
        if side.horizontal, let iconWidth {
            base.origin.x += (anchor.opensRight ? 1 : -1) * max(0, size.width - iconWidth) / 2
        }
        if hasInput {
            blocked.append(input.ring)
            blocked.append(voiceFrame(in: area))
            if side.horizontal && (kind == .status || kind == .notification) {
                // Compact feedback and Notify can share the input ring's row.
                base.origin.y = input.ring.midY - size.height / 2
                // The Secure Input icon occupies the end facing the ring.
                // Its hidden explanation must extend away from that end.
                let right = kind == .status || iconWidth != nil ? anchor.opensRight : !anchor.opensRight
                base.origin.x = right ? input.ring.maxX + EdgeInputLayout.gap
                                      : input.ring.minX - EdgeInputLayout.gap - size.width
            }
        } else if side.horizontal {
            blocked.append(CGRect(x: area.minX, y: side == .top ? origin.y - distance : origin.y,
                                  width: area.width, height: distance))
        } else {
            let span = answerRing || answerClose || indicatorVoice ? EdgeInputLayout.diameter : 2 * EdgeFanLayout.triggerRadius
            blocked.append(CGRect(x: side == .left ? origin.x : origin.x - distance,
                                  y: origin.y - span / 2, width: distance, height: span))
        }
        if kind == .answer {
            let footprint = anchor.answerFootprint(base)
            var host = self
            host.occupied = []
            let placed = Self.freeFrame(near: footprint, in: bounds, avoiding: blocked)
                ?? Self.freeFrame(near: footprint, in: bounds, avoiding: host.obstacles(in: area))
                ?? Self.nearest(to: footprint, in: area, avoiding: host.obstacles(in: area),
                                ring: host.boundary(in: area))
            return base.offsetBy(dx: placed.minX - footprint.minX, dy: placed.minY - footprint.minY)
        }
        // Let a compact control use the rest of the edge if a full-width
        // gutter is the only thing keeping it from fitting.
        if let free = Self.freeFrame(near: base, in: bounds, avoiding: blocked, ring: boundary(in: area)) { return free }
        var visible = obstacles(in: area)
        if let notification { visible.append(notification) }
        return Self.nearest(to: base, in: area, avoiding: visible, ring: boundary(in: area))
    }

    /// If the normal gutters do not fit, try the painted rectangles themselves.
    /// A nil result is a signal to reflow a lower-priority surface, never a
    /// recommendation to place it on top of another control.
    static func freeFrame(near base: CGRect, in bounds: CGRect, avoiding blocked: [CGRect],
                          ring: CGRect? = nil) -> CGRect? {
        guard !base.isEmpty, base.width <= bounds.width, base.height <= bounds.height else { return nil }
        let visible = blocked.filter { !$0.isEmpty && bounds.intersects($0.insetBy(dx: -12, dy: -9)) }
        for padded in [true, false] {
            var obstacles = padded ? visible.map { $0.insetBy(dx: -12, dy: -9) } : visible
            if let ring { obstacles.append(ring) }
            if let free = candidate(near: base, in: bounds, obstacles: obstacles) { return free }
        }
        return nil
    }

    /// The nearest free rectangle touches a barrier or stays on the ideal
    /// axis. Test both on each axis, including combinations at corners.
    private static func candidate(near base: CGRect, in bounds: CGRect, obstacles: [CGRect]) -> CGRect? {
        let size = base.size
        if bounds.contains(base), !obstacles.contains(where: base.intersects) { return base }
        let xs = [base.minX] + obstacles.flatMap { [$0.minX - size.width, $0.maxX] }
        let ys = [base.minY] + obstacles.flatMap { [$0.maxY, $0.minY - size.height] }
        var best: CGRect?
        var leastTravel = CGFloat.infinity
        for px in xs {
            for py in ys {
                let rect = CGRect(x: max(bounds.minX, min(bounds.maxX - size.width, px)),
                                  y: max(bounds.minY, min(bounds.maxY - size.height, py)),
                                  width: size.width, height: size.height)
                let travel = hypot(rect.minX - base.minX, rect.minY - base.minY)
                if travel < leastTravel, !obstacles.contains(where: rect.intersects) {
                    best = rect
                    leastTravel = travel
                }
            }
        }
        return best
    }

    static func nearest(to base: CGRect, in bounds: CGRect, avoiding blocked: [CGRect],
                        ring: CGRect? = nil) -> CGRect {
        if let free = freeFrame(near: base, in: bounds, avoiding: blocked, ring: ring) { return free }
        // The host owns this space. The coordinator moves resizable windows
        // around its final footprint if none of the original gaps can hold it.
        return candidate(near: base, in: bounds, obstacles: ring.map { [$0] } ?? [])
            ?? CGRect(x: bounds.minX, y: bounds.minY, width: base.width, height: base.height)
    }
}
