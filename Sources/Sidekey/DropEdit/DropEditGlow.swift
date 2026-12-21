import AppKit
import CoreText
import OSLog

/// Only the editor's range geometry and text attributes cross the process boundary.
/// WHY: docs/decisions/2026-12-19-drop-edit.md
@MainActor
final class DropEditGlow {
    private static let log = Logger(subsystem: "com.rootwise.sidekey", category: "edit-glow")
    private(set) var panel: NSPanel?
    private weak var selectionCover: CALayer?
    private var layout: Task<Void, Never>?
    private struct Anchor: Equatable {
        let bounds: CGRect?
        let field: CGRect?
        let paragraph: CGRect?
        let last: CGRect?
        let displayTop: CGFloat?

        @MainActor init(_ source: DropEditTarget) {
            bounds = source.trackingBounds
            field = source.field.frame?()
            paragraph = source.textBlock?()?.paragraph
            let tail = (source.text as NSString).rangeOfComposedCharacterSequence(at: source.range.length - 1)
            last = source.field.bounds(NSRange(location: source.range.location + tail.location, length: tail.length))
            displayTop = NSScreen.screens.first?.frame.maxY
        }
    }

    private var placement: (source: DropEditTarget, anchor: Anchor)?
    private(set) var isTracking = false
    private var finishing = false
    private var retryAfter: CFTimeInterval = 0
    private var started: CFTimeInterval?
    private var cycle: CFTimeInterval = 0
    private var fadeStart: CFTimeInterval?

    func refreshIfMoved(_ target: DropEditTarget) {
        guard isTracking, layout == nil else { return }
        let now = CACurrentMediaTime()
        if let fadeStart, now >= fadeStart + Self.inkFadeDuration {
            hide()
            return
        }
        if let placement {
            guard Anchor(placement.source) != placement.anchor else { return }
        } else if now < retryAfter {
            return
        }
        measure(target, initial: false)
    }

    func hide() {
        layout?.cancel()
        layout = nil
        placement = nil
        selectionCover = nil
        panel?.orderOut(nil)
        panel = nil
        started = nil
        fadeStart = nil
        isTracking = false
    }

    func show(_ target: DropEditTarget, finishing: Bool = false) {
        hide()
        self.finishing = finishing
        isTracking = true
        measure(target, initial: true)
    }

    /// Keep a translated mask intact. A reflow needs fresh glyphs, but never
    /// starts a new animation or extends the completion glint.
    private func translate(_ source: DropEditTarget, to next: Anchor) -> Bool {
        guard let placement, let panel, let before = placement.anchor.bounds,
              let after = next.bounds, !before.isEmpty, before.size == after.size,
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
        self.placement = (source, next)
        return true
    }

    private func measure(_ target: DropEditTarget, initial: Bool) {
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
                if self.translate(source, to: anchor) { return }
                // Do not display outdated letters during a suspended reflow.
                self.panel?.orderOut(nil)
                self.placement = nil
                let lines = await source.lineRects()
                guard !Task.isCancelled else { return }
                guard !lines.isEmpty, anchor == Anchor(source) else { continue }
                if self.present(target, lines: lines) {
                    self.placement = (source, anchor)
                    return
                }
            }
            self?.retryAfter = CACurrentMediaTime() + (initial ? 0.05 : 0.3)
            if initial { Self.log.info("No stable letter geometry") }
        }
    }

    func waitForLayout() async {
        await layout?.value
    }

    /// With an underline or unknown paper, the editor draws the text
    /// until the instant its selection needs hiding.
    func coverSelection() {
        guard let selectionCover, selectionCover.isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selectionCover.isHidden = false
        CATransaction.commit()
        CATransaction.flush()
    }

    private func present(_ target: DropEditTarget, lines: [DropEditTarget.Line]) -> Bool {
        let rects = lines.map(\.rect)
        var box = rects.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -1, dy: -2).integral
        if let frame = target.field.frame?(), !frame.isEmpty {
            box = box.intersection(frame.integral)
        }
        guard !box.isEmpty, box.width * box.height <= 1_000_000,
              let primary = NSScreen.screens.first else {
            Self.log.info("Edit has no usable visible bounds")
            return false
        }
        guard target.matches() else { return false }
        let rect = CGRect(x: box.minX, y: primary.frame.maxY - box.maxY, width: box.width, height: box.height)
        guard NSScreen.screens.contains(where: { $0.frame.intersects(rect) }) else {
            Self.log.info("Edit outside visible displays")
            return false
        }
        let style = target.field.attributes?(target.range)
        guard let stencil = Self.typeset(target.text, lines: lines, box: box, style: style) else {
            Self.log.info("Edit typesetting unavailable")
            return false
        }
        guard target.matches() else { return false }
        let overlay = panel ?? Self.makePanel(rect)
        guard let host = overlay.contentView else { return false }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlay.setFrame(rect, display: false)
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: box.size)
        root.sublayers = Self.layers(stencil: stencil, box: box, lines: rects,
                                     reduced: reduced, finishing: finishing, scale: overlay.backingScaleFactor)
        selectionCover = root.sublayers?.first
        host.layer = root
        host.wantsLayer = true
        panel = overlay
        synchronize(root, width: box.width, reduced: reduced)
        CATransaction.commit()
        overlay.orderFrontRegardless()
        overlay.displayIfNeeded()
        Self.log.info("Edit overlay visible=\(overlay.isVisible) measured=\(stencil.measured)")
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
        let start = fadeStart ?? origin + Self.inkFadeDelay(width: width, reduced: reduced)
        fadeStart = start
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = Self.inkFadeDuration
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

    struct Stencil {
        let mask: CGImage
        let background: CGColor
        let dark: Bool
        let hasBackground: Bool
        let measured: Bool
    }

    /// The alpha channel of the shaped glyphs is the mask. No contrast threshold,
    /// screenshot, or estimate of which pixels in a line belong to letters.
    static func typeset(_ text: String, lines: [DropEditTarget.Line], box: CGRect,
                        style: NSAttributedString?) -> Stencil? {
        guard let first = lines.first, !box.isEmpty, box.width * box.height <= 1_000_000,
              let context = CGContext(data: nil, width: Int(box.width * 2), height: Int(box.height * 2),
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: 2, y: 2)
        let source = style?.string.utf16.elementsEqual(text.utf16) == true ? style : nil
        let attributes = source?.attributes(at: first.local.location, effectiveRange: nil) ?? [:]
        func color(_ key: String) -> NSColor? {
            guard let value = attributes[NSAttributedString.Key(key)] as CFTypeRef?,
                  CFGetTypeID(value) == CGColor.typeID else { return nil }
            return NSColor(cgColor: value as! CGColor)?.usingColorSpace(.sRGB)
        }
        let ink = color("AXForegroundColor") ?? NSColor.textColor.usingColorSpace(.sRGB) ?? .black
        let paper = color("AXBackgroundColor")
        let fallback = ink.brightnessComponent > 0.6 ? NSColor(white: 0.13, alpha: 1) : .white
        let background = paper.flatMap { $0.alphaComponent == 1 ? $0 : nil } ?? fallback
        context.setFillColor(ink.cgColor)
        for line in lines {
            let string = (text as NSString).substring(with: line.local)
            let run = NSMutableAttributedString(string: string, attributes: [
                .font: line.resolvedFont ?? NSFont.systemFont(ofSize: line.pointSize ?? min(512, line.rect.height * 0.82)),
                .foregroundColor: ink
            ])
            if let kern = line.kern {
                run.addAttribute(.kern, value: kern, range: NSRange(location: 0, length: run.length))
            }
            if line.resolvedFont == nil {
                source?.enumerateAttribute(NSAttributedString.Key("AXFont"), in: line.local) { value, span, _ in
                    guard let font = DropEditTarget.font(from: value) else { return }
                    run.addAttribute(.font, value: font,
                                     range: NSRange(location: span.location - line.local.location, length: span.length))
                }
            }
            let glyphs = CTLineCreateWithAttributedString(run)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let width = CTLineGetTypographicBounds(glyphs, &ascent, &descent, nil)
            guard width > 0, ascent + descent > 0 else { return nil }
            let rect = line.rect
            context.saveGState()
            // WebKit can include the gap above each wrapped line in AX bounds.
            // Use the first row's height for the same font on following rows.
            let natural = ascent + descent
            let leading = rect.height - first.rect.height
            let hasExtraLeading = leading > 1 && abs(first.rect.height - natural) <= 2
            let center = rect.midY + (ascent - descent) / 2
            let baseline: CGFloat
            if line.pointSize != nil {
                baseline = floor(center * 2) / 2
            } else {
                baseline = hasExtraLeading ? rect.maxY - floor(descent) : center.rounded()
            }
            context.translateBy(x: rect.minX - box.minX, y: box.maxY - baseline)
            context.textMatrix = .identity
            context.textPosition = .zero
            if line.origins.isEmpty {
                context.scaleBy(x: rect.width / width, y: 1)
                CTLineDraw(glyphs, context)
            } else {
                drawMeasured(glyphs, in: context, line: line)
            }
            context.restoreGState()
        }
        guard let mask = context.makeImage() else { return nil }
        return Stencil(mask: mask, background: background.cgColor,
                       dark: (background.usingColorSpace(.sRGB)?.brightnessComponent ?? 1) < 0.55,
                       hasBackground: paper?.alphaComponent == 1,
                       measured: lines.allSatisfy { !$0.origins.isEmpty })
    }

    /// Shape the whole line first. Move each cluster as a unit so combining marks,
    /// ligatures and fallback fonts keep their original positioning.
    private static func drawMeasured(_ shaped: CTLine, in context: CGContext, line: DropEditTarget.Line) {
        for run in CTLineGetGlyphRuns(shaped) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            CTRunGetStringIndices(run, CFRange(), &indices)
            var shift: CGFloat = 0
            for i in indices.indices {
                if let x = line.origins[indices[i]], i == 0 || indices[i - 1] != indices[i] {
                    // AX often rounds the left edge out to a whole point.
                    // Preserve sub-pixel kerning until there is real drift.
                    let delta = x - line.rect.minX - positions[i].x
                    if abs(delta - shift) > 1.25 { shift = delta }
                }
                positions[i].x += shift
            }
            CTFontDrawGlyphs(font, glyphs, positions, count, context)
        }
    }

    /// Row and paragraph bounds do not establish where each letter starts.
    /// In that case both the moving ink and the final pass stay below the text.
    static func layers(stencil: Stencil, box: CGRect, lines: [CGRect],
                       reduced: Bool, finishing: Bool, scale: CGFloat = 2) -> [CALayer] {
        let base = CALayer()
        base.frame = CGRect(origin: .zero, size: box.size)
        base.isHidden = !stencil.measured || !stencil.hasBackground
        base.backgroundColor = stencil.background
        base.contents = stencil.mask
        let path = CGMutablePath()
        for rect in lines {
            path.addRect(CGRect(x: rect.minX - box.minX, y: box.maxY - rect.maxY,
                                width: rect.width, height: rect.height).insetBy(dx: -0.5, dy: -1).integral)
        }
        let clip = CAShapeLayer()
        clip.frame = base.bounds
        clip.path = path
        base.mask = clip
        let glow = effect(size: box.size, dark: stencil.dark, reduced: reduced,
                          finishing: finishing, underlined: !stencil.measured)
        let ink = CALayer()
        ink.frame = glow.bounds
        if stencil.measured {
            ink.contents = stencil.mask
        } else {
            ink.contentsScale = scale
            ink.sublayers = lines.enumerated().map { index, row in
                let nextTop = index + 1 < lines.count ? lines[index + 1].minY : nil
                return underline(for: row, in: box, nextTop: nextTop, scale: scale)
            }
        }
        glow.mask = ink
        return [base, glow]
    }
}
