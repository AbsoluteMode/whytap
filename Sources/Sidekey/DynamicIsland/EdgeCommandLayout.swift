import CoreGraphics

/// The host is larger than its contents. Only place what can actually be seen,
/// then move the host and all its event regions by the same amount.
struct EdgeCommandLayout {
    static let ringInset: CGFloat = 56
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
            y: compact.minY - IslandFrameLayout.agentWingGap - answerSize.height,
            width: answerSize.width, height: answerSize.height)
        let close = !row.isNull ? presentation.update?.close(in: row) ?? .null : .null
        let group = drawer.union(row).union(answer).union(close)
        let primary = !drawer.isNull ? drawer : (!row.isNull ? row : answer)
        var offset: CGPoint
        if group.isNull {
            offset = .zero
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

    private static func commandArea(in area: CGRect, anchor: EdgeAnchor,
                                    presentation: EdgePresentation, group: CGRect) -> CGRect {
        guard presentation.indicator != nil else { return area }
        if anchor.freePosition != nil {
            let x = anchor.orbCenter(in: area).x
            let gap = presentation.boundaryInset - outerInset
            if anchor.opensRight, area.maxX - x - gap >= group.width {
                return area.divided(atDistance: x - area.minX + gap, from: .minXEdge).remainder
            }
            if !anchor.opensRight, x - area.minX - gap >= group.width {
                return area.divided(atDistance: area.maxX - x + gap, from: .maxXEdge).remainder
            }
            return area
        }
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
