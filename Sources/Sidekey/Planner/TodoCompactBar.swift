import AppKit
import SwiftUI

// WHY: .project-docs/decisions/2026-12-24-compact-tasks.md
/// Status is free text. Read only a complete leading label, never guess from
/// the instructions that follow it or treat an unlabelled task as running.
enum TodoCompactStatus: CaseIterable, Hashable {
    case action, review, work

    static func label(_ text: String?) -> String {
        displayLabel(text)
            .lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    static func displayLabel(_ text: String?) -> String {
        (text ?? "").prefix { !"·•:;,.|/—–-\n".contains($0) }
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func classify(_ text: String?) -> Self? {
        switch label(text) {
        case "нужен выбор", "нужно решение", "нужен ответ", "нужны вы", "нужно действие",
             "нужно действие пользователя", "ожидает действия пользователя", "ждет меня",
             "needs_you", "needs you", "action required": return .action
        case "на приемке", "к приемке", "готова к приемке", "готово к приемке",
             "нужно проверить", "ready_to_check", "ready for review", "in review": return .review
        case "в работе", "на доработке", "в разработке", "working", "in progress": return .work
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .action: "Needs your action"
        case .review: "Ready for review"
        case .work: "In progress"
        }
    }

    var color: NSColor {
        switch self {
        case .action: NSColor(srgbRed: 1, green: 0.75, blue: 0.41, alpha: 1)
        case .review: NSColor(srgbRed: 0.52, green: 0.9, blue: 0.74, alpha: 1)
        case .work: NSColor(srgbRed: 0.55, green: 0.79, blue: 1, alpha: 1)
        }
    }
}

/// A projection of the active project, in the same units as the closed list.
/// A collapsed parent represents its whole tree, even when it was open.
struct TodoCompactSnapshot {
    struct Entry: Equatable {
        let title: String
        let status: String?
        let group: TodoCompactStatus?
    }

    var entries: [UUID: Entry] = [:]
    var counts: [TodoCompactStatus: Int] = [:]

    init(rows: [TodoHoverRowModel]) {
        for row in rows where row.depth == 0 && !row.task.completed {
            let group = TodoCompactStatus.classify(row.task.status)
            entries[row.id] = Entry(title: row.task.title, status: row.task.status, group: group)
            if let group { counts[group, default: 0] += 1 }
        }
    }
}

struct TodoCollapseControl: NSViewRepresentable {
    let controller: TodoFloatingController

    func makeNSView(context: Context) -> TodoCompactButton {
        TodoCompactButton(action: .collapse, label: "", frame: .zero) { [weak controller] in
            controller?.collapse()
        }
    }

    func updateNSView(_ view: TodoCompactButton, context: Context) {}
}

/// Each segment owns its entire hit area, including focus and highlight.
/// The chevron is always present, including when no task has a known status.
@MainActor
final class TodoCompactButton: NSButton {
    enum Action: Equatable {
        case collapse
        case expand(TodoCompactStatus?)
    }

    let command: Action
    var group: TodoCompactStatus? {
        if case .expand(let group) = command { return group }
        return nil
    }

    private let label: String
    private let marked: Bool
    private let showDivider: Bool
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    private let choose: () -> Void

    init(action: Action, label: String, frame: CGRect, marked: Bool = false, divider: Bool = false,
         choose: @escaping () -> Void) {
        command = action
        self.label = label
        self.marked = marked
        self.showDivider = divider
        self.choose = choose
        super.init(frame: frame)
        isBordered = false
        focusRingType = .none
        title = ""
        target = self
        self.action = #selector(activate)
        if command == .collapse {
            toolTip = "Collapse Tasks"
            setAccessibilityLabel("Collapse Tasks")
            setAccessibilityIdentifier("tasks.collapse")
            return
        }
        let description = group.map { "\($0.title): \(label). Show first in Tasks" } ?? "Show all Tasks in their usual order"
        toolTip = description
        setAccessibilityLabel(marked ? "Updated. " + description : description)
        setAccessibilityIdentifier("tasks.compact." + (group.map { String(describing: $0) } ?? "all"))
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

    @objc private func activate() { choose() }

    override func keyDown(with event: NSEvent) {
        if [36, 76, 49].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            if isEnabled, !event.isARepeat { performClick(nil) }
        } else {
            super.keyDown(with: event)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        if command == .collapse {
            NSColor.white.withAlphaComponent(isHighlighted ? 0.26 : hovered ? 0.16 : 0.07).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        } else if isEnabled && (hovered || isHighlighted) {
            NSColor.white.withAlphaComponent(isHighlighted ? 0.29 : 0.14).setFill()
            bounds.fill()
        }
        let mid = bounds.midY
        if showDivider {
            NSColor.white.withAlphaComponent(0.20).setFill()
            NSRect(x: 0, y: mid - 7, width: 1, height: 14).fill()
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: group == nil ? 12 : 15, weight: .semibold)
        let string = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor.white])
        let size = string.size()
        let iconWidth: CGFloat = group == nil ? 12 : 18
        let gap: CGFloat = label.isEmpty ? 0 : 4
        let left = (bounds.width - size.width - iconWidth - gap) / 2
        let iconX = group == nil ? left + size.width + gap : left
        let iconRect = CGRect(x: iconX, y: mid - iconWidth / 2, width: iconWidth, height: iconWidth)
        if group == .action {
            Self.drawRequest(at: CGPoint(x: iconRect.midX, y: mid))
        } else if group == .work {
            Self.drawActivity(at: CGPoint(x: iconRect.midX, y: mid))
        } else {
            let symbol = command == .collapse ? "minus" : group == .review ? "checkmark" : "chevron.down"
            let tint = group?.color ?? .white.withAlphaComponent(0.82)
            let config = NSImage.SymbolConfiguration(pointSize: iconWidth, weight: group == .review ? .bold : .semibold)
                .applying(.init(paletteColors: [tint]))
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let ratio = min(iconRect.width / image.size.width, iconRect.height / image.size.height)
                let w = image.size.width * ratio, h = image.size.height * ratio
                image.draw(in: CGRect(x: iconRect.midX - w / 2, y: mid - h / 2, width: w, height: h))
            }
        }
        string.draw(at: CGPoint(x: group == nil ? left : iconRect.maxX + gap, y: mid - size.height / 2))
        if marked {
            NSColor.white.setFill()
            NSBezierPath(ovalIn: CGRect(x: bounds.midX - 2, y: 1.5, width: 4, height: 4)).fill()
        }
        if window?.firstResponder === self {
            NSColor.white.withAlphaComponent(0.94).setStroke()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 10, yRadius: 10)
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }

    static func drawRequest(at center: CGPoint) {
        drawSymbol("exclamationmark.bubble", at: center, width: 18, extent: 19, tint: symbolColor)
    }

    static func drawReview(at center: CGPoint) {
        drawSymbol("checkmark", at: center, width: 18, tint: symbolColor)
    }

    static func drawActivity(at center: CGPoint) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let radius: CGFloat = 6.85
        context.saveGState()
        context.setLineCap(.round)
        context.setLineWidth(2)
        context.setStrokeColor(symbolColor.withAlphaComponent(0.24).cgColor)
        context.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                                         width: 2 * radius, height: 2 * radius))
        context.setStrokeColor(symbolColor.cgColor)
        context.addArc(center: center, radius: radius, startAngle: -.pi / 2, endAngle: .pi * 0.88, clockwise: false)
        context.strokePath()
        context.restoreGState()
    }

    private static let symbolColor = NSColor(white: 0.93, alpha: 1)

    private static func drawSymbol(_ name: String, at center: CGPoint, width: CGFloat,
                                   extent: CGFloat? = nil, tint: NSColor) {
        let config = NSImage.SymbolConfiguration(pointSize: width, weight: .semibold)
            .applying(.init(paletteColors: [tint]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let ratio = (extent ?? width) / max(image.size.width, image.size.height)
        let w = image.size.width * ratio, h = image.size.height * ratio
        image.draw(in: CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h))
    }
}

@MainActor
final class TodoCompactBar: NSView {
    static let height: CGFloat = 34
    let notices = TodoCompactNotices()
    private(set) var snapshot: TodoCompactSnapshot
    private(set) var changes: Set<TodoCompactStatus?> = []
    private let choose: (TodoCompactStatus?) -> Void

    init(snapshot: TodoCompactSnapshot, choose: @escaping (TodoCompactStatus?) -> Void) {
        self.snapshot = snapshot
        self.choose = choose
        super.init(frame: .zero)
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    func update(_ next: TodoCompactSnapshot) {
        guard next.entries != snapshot.entries else { return }
        // Keep the indicator until expansion, including a change with no net
        // count difference. Removed rows have no segment, so mark the chevron.
        for (id, value) in next.entries where value != snapshot.entries[id] { changes.insert(value.group) }
        if snapshot.entries.keys.contains(where: { next.entries[$0] == nil }) { changes.insert(nil) }
        snapshot = next
        rebuild()
    }

    private func rebuild() {
        let focused = window?.firstResponder as? TodoCompactButton
        subviews.forEach { $0.removeFromSuperview() }
        var x: CGFloat = 0
        func add(_ group: TodoCompactStatus?, _ label: String, _ width: CGFloat) {
            let button = TodoCompactButton(action: .expand(group), label: label,
                frame: CGRect(x: x, y: 0, width: width, height: Self.height),
                marked: changes.contains(group), divider: x > 0) { [weak self] in self?.choose(group) }
            addSubview(button)
            x += width
        }
        for group in TodoCompactStatus.allCases {
            if let count = snapshot.counts[group] { add(group, String(count), 48 + CGFloat(String(count).count - 1) * 10) }
        }
        if x == 0 { add(nil, snapshot.entries.isEmpty ? "No tasks" : "Tasks", 98) }
        else { add(nil, "", 29) }
        setFrameSize(CGSize(width: x, height: Self.height))
        if let focused {
            let buttons = subviews.compactMap { $0 as? TodoCompactButton }
            window?.makeFirstResponder(buttons.first { $0.group == focused.group } ?? buttons.last)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let plate = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 16.5, yRadius: 16.5)
        NSColor(srgbRed: 0.11, green: 0.12, blue: 0.15, alpha: 1).setFill()
        plate.fill()
        NSColor.white.withAlphaComponent(0.42).setStroke()
        plate.stroke()
    }
}
