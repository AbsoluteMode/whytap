import CoreGraphics

// WHY: .project-docs/decisions/2026-12-28-settings-overview.md
extension EdgeAnchor {
    /// Previous builds saved the centre of the small light as a fraction of
    /// its travel. Resolve it once in screen points, including the old insets.
    static func legacyPlacement(x: CGFloat, y: CGFloat, in area: CGRect) -> Self {
        let travel = area.insetBy(dx: EdgeFanLayout.lightInset, dy: EdgeInputLayout.diameter / 2)
        let point = CGPoint(x: travel.minX + x * travel.width, y: travel.minY + y * travel.height)
        return .nearest(to: point, in: area)
    }

    /// Preview coordinates are normalized and measured from the bottom left.
    var previewPosition: CGPoint {
        switch side {
        case .left:   CGPoint(x: 0, y: fraction)
        case .right:  CGPoint(x: 1, y: fraction)
        case .bottom: CGPoint(x: fraction, y: 0)
        case .top:    CGPoint(x: fraction, y: 1)
        }
    }

    /// Measure from the original press in the fixed preview coordinate space.
    /// Both handles move the same panel. SwiftUI reports positive y downward.
    func draggedInPreview(by translation: CGSize, travel: CGSize) -> Self {
        guard travel.width > 0, travel.height > 0 else { return self }
        let point = CGPoint(x: previewPosition.x * travel.width + translation.width,
                            y: previewPosition.y * travel.height - translation.height)
        return .nearest(to: point, in: CGRect(origin: .zero, size: travel), preferring: side)
    }

    func nudged(toward direction: IslandPosition, step: CGFloat) -> Self {
        if direction.horizontal == side.horizontal {
            return Self(side: direction, fraction: fraction)
        }
        let increasing = direction == .right || direction == .top
        if fraction == (increasing ? 1 : 0) {
            // At a corner, keep moving on the adjoining side.
            return Self(side: direction, fraction: side == .right || side == .top ? 1 : 0)
        }
        return Self(side: side, fraction: min(1, max(0, fraction + (increasing ? step : -step))))
    }
}
