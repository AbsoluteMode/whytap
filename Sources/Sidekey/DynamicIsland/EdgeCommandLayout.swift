import CoreGraphics

/// The host is larger than its contents. Only place what can actually be seen,
/// then move the host and all its event regions by the same amount.
struct EdgeCommandLayout {
    static let ringInset = EdgeInputLayout.diameter + EdgeInputLayout.gap
    static let outerInset: CGFloat = 10

    // When the reply extends past a short tool, bottom-anchored commands share
    // its baseline. The window, SwiftUI content and event rectangles all use
    // this inset.
    static func drawerInset(anchor: EdgeAnchor, bandHeight: CGFloat, answerHeight: CGFloat) -> CGFloat {
        guard anchor.alignsToBottom, bandHeight > 0, answerHeight > 0 else { return 0 }
        return max(0, IslandFrameLayout.agentWingGap + answerHeight - bandHeight)
    }

    // Previews share the transparent command host. Use its visible span
    // instead of the full display, since the host can extend under the Dock.
    static func previewRange(compact: CGRect, in area: CGRect) -> ClosedRange<CGFloat> {
        let start = max(0, compact.maxY - area.maxY + 10)
        let end = min(compact.height + IslandDropModeControl.hoverPanelHeight
                      + IslandFrameLayout.agentWingGap + IslandFrameLayout.agentAnswerZoneHeight,
                      compact.maxY - area.minY - 10)
        return start...max(start, end)
    }

    let compact: CGRect
    let drawer: CGRect
    let row: CGRect
    let answer: CGRect

    init(anchor: EdgeAnchor, in area: CGRect, compact: CGRect, presentation: EdgePresentation,
         bandHeight: CGFloat, wingWidth: CGFloat, answerSize: CGSize, occupied: [CGRect] = []) {
        let expanded = bandHeight > 0
        let inset = Self.drawerInset(anchor: anchor, bandHeight: bandHeight, answerHeight: answerSize.height)
        let band = IslandHoverPanelHitZone(compactFrame: compact.offsetBy(dx: 0, dy: -inset), bandHeight: bandHeight)
        let drawer = expanded ? band.drawerFrame : CGRect.null
        var row = presentation.showsRow ? presentation.row(in: compact) : CGRect.null
        if !row.isNull { row.size.width += wingWidth }
        let answer = answerSize == .zero ? CGRect.null : CGRect(
            x: compact.maxX - answerSize.width + (expanded ? anchor.answerOffset(compactWidth: compact.width) : 0),
            y: (presentation.rowOffset.height > 0 ? compact.maxY : compact.minY - IslandFrameLayout.agentWingGap)
                - answerSize.height,
            width: answerSize.width, height: answerSize.height)
        let footprint = row.isNull ? row : presentation.update?.footprint(in: row) ?? row
        let group = drawer.union(footprint).union(presentation.answerFootprint(answer, at: anchor))
        let primary = !drawer.isNull ? drawer : (!footprint.isNull ? footprint : answer)
        var offset: CGPoint
        if group.isNull {
            offset = .zero
        } else if presentation.update?.isIcon == true, presentation.displayedFan?.showsFullRing != true,
                  !row.isNull, drawer.isNull, answer.isNull, wingWidth == 0 {
            offset = Self.iconOffset(anchor: anchor, in: area, row: row, footprint: footprint, occupied: occupied)
        } else {
            let orb = anchor.orbCenter(in: area)
            let inset = presentation.boundaryInset
            var x = orb.x - primary.midX
            var y = orb.y - primary.midY
            // Align the brightness track with the ring, even when a notice
            // appears below it. The normal group clamp still protects corners.
            if !anchor.side.horizontal, !drawer.isNull, presentation.fan?.command == .brightness {
                y = orb.y - (drawer.maxY - BrightnessStripLayout.trackCenter)
            }
            switch anchor.side {
            case .left:   x = orb.x + inset - primary.minX
            case .right:  x = orb.x - inset - primary.maxX
            case .top:    y = area.maxY - inset - group.maxY
            case .bottom: y = area.minY + inset - group.minY
            }
            // Keep the entire group visible, including the answer beside tools.
            // A second screen may have a negative or fractional origin.
            if answer.isNull, anchor.side.horizontal, let tool = presentation.fan?.command,
               tool == .clipboard || tool == .tasks || tool == .calendar {
                let room = HistoryHoverPreviewPolicy.bubbleWidth + 8 + 10
                x = anchor.opensRight ? min(x, area.maxX - room - primary.maxX)
                                      : max(x, area.minX + room - primary.minX)
            }
            // Keep the full indicator footprint free when the group must
            // shift to fit. Use only the available room on a small screen.
            let area = Self.commandArea(in: area, anchor: anchor, presentation: presentation, group: group)
            let marginX = min(10, max(0, (area.width - group.width) / 2))
            let marginY = min(10, max(0, (area.height - group.height) / 2))
            offset = CGPoint(
                x: max(area.minX + marginX - group.minX, min(x.rounded(), area.maxX - marginX - group.maxX)),
                y: max(area.minY + marginY - group.minY, min(y.rounded(), area.maxY - marginY - group.maxY))
            )
            // A detached editor or caption window keeps its chosen position.
            // Move the entire group together, including its event regions.
            if !occupied.isEmpty {
                let proposed = group.offsetBy(dx: offset.x, dy: offset.y)
                let bounds = area.insetBy(dx: marginX, dy: marginY)
                let ring = presentation.fan == nil ? nil : anchor.inputLayout(in: area).ring
                let placed = EdgePopupLayout.nearest(to: proposed, in: bounds, avoiding: occupied, ring: ring)
                offset.x += placed.minX - proposed.minX
                offset.y += placed.minY - proposed.minY
            }
        }
        func place(_ rect: CGRect) -> CGRect {
            rect.isNull ? .null : rect.offsetBy(dx: offset.x, dy: offset.y)
        }
        self.compact = place(compact)
        self.drawer = place(drawer)
        self.row = place(row)
        self.answer = place(answer)
    }

    // Keep the download button and spinner in the same place. Reserve the
    // close button even when hidden, so hovering never moves the icon.
    private static func iconOffset(anchor: EdgeAnchor, in area: CGRect, row: CGRect,
                                   footprint: CGRect, occupied: [CGRect]) -> CGPoint {
        let orb = anchor.orbCenter(in: area)
        let side = anchor.side
        let inset = EdgeFanLayout.lightInset - EdgeFanLayout.lightWidth / 2
        let bounds = area.insetBy(dx: inset, dy: inset)
        let trigger = EdgeFanLayout.passiveInset
        let x: CGFloat
        let y: CGFloat
        if side.horizontal {
            x = orb.x - row.midX
            y = side == .top ? orb.y - trigger - row.maxY : orb.y + trigger - row.minY
        } else {
            // The icon follows the light along the edge, clear of its trigger.
            // Try the opposite end before moving away from the screen edge.
            let gap = max(trigger, EdgeFanLayout.lightLength / 2 + 6)
            x = side == .left ? bounds.minX - row.minX : bounds.maxX - row.maxX
            let above = orb.y + gap - row.minY
            let below = orb.y - gap - row.maxY
            let upper = footprint.offsetBy(dx: x, dy: above)
            let lower = footprint.offsetBy(dx: x, dy: below)
            let lowerIsFree = bounds.contains(lower) && !occupied.contains(where: lower.intersects)
            let flip = !bounds.contains(upper) || (occupied.contains(where: upper.intersects) && lowerIsFree)
            y = flip ? below : above
        }
        let proposed = footprint.offsetBy(dx: x, dy: y)
        // A detached translation or caption may displace the whole group.
        // Exclude the light's pointer target when choosing a free position.
        let target = CGRect(x: orb.x - trigger, y: orb.y - trigger, width: 2 * trigger, height: 2 * trigger)
        let placed = EdgePopupLayout.nearest(to: proposed, in: bounds, avoiding: occupied, ring: target)
        return CGPoint(x: placed.minX - footprint.minX, y: placed.minY - footprint.minY)
    }

    private static func commandArea(in area: CGRect, anchor: EdgeAnchor,
                                    presentation: EdgePresentation, group: CGRect) -> CGRect {
        guard presentation.indicator != nil else { return area }
        let room = anchor.side.horizontal ? area.height - group.height : area.width - group.width
        // Layout already adds the standard outer inset on each side.
        let reserved = min(presentation.boundaryInset - outerInset, max(0, room - 2 * outerInset))
        let edge: CGRectEdge
        switch anchor.side {
        case .left: edge = .minXEdge
        case .right: edge = .maxXEdge
        case .top: edge = .maxYEdge
        case .bottom: edge = .minYEdge
        }
        return area.divided(atDistance: reserved, from: edge).remainder
    }
}
