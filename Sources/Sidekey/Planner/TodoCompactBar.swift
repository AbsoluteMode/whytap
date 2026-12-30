import AppKit

// WHY: .project-docs/decisions/2026-12-24-compact-tasks.md
/// Status is free text. Read only a complete leading label, never guess from
/// the instructions that follow it or treat an unlabelled task as running.
enum TodoCompactStatus: CaseIterable, Hashable {
    case action, review, work

    private static func prefix(_ text: String) -> Substring {
        text.prefix { !"·•:;,.|/—–-\n".contains($0) }
    }

    private static func rawLabel(_ text: String?) -> String {
        prefix(text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func label(_ text: String?) -> String {
        rawLabel(text).lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    /// Only known labels are UI copy. Keep free-form text and instructions in the
    /// author's language, including legacy statuses read from existing archives.
    private static func presentation(_ text: String?) -> (title: String, group: Self?)? {
        switch label(text) {
        case "нужен выбор", "нужно решение", "decision needed": return ("Decision needed", .action)
        case "нужен ответ", "reply needed": return ("Reply needed", .action)
        case "нужны вы", "нужно действие", "нужно действие пользователя",
             "ожидает действия пользователя", "ждет меня",
             "needs_you", "needs you", "action required", "needs your action":
            return (Self.action.title, .action)
        case "на приемке", "к приемке", "готова к приемке", "готово к приемке",
             "нужно проверить", "ready_to_check", "ready for review", "in review":
            return (Self.review.title, .review)
        case "на доработке", "changes in progress": return ("Changes in progress", .work)
        case "в разработке", "in development": return ("In development", .work)
        case "в работе", "working", "in progress": return (Self.work.title, .work)
        case "принято": return ("Accepted", nil)
        case "отложено": return ("Deferred", nil)
        case "готово": return ("Done", nil)
        case "выполнено", "завершено": return ("Completed", nil)
        case "отменено": return ("Canceled", nil)
        case "ждет установки": return ("Awaiting installation", nil)
        case "черновик готов": return ("Draft ready", nil)
        default: return nil
        }
    }

    static func classify(_ text: String?) -> Self? { presentation(text)?.group }

    static func displayLabel(_ text: String?) -> String {
        presentation(text)?.title ?? rawLabel(text)
    }

    static func displayText(_ text: String) -> String {
        guard let status = presentation(text) else { return text }
        let end = prefix(text).endIndex
        // Preserve a sentence like "готово, результаты отправил" in the full text.
        if status.group == nil, end < text.endIndex, ",.;".contains(text[end]) { return text }
        let space = end < text.endIndex && text[..<end].last?.isWhitespace == true ? " " : ""
        return status.title + space + text[end...]
    }

    /// Editing the instruction alone keeps the original label, even when its
    /// English title would put the saved status over the 300-character limit.
    static func storedText(_ edited: String, original: String?) -> String {
        guard let original, let title = presentation(original)?.title,
              prefix(edited).trimmingCharacters(in: .whitespaces) == title,
              edited.hasPrefix(title) else { return edited }
        let raw = prefix(original).trimmingCharacters(in: .whitespaces)
        return raw + edited.dropFirst(title.count)
    }

    static func rowText(_ text: String) -> (label: String, instruction: String?) {
        guard let status = presentation(text) else { return (text, nil) }
        let suffix = text[prefix(text).endIndex...].dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
        return (status.title, suffix.isEmpty ? nil : suffix)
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
    private let showDivider: Bool
    private var motion: Task<Void, Never>?
    private(set) var emphasis: CGFloat = 0 { didSet { needsDisplay = true } }
    var liquidAge: TimeInterval? { didSet { if oldValue != liquidAge { needsDisplay = true } } }
    private let reduceMotion: () -> Bool
    private var tracking: NSTrackingArea?
    private let choose: () -> Void

    init(group: TodoCompactStatus?, label: String, frame: CGRect, marked: Bool = false, divider: Bool = false,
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
        let description = group.map { "\($0.title): \(label). Show first in To Do" } ?? "Show all tasks in their usual order"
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
        if emphasis > 0 && !isHighlighted {
            context.setShadow(offset: .zero, blur: 4, color: NSColor.white.withAlphaComponent(0.55 * emphasis).cgColor)
        }
        guard !reduceMotion() else { return }
        let scale = isHighlighted ? 0.88 : 1 + 0.14 * emphasis
        context.translateBy(x: center.x, y: center.y + (group == nil ? 1.5 * emphasis : 0))
        if group == .work { context.rotate(by: .pi / 2 * emphasis) }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -center.x, y: -center.y)
    }

    // The top surface moves independently of the count and hover transforms.
    static let liquidDuration: TimeInterval = 3.2

    private func drawLiquid() {
        guard let age = liquidAge, let group, let context = NSGraphicsContext.current?.cgContext else { return }
        let still = reduceMotion()
        let duration = Self.liquidDuration
        func smooth(_ value: CGFloat) -> CGFloat {
            let t = min(1, max(0, value))
            return t * t * (3 - 2 * t)
        }
        let rise = smooth(age / 0.39)
        let drain = max(0, (age - 0.42) / (duration - 0.42))
        let volume = still ? 0.76 : 0.88 * rise * (1 - 0.48 * drain - 0.52 * smooth(drain))
        let t = still ? 0 : age
        let strength = still ? smooth(age / 0.26) * (1 - smooth((age - 0.42) / (duration - 0.42)))
                             : smooth(volume / 0.16)
        guard strength > 0 else { return }

        context.saveGState()
        defer { context.restoreGState() }
        let width = bounds.width, height = bounds.height
        // Every segment ends in a straight edge. Only the leading one touches the capsule.
        if showDivider {
            context.clip(to: CGRect(x: 1, y: 1, width: width - 1, height: height - 2))
        } else {
            let interior = CGRect(x: 1, y: 1, width: width + 16, height: height - 2)
            context.addPath(CGPath(roundedRect: interior, cornerWidth: 16, cornerHeight: 16, transform: nil))
            context.clip()
        }
        context.clip(to: bounds)
        if !isFlipped {
            context.translateBy(x: 0, y: height)
            context.scaleBy(x: 1, y: -1)
        }
        context.setAlpha(strength)
        let tint: NSColor
        switch group {
        case .action: tint = NSColor(srgbRed: 1, green: 0.48, blue: 0.06, alpha: 1)
        case .review: tint = NSColor(srgbRed: 0.03, green: 0.78, blue: 0.43, alpha: 1)
        case .work: tint = NSColor(srgbRed: 0.10, green: 0.53, blue: 1, alpha: 1)
        }
        let line = height - 1 - (height - 2) * volume
        let wave = (1.35 + 1.9 * exp(-1.6 * t)) * smooth(volume / 0.16)
        func surface(_ phase: CGFloat) -> CGPath {
            let path = CGMutablePath()
            for i in 0...48 {
                let x = width * CGFloat(i) / 48, u = CGFloat(i) / 48
                let swell = sin(5.5 * u - 5.2 * t + phase) + 0.37 * cos(8.8 * u + 3.3 * t + phase)
                let edge = 0.85 * exp(-min(x, width - x) / 2.4)
                let y = line + wave * swell - edge
                let point = CGPoint(x: x, y: y)
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            return path
        }
        func fill(_ surface: CGPath) {
            context.addPath(surface)
            context.addLine(to: CGPoint(x: width, y: height))
            context.addLine(to: CGPoint(x: 0, y: height))
            context.closePath()
        }
        fill(surface(1.7))
        context.setFillColor(tint.withAlphaComponent(0.28).cgColor)
        context.fillPath()
        let front = surface(0)
        context.saveGState()
        fill(front)
        context.clip()
        let base = NSColor(srgbRed: 0.07, green: 0.09, blue: 0.13, alpha: 1)
        let top = tint.blended(withFraction: 0.31, of: base) ?? tint
        let bottom = tint.blended(withFraction: 0.60, of: base) ?? tint
        NSGradient(starting: top, ending: bottom)?.draw(
            from: CGPoint(x: 0, y: line - wave), to: CGPoint(x: 0, y: height + 1), options: [.drawsBeforeStartingLocation])
        context.restoreGState()
        context.addPath(front)
        context.setLineWidth(0.7)
        context.setStrokeColor(tint.withAlphaComponent(0.88).cgColor)
        context.strokePath()
    }

    override func draw(_ dirtyRect: NSRect) {
        let mid = bounds.midY
        drawLiquid()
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
            Self.drawRequest(at: CGPoint(x: iconRect.midX, y: mid))
        } else if group == .work {
            Self.drawActivity(at: CGPoint(x: iconRect.midX, y: mid))
        } else {
            let center = CGPoint(x: iconRect.midX, y: mid)
            if group == .review { Self.drawReview(at: center) }
            else { Self.drawSymbol("chevron.down", at: center, width: iconWidth, tint: .white.withAlphaComponent(0.82)) }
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
    private(set) var snapshot: TodoCompactSnapshot
    private(set) var changes: Set<TodoCompactStatus?> = []
    private let choose: (TodoCompactStatus?) -> Void
    private var liquidStarts: [TodoCompactStatus: (id: UUID, start: TimeInterval)] = [:]
    private var liquidAnimation: Task<Void, Never>?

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
        // Preserve the Updated accessibility label until expansion. Removed
        // rows have no segment, so the chevron announces their change.
        let now = CACurrentMediaTime()
        for (id, value) in next.entries where value != snapshot.entries[id] {
            changes.insert(value.group)
            if let old = snapshot.entries[id], let group = value.group, old.group != group {
                let previous = liquidStarts[group]?.start
                let start = previous.flatMap { now - $0 < 0.42 ? $0 : nil } ?? now
                liquidStarts[group] = (id, start)
            }
        }
        if snapshot.entries.keys.contains(where: { next.entries[$0] == nil }) { changes.insert(nil) }
        snapshot = next
        rebuild()
        liquidAnimation?.cancel()
        guard refreshLiquid() else { return }
        liquidAnimation = Task { @MainActor [weak self] in
            // Schedule against one timeline. Waiting after each draw adds
            // its cost to every frame, making the wave skip beats.
            let interval = Duration.seconds(1.0 / 60)
            var next = ContinuousClock.now
            while !Task.isCancelled, self?.window != nil {
                next += interval
                if next < .now { next = .now + interval }
                try? await Task.sleep(until: next, clock: .continuous)
                guard !Task.isCancelled, self?.refreshLiquid() == true else { return }
            }
        }
    }

    private func refreshLiquid() -> Bool {
        let now = CACurrentMediaTime()
        // A task can move again before the drain ends, while the old
        // group still contains other tasks. Only its new group stays filled.
        liquidStarts = liquidStarts.filter {
            snapshot.entries[$0.value.id]?.group == $0.key && now - $0.value.start < TodoCompactButton.liquidDuration
        }
        for case let button as TodoCompactButton in subviews {
            button.liquidAge = button.group.flatMap { liquidStarts[$0] }.map { now - $0.start }
        }
        return !liquidStarts.isEmpty
    }

    private func rebuild() {
        let focused = window?.firstResponder as? TodoCompactButton
        subviews.forEach { $0.removeFromSuperview() }
        var x: CGFloat = 0
        func add(_ group: TodoCompactStatus?, _ label: String, _ width: CGFloat) {
            let button = TodoCompactButton(group: group, label: label,
                frame: CGRect(x: x, y: 0, width: width, height: Self.height),
                marked: changes.contains(group), divider: x > 0) { [weak self] in self?.choose(group) }
            addSubview(button)
            x += width
        }
        for group in TodoCompactStatus.allCases {
            if let count = snapshot.counts[group] { add(group, String(count), 48 + CGFloat(String(count).count - 1) * 10) }
        }
        if x == 0 { add(nil, snapshot.entries.isEmpty ? "No tasks" : "To Do", 98) }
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
