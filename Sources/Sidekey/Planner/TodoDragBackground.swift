import AppKit
import SwiftUI

/// The host already dispatches the whole pointer sequence, including the
/// part after detachment. Only supply geometry here, never a second gesture.
enum TodoDragPart {
    case header, button, message, viewport, contents, empty, row
}

private struct TodoDragAnchors: PreferenceKey {
    static let defaultValue: [(TodoDragPart, Anchor<CGRect>)] = []
    static func reduce(value: inout [(TodoDragPart, Anchor<CGRect>)], nextValue: () -> [(TodoDragPart, Anchor<CGRect>)]) {
        value += nextValue()
    }
}

extension View {
    func todoDragPart(_ part: TodoDragPart) -> some View {
        transformAnchorPreference(key: TodoDragAnchors.self, value: .bounds) { $0.append((part, $1)) }
    }

    func todoDragBackground(_ drag: TodoTitleDrag?) -> some View {
        backgroundPreferenceValue(TodoDragAnchors.self) { parts in
            if let drag {
                GeometryReader { proxy in
                    TodoDragBackground(drag: drag, parts: parts.map { ($0.0, proxy[$0.1]) })
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

private struct TodoDragBackground: NSViewRepresentable {
    let drag: TodoTitleDrag
    let parts: [(TodoDragPart, CGRect)]

    func makeNSView(context: Context) -> TodoDragSurface { TodoDragSurface(frame: .zero) }
    func updateNSView(_ view: TodoDragSurface, context: Context) {
        view.parts = parts
        drag.background = view
    }
}

final class TodoDragSurface: NSView {
    var parts: [(TodoDragPart, CGRect)] = []
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func accepts(_ location: CGPoint, in source: NSWindow) -> Bool {
        guard window === source, !isHiddenOrHasHiddenAncestor else { return false }
        let point = convert(location, from: nil)
        guard bounds.intersection(visibleRect).contains(point),
              let header = rect(.header), let list = rect(.viewport) else { return false }

        if point.y < header.maxY {
            let buttons = parts.compactMap { $0.0 == .button && $0.1.intersects(header) ? $0.1 : nil }
            return !buttons.isEmpty && !buttons.contains { $0.contains(point) }
        }
        // The middle band may contain the task or project field, a collapse
        // button, or an error with Retry. Only their stack spacing is free.
        if point.y < list.minY {
            if point.x < list.minX || point.x >= list.maxX { return true }
            if point.y < header.maxY + 8 || point.y >= list.minY - 8 { return true }
            if let message = rect(.message) {
                return point.y >= message.minY - 8 && point.y < message.minY
            }
            return false
        }
        guard list.contains(point) else { return true }
        guard let content = rect(.contents) else { return false }
        // Keep the entire scroller track, including its transparent margins.
        let track = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        if content.height > list.height && point.x >= list.maxX - track { return false }
        if rect(.empty) != nil || point.y >= content.maxY { return true }
        // Rows include inline editors. A project chooser has its own controls
        // and no rows, so never claim space inside that content.
        let rows = parts.compactMap { $0.0 == .row ? $0.1 : nil }
        return !rows.isEmpty && !rows.contains { $0.contains(point) }
    }

    private func rect(_ part: TodoDragPart) -> CGRect? {
        parts.first { $0.0 == part }?.1
    }
}
