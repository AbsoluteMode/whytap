import AppKit

enum EdgeToolAction: Equatable {
    case hotkey(HoverTool)
    case remove(HoverTool)

    @MainActor
    static func menu(for tool: HoverTool, removable: Bool, perform: @escaping (Self) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let shortcut = IslandHoverToolMenuItem(title: "Set Hotkey", enabled: !tool.isComingSoon) {
            perform(.hotkey(tool))
        }
        shortcut.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
        menu.addItem(shortcut)
        if removable {
            let remove = IslandHoverToolMenuItem(title: "Remove from Edge") { perform(.remove(tool)) }
            remove.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: nil)
            menu.addItem(remove)
        }
        return menu
    }
}

// WHY: docs/decisions/2026-12-23-edge-commands.md
extension EdgeFanWindow {
    /// Drag only the saved, movable entries. A temporary Stop has no saved
    /// position and an existing Record keeps its original index during a meeting.
    func moving(_ source: HoverTool, to target: HoverTool) -> [HoverTool]? {
        let indices = selection.indices.filter { canMove(selection[$0]) }
        var tools = indices.map { selection[$0] }
        guard source != target, let from = tools.firstIndex(of: source),
              let to = tools.firstIndex(of: target) else { return nil }
        tools.remove(at: from)
        tools.insert(source, at: to)
        var result = selection
        for (index, tool) in zip(indices, tools) { result[index] = tool }
        return result
    }
}

struct EdgeToolDrag: Equatable {
    let source: HoverTool
    let start: CGPoint
    var cursor: CGPoint
    // Keep the grab point fixed when the list scrolls under the held card.
    let pickup: EdgeFanLayout
    var destination: HoverTool?

    struct ScrollEdge: Equatable {
        let step: Int
        let entryX: CGFloat
        let interval: Duration
    }
    private(set) var edge: ScrollEdge?

    /// The side of a vertical fan facing the display edge is still part of
    /// the drag lane, even where an individual title curves away from it.
    /// The actual ring, search and add controls retain their own hit tests.
    private func followsColumn(in layout: EdgeFanLayout) -> Bool {
        guard layout.singleColumn else { return false }
        let inward = layout.anchor.side == .right ? start.x - cursor.x : cursor.x - start.x
        return inward <= EdgeFanLayout.buttonHeight / 2
    }

    /// After pickup the pointer can pass Search or Add while the card
    /// stays on the end row. Scrolling follows the whole column, so a
    /// shorter title sliding beneath a stationary pointer cannot stop it.
    /// Release on a control or outside the window still cancels.
    private mutating func trackEdge(in layout: EdgeFanLayout, hit: EdgeFanTarget?, preview: Bool) -> Bool {
        let previous = edge
        edge = nil
        guard !layout.anchor.side.horizontal, layout.window.maxOffset > 0 else { return false }
        for step in [-1, 1] {
            guard let tool = step < 0 ? layout.tools.first : layout.tools.last,
                  layout.window.canMove(tool) else { continue }
            let slot = layout.rect(.tool(tool), open: true)
            let depth = CGFloat(step) * (slot.midY - cursor.y)
            let half = slot.height / 2
            guard depth >= -half else { continue }
            let grip = previous?.step == step ? previous?.entryX : nil
            if layout.singleColumn {
                guard (layout.menuBounds.minX...layout.menuBounds.maxX).contains(cursor.x) else { continue }
                // A quick release past the end row cancels. After scrolling,
                // accept a drop on the previewed slot up to the panel boundary.
                if !preview {
                    guard hit == nil || hit == .tool(tool),
                          depth <= slot.height || layout.window.offset != pickup.window.offset else { continue }
                }
            } else {
                // On a small display columns can share a row with controls.
                guard depth <= half + 4, hit == nil || hit == .tool(tool),
                      (slot.minX...slot.maxX).contains(cursor.x)
                        || grip.map({ abs(cursor.x - $0) <= half }) == true else { continue }
            }
            let fraction = min(1, (depth + half) / slot.height)
            // Let the previous row finish its 230 ms entrance even at full speed.
            edge = ScrollEdge(step: step, entryX: grip ?? cursor.x,
                              interval: .milliseconds(450 - 210 * fraction))
            if tool != source { destination = tool }
            return true
        }
        return false
    }

    /// Constrain the picture, never the drop point. Releasing outside the
    /// command strip must still cancel the move.
    func frame(in layout: EdgeFanLayout, magnified: Bool) -> CGRect {
        let card = pickup.rect(.tool(source), open: true, magnified: magnified)
        var dx = cursor.x - start.x
        var dy = cursor.y - start.y
        var band = CGRect.null
        for tool in layout.tools where layout.window.canMove(tool) {
            band = band.union(layout.rect(.tool(tool), open: true))
        }
        let half = EdgeFanLayout.buttonHeight / 2
        if !band.isNull {
            dy = min(band.maxY - half - card.midY, max(band.minY + half - card.midY, dy))
        }
        if layout.singleColumn {
            let curve = pickup.columnShift(from: card.midY, by: dy)
            let weight = max(0, 1 - abs(dx) / EdgeInputLayout.diameter) * min(1, abs(dy) / 20)
            let extra = (curve - dx) * weight
            dx += min(max(0, start.x - card.minX), max(min(0, start.x - card.maxX), extra))
        }
        // Leave room for the lifted card's 3.5% emphasis.
        let inset = max(4, ceil(card.width * 0.035 / 2) + 1)
        dx = min(layout.size.width - inset - card.maxX, max(inset - card.minX, dx))
        var frame = card.offsetBy(dx: dx, dy: dy)
        if !layout.singleColumn {
            // Search and Add can share a row with tools on a small display.
            for target in [EdgeFanTarget.search, .add] {
                let obstacle = layout.rect(target, open: true).insetBy(dx: -inset, dy: -2)
                guard frame.intersects(obstacle) else { continue }
                let goLeft = obstacle.midX > layout.size.width / 2
                frame.origin.x = goLeft ? obstacle.minX - frame.width : obstacle.maxX
            }
        }
        return frame
    }

    mutating func move(to point: CGPoint, in layout: EdgeFanLayout, preview: Bool = false) {
        cursor = point
        destination = nil
        // Tolerate a fast vertical drag overshooting the window by one
        // card height. Further travel or a sideways exit stops scrolling.
        let overshoot = preview && layout.singleColumn ? EdgeFanLayout.buttonHeight : 0
        guard layout.window.canMove(source), (0...layout.size.width).contains(point.x),
              (-overshoot ... layout.size.height + overshoot).contains(point.y) else {
            edge = nil
            return
        }
        let hit = layout.target(at: point, open: true)
        if trackEdge(in: layout, hit: hit, preview: preview) { return }
        // Crossing the ring on a diagonal should not send every neighbour
        // back to its starting point. Releasing on it still cancels.
        if let hit, !(preview && layout.singleColumn && hit == .orb) {
            if case .tool(let tool) = hit, source != tool, layout.window.canMove(tool) { destination = tool }
            return
        }
        // The arc puts shorter commands away from a straight vertical drag.
        let straight = followsColumn(in: layout)
        if straight, let row = layout.tools.first(where: { tool in
            let rect = layout.rect(.tool(tool), open: true)
            return (rect.minY...rect.maxY).contains(point.y)
        }) {
            if row != source, layout.window.canMove(row) { destination = row }
            return
        }
        // A release between two neighbours should leave the held card in
        // that gap. A downward move displaces the upper neighbour and an
        // upward one displaces the lower. Use the saved order across pages.
        for (first, second) in zip(layout.tools, layout.tools.dropFirst()) {
            let a = layout.rect(.tool(first), open: true)
            let b = layout.rect(.tool(second), open: true)
            let between = layout.anchor.side.horizontal
                ? point.x > min(a.maxX, b.maxX) && point.x < max(a.minX, b.minX)
                : point.y > b.maxY && point.y < a.minY
            guard between, straight || a.union(b).contains(point),
                  let origin = layout.window.selection.firstIndex(of: source),
                  let next = layout.window.selection.firstIndex(of: second) else { continue }
            let slot = origin < next ? first : second
            if slot != source, layout.window.canMove(slot) { destination = slot }
            return
        }
    }
}
