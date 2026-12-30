import Foundation

enum LumiLayout {
    static let hintHeight: CGFloat = 28
    static let hintGap: CGFloat = 8
    static var headerSpace: CGFloat { hintHeight + hintGap }

    /// AppKit coordinates include the hint above the conversation. The chat
    /// itself stays centered on the orb until it reaches the visible work area.
    static func frame(in area: CGRect, orb: CGRect, side: IslandPosition, avoiding obstacles: [CGRect]) -> CGRect {
        let margin: CGFloat = 10
        let bounds = area.insetBy(dx: margin, dy: margin)
        var space = bounds
        switch side {
        case .left: space.origin.x = orb.maxX + margin; space.size.width = bounds.maxX - space.minX
        case .right: space.size.width = orb.minX - margin - bounds.minX
        case .top: space.size.height = orb.minY - margin - bounds.minY
        case .bottom: space.origin.y = orb.maxY + margin; space.size.height = bounds.maxY - space.minY
        }
        let w = max(1, min(space.width, 396))
        let h = max(1, min(space.height, 392 + headerSpace))
        func clamped(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            CGRect(x: min(space.maxX - w, max(space.minX, x.rounded())),
                   y: min(space.maxY - h, max(space.minY, y.rounded())), width: w, height: h)
        }
        let preferred = clamped(orb.midX - w / 2, orb.midY - (h - headerSpace) / 2)
        var choices = [preferred]
        for r in obstacles {
            choices.append(clamped(r.maxX + margin, preferred.minY))
            choices.append(clamped(r.minX - margin - w, preferred.minY))
            choices.append(clamped(preferred.minX, r.maxY + margin))
            choices.append(clamped(preferred.minX, r.minY - margin - h))
        }
        func cost(_ rect: CGRect) -> CGFloat {
            let distance = abs(rect.minX - preferred.minX) + abs(rect.minY - preferred.minY)
            return obstacles.reduce(distance) { value, obstacle in
                let overlap = rect.intersection(obstacle)
                return overlap.isNull ? value : value + overlap.width * overlap.height * 10
            }
        }
        return choices.min { cost($0) < cost($1) } ?? preferred
    }
}
