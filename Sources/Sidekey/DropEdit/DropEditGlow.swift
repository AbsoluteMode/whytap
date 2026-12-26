import AppKit
import OSLog

/// The editor owns its text and selection. Only row rectangles reach the renderer.
/// WHY: docs/decisions/2026-12-19-drop-edit.md
@MainActor
final class DropEditGlow {
    private static let log = Logger(subsystem: "com.rootwise.sidekey", category: "edit-glow")
    private(set) var panel: NSPanel?
    private var layout: Task<Void, Never>?
    private struct Anchor: Equatable {
        let bounds: CGRect?
        let field: CGRect?
        let paragraph: CGRect?
        let last: CGRect?
        let displayTop: CGFloat?
        let scroll: UInt64

        @MainActor init(_ source: DropEditTarget) {
            bounds = source.trackingBounds
            field = source.field.frame?()
            paragraph = source.textBlock?()?.paragraph
            let tail = (source.text as NSString).rangeOfComposedCharacterSequence(at: source.range.length - 1)
            last = source.field.bounds(NSRange(location: source.range.location + tail.location, length: tail.length))
            displayTop = NSScreen.screens.first?.frame.maxY
            source.scroll.frame = field
            scroll = last?.isEmpty != false ? source.scroll.revision : 0
        }
    }

    private struct Placement {
        let source: DropEditTarget
        let anchor: Anchor
        let lines: [DropEditTarget.Line]
        let box: CGRect
    }

    private var placement: Placement?
    private var pending: (pid: pid_t, range: NSRange, changes: [NSRange])?
    private var opening: [NSRange]?
    private(set) var isTracking = false
    private var finishing = false
    private var retryAfter: CFTimeInterval = 0
    private var started: CFTimeInterval?
    private var loggedScroll = false
    private var cycle: CFTimeInterval = 0
    private var fadeStart: CFTimeInterval?
    private var fadeDuration = DropEditGlow.inkFadeDuration

    func refreshIfMoved(_ target: DropEditTarget) {
        guard isTracking, layout == nil else { return }
        let now = CACurrentMediaTime()
        if let fadeStart, now >= fadeStart + fadeDuration {
            hide()
            return
        }
        if let placement {
            let next = Anchor(placement.source)
            guard next != placement.anchor else { return }
            if followScroll(placement, to: next) {
                if placement.lines.first?.windowed == true {
                    // The translated rows stay visible while new rows are
                    // measured at the other edge of the viewport.
                    measure(target, initial: false, fillingViewport: true)
                }
                return
            }
        } else if now < retryAfter && !target.scroll.moving {
            return
        }
        measure(target, initial: false)
    }

    func hide() {
        pending = nil
        opening = nil
        layout?.cancel()
        layout = nil
        placement = nil
        panel?.orderOut(nil)
        panel = nil
        started = nil
        loggedScroll = false
        fadeStart = nil
        isTracking = false
    }

    func show(_ target: DropEditTarget, finishing: Bool = false) {
        start(target, finishing: finishing, opening: nil)
    }

    /// During capture, show the changed words as soon as the editor
    /// confirms them. Never wait for the old underline to contract.
    func showLiveChange(_ target: DropEditTarget, replacing previous: String) {
        let changes = DropEditSilkDiff(original: previous, replacement: target.text).after
        guard !changes.isEmpty else { hide(); return }
        start(target, finishing: true, opening: changes)
    }

    /// A glint already in flight can finish under the next offer's watcher.
    func endLiveTracking() {
        if !finishing { hide() }
    }

    private func start(_ target: DropEditTarget, finishing: Bool, opening: [NSRange]?) {
        hide()
        self.finishing = finishing
        self.opening = opening
        isTracking = true
        measure(target, initial: true)
    }

    /// Pause tracking only for the short handoff to the editor. Geometry is
    /// optional, so a missing or stale overlay never holds up a paste.
    func prepareReplacement(_ target: DropEditTarget, replacement: String) async {
        guard !Task.isCancelled else { return }
        let diff = DropEditSilkDiff(original: target.text, replacement: replacement)
        layout?.cancel()
        layout = nil
        isTracking = false
        let overlay = panel
        defer {
            // A cancellation or a new Drop may have replaced this panel.
            if let overlay, panel === overlay {
                overlay.orderOut(nil)
                panel = nil
                placement = nil
            }
        }
        let range = NSRange(location: target.range.location, length: replacement.utf16.count)
        pending = (target.recipient.pid, range, diff.after)
        guard let overlay, overlay.isVisible, let root = overlay.contentView?.layer, let placement,
              placement.source.range == target.range, target.matches() else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let strokes = reduced ? [] : placement.source.silkStrokes(in: placement.lines, changes: diff.before)
        guard placement.anchor == Anchor(placement.source) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let duration = DropEditSilk.close(root, box: placement.box, strokes: strokes,
                                          scale: overlay.backingScaleFactor, reduced: reduced)
        CATransaction.commit()
        // The recording watcher has stopped. If the editor moves or loses
        // focus while the stroke contracts, retire the old overlay early.
        let end = ContinuousClock.now.advanced(by: .seconds(duration))
        while ContinuousClock.now < end {
            do { try await Task.sleep(until: min(end, ContinuousClock.now.advanced(by: .milliseconds(120))), clock: .continuous) }
            catch {
                if panel === overlay { pending = nil }
                return
            }
            guard panel === overlay, ContinuousClock.now < end,
                  target.matches(), placement.anchor == Anchor(placement.source) else { return }
        }
    }

    /// The caller has verified the new text in the editor. Measure again,
    /// since even an edit of equal length can move words to another row.
    func finishReplacement(_ updated: DropEditTarget) {
        guard let pending, updated.recipient.pid == pending.pid, updated.range == pending.range else { return }
        guard !pending.changes.isEmpty else { hide(); return }
        start(updated, finishing: true, opening: pending.changes)
    }

    /// Keep a translated underline intact. A reflow needs fresh bounds, but never
    /// starts a new animation or extends the completion glint.
    private func followScroll(_ placement: Placement, to next: Anchor) -> Bool {
        let old = placement.anchor
        guard let field = next.field, !field.isEmpty, old.field == field,
              old.displayTop == next.displayTop, let before = old.bounds, let after = next.bounds,
              before.minX == after.minX, before.width == after.width,
              old.paragraph?.width == next.paragraph?.width else { return false }
        let source = placement.source
        let rows: [DropEditTarget.Line]
        if let last = old.last, !last.isEmpty, let tail = next.last,
           last.size == tail.size, last.minX == tail.minX, before.height == after.height,
           last.minY - tail.minY == before.minY - after.minY, last.minY != tail.minY {
            rows = placement.lines.map { line in
                var moved = line
                moved.rect.origin.y += tail.minY - last.minY
                return moved
            }
        } else if old.last?.isEmpty != false, next.last?.isEmpty != false,
                  let block = source.textBlock?(), let first = placement.lines.first,
                  first.resolvedFont != nil, let end = placement.lines.last,
                  CGFloat(end.paragraphRow + 1) * end.lineAdvance > block.paragraph.height,
                  old.paragraph == block.paragraph, block.paragraph == next.paragraph {
            rows = source.scroll.position(placement.lines, in: block)
        } else {
            return false
        }
        return present(source, anchor: next, lines: rows)
    }

    private func translate(_ source: DropEditTarget, to next: Anchor) -> Bool {
        guard let placement, let panel, let before = placement.anchor.bounds,
              let after = next.bounds, !before.isEmpty, before.size == after.size,
              placement.anchor.scroll == next.scroll,
              placement.anchor.displayTop == next.displayTop else { return false }
        let dx = after.minX - before.minX, dy = after.minY - before.minY
        func movesWithText(_ old: CGRect?, _ new: CGRect?) -> Bool {
            if old?.isEmpty == true && new?.isEmpty == true { return true }
            return old?.offsetBy(dx: dx, dy: dy) == new
        }
        guard movesWithText(placement.anchor.field, next.field),
              movesWithText(placement.anchor.paragraph, next.paragraph),
              movesWithText(placement.anchor.last, next.last) else { return false }
        let frame = panel.frame.offsetBy(dx: dx, dy: -dy)
        guard NSScreen.screens.contains(where: { $0.frame.intersects(frame) }) else { return false }
        panel.setFrameOrigin(frame.origin)
        let lines = placement.lines.map { line in
            var moved = line
            moved.rect = line.rect.offsetBy(dx: dx, dy: dy)
            return moved
        }
        self.placement = Placement(source: source, anchor: next, lines: lines,
                                   box: placement.box.offsetBy(dx: dx, dy: dy))
        return true
    }

    private func measure(_ target: DropEditTarget, initial: Bool, fillingViewport: Bool = false) {
        layout = Task { [weak self] in
            defer { if !Task.isCancelled { self?.layout = nil } }
            // Web editors can publish text before their layout. Retry the
            // descendant, even when the editor's own bounds remain zero.
            for delay in initial ? [0, 35, 90] : [0] {
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                }
                guard !Task.isCancelled, let self else { return }
                guard target.matches() else { self.hide(); return }
                let source = target.forDisplay()
                let anchor = Anchor(source)
                if !fillingViewport {
                    if self.translate(source, to: anchor) { return }
                    // Reflow invalidates the old rows.
                    self.panel?.orderOut(nil)
                    self.placement = nil
                }
                let lines = await source.lineRects()
                guard !Task.isCancelled else { return }
                guard !lines.isEmpty else { continue }
                if self.present(source, anchor: anchor, lines: lines) { return }
            }
            if fillingViewport, let placement = self?.placement, placement.anchor == Anchor(placement.source) {
                self?.panel?.orderOut(nil)
                self?.placement = nil
            }
            self?.retryAfter = CACurrentMediaTime() + (initial || target.scroll.moving ? 0.05 : 0.3)
            if initial { Self.log.info("No stable row geometry") }
        }
    }

    func waitForLayout() async {
        await layout?.value
    }

    private func present(_ target: DropEditTarget, anchor: Anchor, lines: [DropEditTarget.Line]) -> Bool {
        let rects = lines.map(\.inkRect)
        guard let primary = NSScreen.screens.first else { return false }
        var box = rects.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -1, dy: -2).integral
        if target.field.frame != nil {
            guard let frame = anchor.field, !frame.isEmpty, !frame.isInfinite else { return false }
            box = box.intersection(frame.integral)
        }
        // A large visible editor can exceed one million points. Restrict
        // the allocation to actual displays, never the entire document.
        box = NSScreen.screens.reduce(CGRect.null) { visible, screen in
            let display = CGRect(x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY,
                                 width: screen.frame.width, height: screen.frame.height)
            return visible.union(box.intersection(display))
        }
        guard !box.isEmpty, !box.isInfinite, box.width * box.height <= 8_388_608 else {
            Self.log.info("Edit has no usable visible bounds")
            return false
        }
        let strokes = opening.map { target.silkStrokes(in: lines, changes: $0) }
        // A web editor can finish reflowing during the last AX reads.
        // Confirm the anchor after measuring the changed words and draft.
        guard strokes?.isEmpty != true, target.matches(), anchor == Anchor(target) else { return false }
        let rect = CGRect(x: box.minX, y: primary.frame.maxY - box.maxY, width: box.width, height: box.height)
        let firstFrame = started == nil
        let overlay = panel ?? Self.makePanel(rect)
        guard let host = overlay.contentView else { return false }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlay.setFrame(rect, display: false)
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: box.size)
        root.masksToBounds = true
        if strokes == nil {
            // The underline extends below its letters. A row completely
            // above the field must not leave a line across the top edge.
            let underline = Self.underlineLayer(box: box, lines: rects, reduced: reduced,
                                                finishing: finishing, scale: overlay.backingScaleFactor)
            root.addSublayer(underline)
        }
        host.layer = root
        host.wantsLayer = true
        panel = overlay
        placement = Placement(source: target, anchor: anchor, lines: lines, box: box)
        synchronize(root, width: box.width, reduced: reduced)
        if let strokes, let started {
            DropEditSilk.open(root, box: box, strokes: strokes, scale: overlay.backingScaleFactor,
                              reduced: reduced, origin: started)
        }
        CATransaction.commit()
        overlay.orderFrontRegardless()
        overlay.displayIfNeeded()
        if firstFrame || (target.scroll.moving && !loggedScroll) {
            let codex = DropEditScroll.isCodex(target.recipient.pid)
            let visible = rects.filter { !$0.intersection(box).isEmpty }.count
            let fitted = lines.first?.resolvedFont != nil
            loggedScroll = target.scroll.moving
            Self.log.info("Edit overlay visible=\(overlay.isVisible) codex=\(codex) rows=\(visible) fitted=\(fitted) scroll=\(self.loggedScroll)")
        }
        return true
    }

    private func synchronize(_ root: CALayer, width: CGFloat, reduced: Bool) {
        let now = CACurrentMediaTime()
        let duration = Self.inkDuration(width: width, finishing: finishing)
        if let started, !finishing {
            let phase = (now - started).truncatingRemainder(dividingBy: cycle) / cycle
            self.started = now - phase * duration
        }
        cycle = duration
        let origin = started ?? now
        started = origin
        if let wave = root.sublayers?.last?.sublayers?.last,
           let sweep = wave.animation(forKey: "sweep")?.copy() as? CAAnimation {
            sweep.beginTime = wave.convertTime(origin, from: nil)
            wave.add(sweep, forKey: "sweep")
        }
        guard finishing else { return }
        let silk = opening != nil && !reduced
        let delay = silk ? DropEditSilk.fadeDelay : Self.inkFadeDelay(width: width, reduced: reduced)
        fadeDuration = silk ? DropEditSilk.fadeDuration : Self.inkFadeDuration
        let start = fadeStart ?? origin + delay
        fadeStart = start
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = fadeDuration
        fade.beginTime = root.convertTime(start, from: nil)
        fade.fillMode = .backwards
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        root.opacity = 0
        root.add(fade, forKey: "finish")
    }

    private static func makePanel(_ rect: CGRect) -> NSPanel {
        let overlay = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        overlay.identifier = NSUserInterfaceItemIdentifier("DropEditGlow")
        overlay.isOpaque = false
        overlay.animationBehavior = .none
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.hidesOnDeactivate = false
        overlay.ignoresMouseEvents = true
        overlay.isReleasedWhenClosed = false
        overlay.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        overlay.level = .floating
        overlay.sharingType = .none
        overlay.contentView = NSView(frame: CGRect(origin: .zero, size: rect.size))
        return overlay
    }
}
