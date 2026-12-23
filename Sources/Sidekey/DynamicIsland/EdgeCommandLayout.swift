import CoreGraphics

/// The host is larger than its contents. Only place what can actually be seen,
/// then move the host and all its event regions by the same amount.
struct EdgeCommandLayout {
    static let ringInset: CGFloat = 56
    static let outerInset: CGFloat = 10

    /// Show every unpinned action when it fits. On a short display keep the last
    /// complete row above the Dock, including when a music strip joins the panel.
    static func moreRows(pinned: Int, music: Bool, visibleHeight: CGFloat) -> Int {
        let grid = IslandDropModeControl.controlsHoverPanelHeight(toolCount: pinned, edge: true)
            - IslandDropModeControl.detachedPanelGap
        let strip = music ? IslandDropModeControl.musicStripHeight + IslandDropModeControl.musicStripBottomGap : 0
        let list = visibleHeight - ringInset - outerInset - grid - strip
        let available = list - IslandHoverMoreToolsLayout.dividerHeight - 2 * IslandHoverMoreToolsLayout.verticalInset
        let spacing = IslandHoverMoreToolsLayout.rowSpacing
        return max(1, Int((available + spacing) / (IslandHoverMoreToolsLayout.rowHeight + spacing)))
    }

    // When the reply extends past a short tool, bottom-anchored commands share
    // its baseline. The window, SwiftUI content and event rectangles all use
    // this inset, including the music strip.
    static func drawerInset(anchor: EdgeAnchor?, bandHeight: CGFloat, answerHeight: CGFloat) -> CGFloat {
        guard let anchor, anchor.searchAtBottom, bandHeight > 0, answerHeight > 0 else { return 0 }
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
         bandHeight: CGFloat, wingWidth: CGFloat, answerSize: CGSize, music: Bool) {
        let expanded = bandHeight > 0
        let inset = Self.drawerInset(anchor: anchor, bandHeight: bandHeight, answerHeight: answerSize.height)
        let band = IslandHoverPanelHitZone(compactFrame: compact.offsetBy(dx: 0, dy: -inset), bandHeight: bandHeight,
                                           musicStripActive: music)
        var drawer = expanded ? band.drawerFrame : CGRect.null
        if expanded && music {
            drawer = drawer.union(CGRect(x: compact.minX, y: band.compactFrame.minY - IslandDropModeControl.musicStripTopGap
                - IslandDropModeControl.musicStripHeight, width: compact.width, height: IslandDropModeControl.musicStripHeight))
        }
        var row = presentation.showsRow ? presentation.row(in: compact) : CGRect.null
        if !row.isNull { row.size.width += wingWidth }
        let answer = answerSize == .zero ? CGRect.null : CGRect(
            x: compact.maxX - answerSize.width + (expanded ? anchor.answerOffset(compactWidth: compact.width) : 0),
            y: compact.minY - IslandFrameLayout.agentWingGap - answerSize.height,
            width: answerSize.width, height: answerSize.height)
        let group = drawer.union(row).union(answer)
        let primary = !drawer.isNull ? drawer : (!row.isNull ? row : answer)
        let offset: CGPoint
        if group.isNull {
            offset = .zero
        } else {
            let orb = anchor.orbCenter(in: area)
            let inset = presentation.fan != nil ? Self.ringInset : Self.outerInset
            var x = orb.x - primary.midX
            var y = orb.y - primary.midY
            // Keep the search field still from the pinned grid through a single
            // result or an empty list. Reserve the longest normal grid only in
            // this calculation, never in the clickable surface.
            if !anchor.side.horizontal, expanded, let fan = presentation.fan, fan.drawerOpen, fan.command == nil {
                let grid = IslandDropModeControl.controlsHoverPanelHeight(
                    toolCount: HoverLayoutStore.columns * IslandHoverControlsLayout.maxVisibleRows, edge: true
                ) - IslandDropModeControl.detachedPanelGap
                let strip = music ? IslandDropModeControl.musicStripHeight + IslandDropModeControl.musicStripBottomGap : 0
                let lower = anchor.searchAtBottom
                let room = lower ? area.maxY - orb.y : orb.y - area.minY
                // Filtering hides More's rows without moving the field away
                // from the cursor. Reserve only the height of the open catalog.
                let reach = max(72, max(grid + strip, presentation.fullToolsHeight) + Self.outerInset - room)
                y = lower ? orb.y - reach - primary.minY : orb.y + reach - primary.maxY
            }
            switch anchor.side {
            case .left:   x = area.minX + inset - primary.minX
            case .right:  x = area.maxX - inset - primary.maxX
            case .top:    y = area.maxY - inset - group.maxY
            case .bottom: y = area.minY + inset - group.minY
            case .notch: break
            }
            // Keep the entire group visible, including the answer beside tools.
            // A second screen may have a negative or fractional origin.
            if answer.isNull, anchor.side.horizontal, let tool = presentation.fan?.command,
               tool == .clipboard || tool == .tasks || tool == .calendar {
                let room = HistoryHoverPreviewPolicy.bubbleWidth + 8 + 10
                x = anchor.opensRight ? min(x, area.maxX - room - primary.maxX)
                                      : max(x, area.minX + room - primary.minX)
            }
            let marginX = min(10, max(0, (area.width - group.width) / 2))
            let marginY = min(10, max(0, (area.height - group.height) / 2))
            offset = CGPoint(
                x: max(area.minX + marginX - group.minX, min(x.rounded(), area.maxX - marginX - group.maxX)),
                y: max(area.minY + marginY - group.minY, min(y.rounded(), area.maxY - marginY - group.maxY))
            )
        }
        func place(_ rect: CGRect) -> CGRect {
            rect.isNull ? .null : rect.offsetBy(dx: offset.x, dy: offset.y)
        }
        self.compact = place(compact)
        self.drawer = place(drawer)
        self.row = place(row)
        self.answer = place(answer)
    }
}
