import AppKit

// WHY: .project-docs/decisions/2026-12-24-compact-tasks.md
/// Status is free text. Read only a complete leading label, never guess from
/// the instructions that follow it or treat an unlabelled task as running.
enum TodoCompactStatus: CaseIterable, Hashable {
    case action, review, work

    static func classify(_ text: String?) -> Self? {
        guard let text else { return nil }
        let label = text.prefix { !"·•:;,.|/—–-\n".contains($0) }
            .lowercased().replacingOccurrences(of: "ё", with: "е")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        switch label {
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

/// Each segment owns its entire hit area, including focus and highlight.
/// The chevron is always present, including when no task has a known status.
@MainActor
final class TodoCompactButton: NSButton {
    let group: TodoCompactStatus?
    private let label: String
    var glow: CGFloat = 0 {
        didSet {
            if (oldValue == 0) != (glow == 0), let toolTip {
                setAccessibilityLabel(glow > 0 ? "Updated. " + toolTip : toolTip)
            }
            needsDisplay = true
        }
    }
    private let showDivider: Bool
    private var motion: Task<Void, Never>?
    private(set) var emphasis: CGFloat = 0 { didSet { needsDisplay = true } }
    private let reduceMotion: () -> Bool
    private var tracking: NSTrackingArea?
    private let choose: () -> Void

    init(group: TodoCompactStatus?, label: String, frame: CGRect, divider: Bool = false,
         reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
         choose: @escaping () -> Void) {
        self.group = group
        self.label = label
        self.showDivider = divider
        self.reduceMotion = reduceMotion
        self.choose = choose
        super.init(frame: frame)
        isBordered = false
        focusRingType = .none
        title = ""
        target = self
        self.action = #selector(activate)
        let description = group.map { "\($0.title): \(label). Show first in Tasks" } ?? "Show all Tasks in their usual order"
        toolTip = description
        setAccessibilityLabel(description)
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

    override func mouseEntered(with event: NSEvent) { setHover(isEnabled) }
    override func mouseExited(with event: NSEvent) { setHover(false) }

    override var isEnabled: Bool {
        didSet { if !isEnabled { setHover(false) } }
    }

    private func setHover(_ active: Bool) {
        motion?.cancel()
        let from = emphasis, to: CGFloat = active ? 1 : 0
        guard isEnabled, !reduceMotion(), from != to else { emphasis = to; return }
        let start = CACurrentMediaTime()
        motion = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let t = min(1, (CACurrentMediaTime() - start) / (active ? 0.18 : 0.12))
                self?.emphasis = from + (to - from) * t * t * (3 - 2 * t)
                guard t < 1, self?.window != nil else { return }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    // Only the glyph moves. Keep numbers, separators and hit regions fixed.
    private func emphasizeSymbol(at center: CGPoint) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        if !isEnabled { context.setAlpha(0.42); return }
        if isHighlighted { context.setAlpha(0.62) }
        let color = group?.color ?? .white
        let light = reduceMotion() ? glow * 0.65 : glow
        if light > 0, !isHighlighted, let gradient = NSGradient(
            starting: color.withAlphaComponent(0.65 * light),
            ending: color.withAlphaComponent(0)) {
            gradient.draw(fromCenter: center, radius: 0, toCenter: center, radius: 14, options: [])
        }
        let shadow = max(0.85 * light, 0.50 * emphasis)
        if shadow > 0 && !isHighlighted {
            context.setShadow(offset: .zero, blur: 4, color: color.withAlphaComponent(shadow).cgColor)
        }
        guard !reduceMotion() else { return }
        let scale = isHighlighted ? 0.88 : 1 + 0.14 * emphasis
        context.translateBy(x: center.x, y: center.y + (group == nil ? 1.5 * emphasis : 0))
        if group == .work { context.rotate(by: .pi / 2 * emphasis) }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -center.x, y: -center.y)
    }

    override func draw(_ dirtyRect: NSRect) {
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
        NSGraphicsContext.saveGraphicsState()
        emphasizeSymbol(at: CGPoint(x: iconRect.midX, y: mid))
        if group == .action {
            drawRequest(at: CGPoint(x: iconRect.midX, y: mid))
        } else if group == .work {
            drawActivity(at: CGPoint(x: iconRect.midX, y: mid))
        } else {
            let symbol = group == .review ? "checkmark" : "chevron.down"
            let tint = group?.color ?? .white.withAlphaComponent(0.82)
            let config = NSImage.SymbolConfiguration(pointSize: iconWidth, weight: group == .review ? .bold : .semibold)
                .applying(.init(paletteColors: [tint]))
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let ratio = min(iconRect.width / image.size.width, iconRect.height / image.size.height)
                let w = image.size.width * ratio, h = image.size.height * ratio
                image.draw(in: CGRect(x: iconRect.midX - w / 2, y: mid - h / 2, width: w, height: h))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        string.draw(at: CGPoint(x: group == nil ? left : iconRect.maxX + gap, y: mid - size.height / 2))
        if window?.firstResponder === self {
            NSColor.white.withAlphaComponent(0.94).setStroke()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 10, yRadius: 10)
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }

    private func drawRequest(at center: CGPoint) {
        let x = center.x, y = center.y
        // A single-color symbol palette can fill the exclamation mark with
        // the bubble color. Draw the contrast glyph explicitly at this size.
        TodoCompactStatus.action.color.setFill()
        NSBezierPath(ovalIn: CGRect(x: x - 8, y: y - 7, width: 16, height: 13.5)).fill()
        let tail = NSBezierPath()
        tail.move(to: CGPoint(x: x - 4.5, y: y + 4))
        tail.line(to: CGPoint(x: x - 5.5, y: y + 8.5))
        tail.line(to: CGPoint(x: x + 1, y: y + 5.5))
        tail.close()
        tail.fill()
        NSColor(white: 0.13, alpha: 1).setFill()
        NSBezierPath(roundedRect: CGRect(x: x - 1, y: y - 4.5, width: 2, height: 5.5),
                     xRadius: 1, yRadius: 1).fill()
        NSBezierPath(ovalIn: CGRect(x: x - 1, y: y + 2, width: 2, height: 2)).fill()
    }

    private func drawActivity(at center: CGPoint) {
        for i in 0..<8 {
            let angle = CGFloat(i) * .pi / 4
            let ray = NSBezierPath()
            ray.lineCapStyle = .round
            ray.lineWidth = 2
            ray.move(to: CGPoint(x: center.x + 4 * sin(angle), y: center.y - 4 * cos(angle)))
            ray.line(to: CGPoint(x: center.x + 7 * sin(angle), y: center.y - 7 * cos(angle)))
            TodoCompactStatus.work.color.withAlphaComponent(i == 0 ? 1 : 0.25 + 0.095 * CGFloat(i)).setStroke()
            ray.stroke()
        }
    }
}

struct TodoCompactGlow {
    let start: CFTimeInterval
    let initial: CGFloat

    func intensity(at time: CFTimeInterval) -> CGFloat {
        let age = max(0, time - start)
        let rising = age < 0.30
        let t = rising ? age / 0.30 : min(1, max(0, (age - 0.50) / 1.65))
        let eased = t * t * (3 - 2 * t)
        return rising ? initial + (1 - initial) * eased : 1 - eased
    }
}

@MainActor
final class TodoCompactBar: NSView {
    static let height: CGFloat = 34
    private(set) var snapshot: TodoCompactSnapshot
    private var glows: [TodoCompactStatus?: TodoCompactGlow] = [:]
    private var fading: Task<Void, Never>?
    var changes: Set<TodoCompactStatus?> { Set(glows.keys) }
    private let choose: (TodoCompactStatus?) -> Void

    var move: ((CGPoint, CGPoint, Bool) -> Void)?
    private var press: (start: CGPoint, corner: CGPoint, button: TodoCompactButton?, moved: Bool)?

    // Keep ownership through mouse-up. NSButton's tracking loop would swallow
    // the drag, and rebuilding the strip during a press must never click a new item.
    func track(_ event: NSEvent) -> Bool {
        guard let window, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) else { return false }
        let point = convert(event.locationInWindow, from: nil)
        let cursor = window.convertPoint(toScreen: event.locationInWindow)
        if event.type == .leftMouseDown {
            press?.button?.highlight(false)
            press = nil
            guard NSBezierPath(roundedRect: bounds, xRadius: 17, yRadius: 17).contains(point) else { return true }
            let button = subviews.first(where: { $0.frame.contains(point) }) as? TodoCompactButton
            press = (cursor, CGPoint(x: window.frame.minX, y: window.frame.maxY), button, false)
            if let button, button.isEnabled { button.highlight(true) }
            return true
        }
        guard var current = press else { return true }
        let dx = cursor.x - current.start.x, dy = cursor.y - current.start.y
        current.moved = current.moved || hypot(dx, dy) >= IslandHoverHitBridge.dragThreshold
        let up = event.type == .leftMouseUp
        press = up ? nil : current
        if current.moved {
            current.button?.highlight(false)
            move?(CGPoint(x: current.corner.x + dx, y: current.corner.y + dy), cursor, up)
        } else if let button = current.button {
            let inside = button.superview === self && button.isEnabled && button.frame.contains(point)
            button.highlight(!up && inside)
            if up && inside { choose(button.group) }
        }
        return true
    }

    init(snapshot: TodoCompactSnapshot, choose: @escaping (TodoCompactStatus?) -> Void) {
        self.snapshot = snapshot
        self.choose = choose
        super.init(frame: .zero)
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    func update(_ next: TodoCompactSnapshot) {
        guard next.entries != snapshot.entries else { return }
        // A task can change even if the group count stays the same. A removed
        // or unclassified root has no status button, so light the chevron.
        let now = CACurrentMediaTime()
        var changed = Set<TodoCompactStatus?>()
        for (id, value) in next.entries where value != snapshot.entries[id] { changed.insert(value.group) }
        if snapshot.entries.keys.contains(where: { next.entries[$0] == nil }) { changed.insert(nil) }
        glows = glows.filter { group, _ in group.map { next.counts[$0] != nil } ?? true }
        for group in changed {
            glows[group] = TodoCompactGlow(start: now, initial: glows[group]?.intensity(at: now) ?? 0)
        }
        snapshot = next
        rebuild()
        fading?.cancel()
        fading = Task { @MainActor [weak self] in
            while !Task.isCancelled, self?.refreshLight() == true {
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func refreshLight() -> Bool {
        let now = CACurrentMediaTime()
        glows = glows.filter { now - $0.value.start < 2.15 }
        for case let button as TodoCompactButton in subviews {
            let value = glows[button.group]?.intensity(at: now) ?? 0
            if value != button.glow { button.glow = value }
        }
        return !glows.isEmpty && window != nil
    }

    private func rebuild() {
        let focused = window?.firstResponder as? TodoCompactButton
        subviews.forEach { $0.removeFromSuperview() }
        var x: CGFloat = 0
        func add(_ group: TodoCompactStatus?, _ label: String, _ width: CGFloat) {
            let button = TodoCompactButton(group: group, label: label,
                frame: CGRect(x: x, y: 0, width: width, height: Self.height),
                divider: x > 0) { [weak self] in self?.choose(group) }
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
