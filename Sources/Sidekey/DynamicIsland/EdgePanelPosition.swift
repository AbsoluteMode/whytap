import CoreGraphics

/// Normalized placement on the selected display, measured from the bottom left.
/// The light stays put when its menu switches sides.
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

    var anchor: EdgeAnchor {
        EdgeAnchor(side: x < 0.5 ? .left : .right, fraction: y, freePosition: self)
    }

    // The host window grows inward. When the menu mirrors, move its boundary
    // to the other side of the light so the visible centre stays continuous.
    func boundary(in area: CGRect) -> CGPoint {
        let inset = EdgeFanLayout.lightInset
        let horizontal = (x * max(0, area.width - 2 * inset)).rounded()
        let vertical = (y * max(0, area.height - EdgeInputLayout.diameter)).rounded()
        return CGPoint(x: area.minX + horizontal + (x < 0.5 ? 0 : 2 * inset),
                       y: area.minY + EdgeInputLayout.diameter / 2 + vertical)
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

    static func dropped(at center: CGPoint, in area: CGRect,
                        inset: CGFloat = EdgeFanLayout.lightInset) -> EdgeAnchor {
        // Keep all four docking edges. The resting strip, an open command
        // and the voice ring have different distances from their boundary.
        if !area.insetBy(dx: max(12, inset), dy: max(12, inset)).contains(center) {
            return .nearest(to: center, in: area)
        }
        let light = EdgeFanLayout.lightInset
        let shift = center.x < area.midX ? light - inset : inset - light
        return Self(x: (center.x + shift - area.minX - light) / max(1, area.width - 2 * light),
                    y: (center.y - area.minY - EdgeInputLayout.diameter / 2)
                        / max(1, area.height - EdgeInputLayout.diameter)).anchor
    }
}
