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
    var destination: HoverTool?

    var translation: CGSize {
        CGSize(width: cursor.x - start.x, height: start.y - cursor.y)
    }

    mutating func move(to point: CGPoint, in layout: EdgeFanLayout) {
        cursor = point
        guard case .tool(let candidate) = layout.target(at: point, open: true),
              source != candidate, layout.window.canMove(candidate) else {
            destination = nil
            return
        }
        destination = candidate
    }
}
