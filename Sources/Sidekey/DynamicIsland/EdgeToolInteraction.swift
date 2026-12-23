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

struct EdgeToolDrag: Equatable {
    let source: HoverTool
    let start: CGPoint
    var cursor: CGPoint
    // Keep the grab point fixed when the list scrolls under the held card.
    let pickup: EdgeFanLayout
    var destination: HoverTool?

    var translation: CGSize {
        let dx = cursor.x - start.x
        let dy = cursor.y - start.y
        guard pickup.singleColumn else { return CGSize(width: dx, height: -dy) }
        let card = pickup.rect(.tool(source), open: true)
        let curve = pickup.columnShift(from: card.midY, by: dy)
        // Ease off the curve for a sideways drag and never slide the
        // picked-up card out from under the pointer.
        let weight = max(0, 1 - abs(dx) / EdgeInputLayout.diameter) * min(1, abs(dy) / 20)
        let extra = (curve - dx) * weight
        let low = min(0, start.x - card.maxX)
        let high = max(0, start.x - card.minX)
        return CGSize(width: dx + min(high, max(low, extra)), height: -dy)
    }

    mutating func move(to point: CGPoint, in layout: EdgeFanLayout) {
        cursor = point
        destination = nil
        guard layout.window.canMove(source) else { return }
        let target: HoverTool?
        if case .tool(let tool) = layout.target(at: point, open: true) {
            target = tool
        } else if layout.singleColumn, abs(point.x - start.x) <= EdgeFanLayout.buttonHeight / 2,
                  (0...layout.size.width).contains(point.x) {
            // The fan curves away from the screen edge. A straight vertical
            // drag can miss a narrower card. Match its row while dragging
            // only, keeping gaps and ordinary clicks transparent.
            target = layout.tools.first { tool in
                let row = layout.rect(.tool(tool), open: true)
                return abs(row.midY - point.y) < row.height / 2
            }
        } else {
            target = nil
        }
        if let target, source != target, layout.window.canMove(target) { destination = target }
    }
}
