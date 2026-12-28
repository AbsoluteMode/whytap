import CoreGraphics

/// The command cluster moves, not the invisible margins of its hosting
/// panel. Screen coordinates are bottom-up, including on secondary displays.
// WHY: .project-docs/decisions/2026-12-28-settings-overview.md
struct EdgePanelPosition: Equatable {
    let x: CGFloat
    let y: CGFloat

    init(x: CGFloat, y: CGFloat) {
        self.x = x.isFinite ? min(1, max(0, x)) : 1
        self.y = y.isFinite ? min(1, max(0, y)) : 0.5
    }

    init(_ anchor: EdgeAnchor) {
        if let position = anchor.freePosition {
            self = position
            return
        }
        switch anchor.side {
        case .left: self.init(x: 0, y: anchor.fraction)
        case .right: self.init(x: 1, y: anchor.fraction)
        case .bottom: self.init(x: anchor.fraction, y: 0)
        case .top: self.init(x: anchor.fraction, y: 1)
        }
    }

    // Reserve a column for five tools plus search and add. Keep this stable
    // when a query filters the panel or an unpinned tool is added.
    // The mirrored search column occupies 68pt plus the magnified field
    // and its 10pt margin. Place the far grip 7pt from the opposite side.
    static let gripInset: CGFloat = 7
    static let footprint = CGSize(width: 68 + ceil(EdgeFanLayout.searchWidth * EdgeFanLayout.magnification)
                                  + 10 + gripInset, height: 300)

    var anchor: EdgeAnchor {
        EdgeAnchor(side: x < 0.5 ? .left : .right, fraction: y, freePosition: self)
    }

    static func travel(in area: CGRect) -> CGSize {
        // Even at the centre of a small display, leave enough space on the
        // inward side for the composer and its ring.
        let width = min(area.width, max(footprint.width, 2 * EdgeInputLayout.requiredWidth - area.width))
        return CGSize(width: max(0, area.width - width), height: max(0, area.height - footprint.height))
    }

    func boundary(in area: CGRect) -> CGPoint {
        let travel = Self.travel(in: area)
        let start = area.minX + (x * travel.width).rounded()
        let top = area.minY + (area.height - travel.height) / 2 + (y * travel.height).rounded()
        return CGPoint(x: x < 0.5 ? start : start + area.width - travel.width, y: top)
    }

    func offset(dx: CGFloat, dy: CGFloat) -> Self {
        Self(x: x + dx, y: y + dy)
    }

    /// Apply deltas from the original grab point. Either grip can be used
    /// without an initial jump, including after moving beyond the display.
    func moved(by delta: CGSize, travel: CGSize) -> Self {
        offset(dx: travel.width > 0 ? delta.width / travel.width : 0,
               dy: travel.height > 0 ? delta.height / travel.height : 0)
    }

    static func dropped(at cursor: CGPoint, in area: CGRect) -> EdgeAnchor {
        // Preserve the old light's four edge locations when deliberately
        // dragged to a boundary. The two panel grips always move freely.
        if !area.insetBy(dx: 12, dy: 12).contains(cursor) {
            return .nearest(to: cursor, in: area)
        }
        let travel = Self.travel(in: area)
        return Self(x: 0.5, y: 0.5).moved(by: CGSize(width: cursor.x - area.midX, height: cursor.y - area.midY),
                                          travel: travel).anchor
    }
}

struct EdgeGripDrag {
    let start: CGPoint
    let origin: EdgePanelPosition
    let travel: CGSize

    init(start: CGPoint, anchor: EdgeAnchor, area: CGRect, handle: Int = 0) {
        self.start = start
        let travel = EdgePanelPosition.travel(in: area)
        self.travel = travel
        if let free = anchor.freePosition {
            self.origin = free
        } else if anchor.side.horizontal {
            // Old top/bottom rows become columns on the first move.
            // Keep the grabbed end under the cursor through this transition.
            let offset = handle == 0 ? EdgePanelPosition.gripInset
                : area.width - travel.width - EdgePanelPosition.gripInset
            let x = (start.x - area.minX - offset) / max(1, travel.width)
            self.origin = EdgePanelPosition(x: x, y: anchor.side == .bottom ? 0 : 1)
        } else {
            // The legacy fraction counted the full screen height. A free
            // position measures only the space the expanded panel can travel.
            let y = 0.5 + (anchor.orbCenter(in: area).y - area.midY) / max(1, travel.height)
            self.origin = EdgePanelPosition(x: anchor.side == .left ? 0 : 1, y: y)
        }
    }

    func placement(at point: CGPoint) -> EdgeAnchor {
        origin.moved(by: CGSize(width: point.x - start.x, height: point.y - start.y), travel: travel).anchor
    }
}

extension EdgeFanLayout {
    /// Thin handles at both sides, outside all command hit targets. The
    /// expanded ring owns its centre, so keep grips clear of that band.
    func makeGripRects() -> [CGRect] {
        let ring = rect(.orb, open: true)
        let bounds = CGRect(origin: .zero, size: size)
        let corners = buttons.map { rect($0, open: true, magnified: true) }
        let y: CGFloat
        let left: CGFloat
        let right: CGFloat
        if anchor.side.horizontal {
            // The ring can sit flush in a corner and the search field
            // takes a separate band. Place handles beside the actual row.
            let row = buttons.filter { $0 != .search }.map { rect($0, open: true, magnified: true) }
            let cells = row.isEmpty ? corners : row
            let hull = cells.reduce(CGRect.null) { $0.union($1) }
            y = hull.midY
            left = max(6, hull.minX - 7)
            right = min(size.width - 6, hull.maxX + 7)
        } else {
            y = ring.midY > size.height - 76 ? ring.midY - 52 : ring.midY + 52
            let inset = EdgePanelPosition.gripInset
            let depth = min(size.width - inset, max(EdgePanelPosition.footprint.width - inset, menuBounds.width))
            left = anchor.side == .left ? inset : size.width - depth
            right = anchor.side == .left ? depth : size.width - inset
        }
        return [left, right].compactMap { x in
            let candidates: [CGFloat] = [y, menuBounds.midY, ring.midY - 52, ring.midY + 52,
                                         menuBounds.maxY - 21, menuBounds.minY + 21,
                                         21, size.height - 21]
            for center in candidates {
                let r = CGRect(x: (x - 6).rounded(), y: (center - 20).rounded(), width: 12, height: 40)
                guard bounds.contains(r), !r.intersects(ring), !corners.contains(where: r.intersects) else { continue }
                return r
            }
            return nil
        }
    }
}
