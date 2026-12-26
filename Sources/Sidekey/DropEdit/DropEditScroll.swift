import AppKit

/// Display-only state shared by the offer and its claimed draft. In standard
/// Chromium AX the text and paragraph frames can both equal the viewport for
/// many successive scroll positions. Neither one then measures the offset.
/// WHY: docs/decisions/2026-12-26-drop-edit-scroll.md
@MainActor
final class DropEditScroll {
    private var offset: CGFloat?
    private var limit: CGFloat = 0
    private var width: CGFloat?
    private var pending: CGFloat = 0
    private var lastMovement: ContinuousClock.Instant?
    private(set) var revision: UInt64 = 0
    var frame: CGRect?

    var moving: Bool {
        guard let lastMovement else { return false }
        return lastMovement.duration(to: .now) < .milliseconds(180)
    }

    static func isCodex(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.openai.codex"
    }

    static func distance(_ event: NSEvent, inCodex: Bool, viewportHeight: CGFloat) -> CGFloat {
        guard let cg = event.cgEvent else { return 0 }
        if inCodex {
            // Chromium's WebMouseWheelEventBuilder uses the point delta
            // only for continuous devices. A discrete Cocoa tick is 40 px,
            // limited to one viewport per event even in a two-row editor.
            if cg.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 {
                let delta = event.deltaY * 40
                return min(viewportHeight, max(-viewportHeight, delta))
            }
            return CGFloat(cg.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
        }
        return event.hasPreciseScrollingDeltas ? event.scrollingDeltaY
            : CGFloat(cg.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
    }

    /// Observe only wheel movement over this application's verified editor.
    /// The caller removes the passive monitor with the offer/recording watcher.
    func observe(_ target: DropEditTarget) -> Any? {
        guard target.field.element != nil, let area = target.field.frame?(), !area.isEmpty else { return nil }
        frame = area
        let pid = target.recipient.pid
        let codex = Self.isCodex(pid)
        return NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let frame = self.frame, let point = event.cgEvent?.location, frame.contains(point),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  event.modifierFlags.intersection([.command, .control, .shift]).isEmpty else { return }
            self.move(by: Self.distance(event, inCodex: codex, viewportHeight: frame.height))
        }
    }

    func move(by dy: CGFloat) {
        guard dy.isFinite, dy != 0 else { return }
        if let offset {
            self.offset = min(limit, max(0, offset - dy))
        } else {
            pending += dy
        }
        lastMovement = .now
        revision &+= 1
    }

    /// Keep the measured row spacing throughout a scroll. Calibrate against
    /// either visible edge whenever AX exposes it. Immediately after a paste
    /// the editor can scroll just far enough to reveal the last glyph.
    func position(_ rows: [DropEditTarget.Line], in block: DropEditTarget.TextBlock) -> [DropEditTarget.Line] {
        guard let last = rows.last, last.lineAdvance > 0 else { return rows }
        let advance = last.lineAdvance
        let full = CGFloat(last.paragraphRow + 1) * advance
        let clip = block.paragraph
        let overflow = full - clip.height
        guard overflow > 0.5 else {
            offset = nil
            pending = 0
            return rows
        }
        let inset = max(0, (advance - last.rect.height) / 2)
        if width != clip.width { offset = nil }
        width = clip.width
        limit = overflow
        // In a nested scroller AX can still expose the pre-scroll edge
        // while the wheel is moving. Don't snap back to that stale frame.
        if block.rect.minY > clip.minY, !moving || offset == nil || offset == 0 {
            offset = 0
        } else if block.rect.maxY < clip.maxY, !moving || offset == nil || offset == overflow {
            offset = overflow
        }
        let y = min(overflow, max(0, (offset ?? (overflow - inset)) - pending))
        pending = 0
        offset = y
        return rows.map { line in
            var next = line
            next.rect.origin.y = clip.minY - y + inset + CGFloat(line.paragraphRow) * advance
            return next
        }
    }
}
