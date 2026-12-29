import CoreGraphics

/// The passive voice readout, editable AppKit field and popup reservations
/// share the same ring and inner edge, in panel or screen coordinates (y up).
struct EdgeInputLayout: Equatable {
    static let diameter: CGFloat = 48
    static let margin: CGFloat = 8
    static let gap: CGFloat = 12
    static let height: CGFloat = 36
    static let limit: CGFloat = 360
    static let depth = margin + diameter + gap + height
    static let requiredWidth = margin * 2 + diameter + gap + limit
    static let textInset: CGFloat = 12

    let side: IslandPosition
    let ring: CGRect
    let maximumWidth: CGFloat
    private let bounds: CGRect

    init(side: IslandPosition, origin: CGPoint, bounds: CGRect) {
        self.side = side
        self.bounds = bounds
        let radius = Self.diameter / 2
        let center = Self.margin + radius
        let dx: CGFloat = side.horizontal ? 0 : (side == .right ? -center : center)
        let dy: CGFloat = side.horizontal ? (side == .top ? -center : center) : 0
        ring = CGRect(x: origin.x + dx - radius, y: origin.y + dy - radius,
                      width: Self.diameter, height: Self.diameter)
        let reserved = 2 * Self.margin + (side.horizontal ? 0 : Self.diameter + Self.gap)
        maximumWidth = max(0, min(Self.limit, bounds.width - reserved))
    }

    /// The caret stays put on the right edge even as the user types.
    var composer: CGRect { strip(width: 248) }

    func strip(width proposed: CGFloat) -> CGRect {
        let width = min(maximumWidth, max(0, ceil(proposed)))
        let x: CGFloat
        let y: CGFloat
        if side.horizontal {
            x = max(bounds.minX + Self.margin, min(bounds.minX + floor(ring.midX - bounds.minX - width / 2),
                                                    bounds.maxX - Self.margin - width))
            y = side == .top ? ring.minY - Self.gap - Self.height : ring.maxY + Self.gap
        } else {
            x = side == .right ? ring.minX - Self.gap - width : ring.maxX + Self.gap
            y = ring.midY - Self.height / 2
        }
        return CGRect(x: x, y: y, width: width, height: Self.height)
    }
}
