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
    private var placement: (source: DropEditTarget, bounds: CGRect?)?

    func refreshIfMoved(_ target: DropEditTarget) {
        if let placement, placement.source.trackingBounds != placement.bounds { show(target) }
    }

    func hide() {
        layout?.cancel()
        layout = nil
        placement = nil
        selectionCover = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func show(_ target: DropEditTarget, finishing: Bool = false) {
        hide()
        layout = Task { [weak self] in
            // A web editor can publish text before its layout. A stale pass must
            // never cover a different part of the editor, even during a scroll.
            for delay in [0, 35, 90] {
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                }
                guard !Task.isCancelled, target.matches() else { return }
                let source = target.forDisplay()
                let anchor = source.trackingBounds
                let lines = await source.lineRects()
                guard !Task.isCancelled else { return }
                guard !lines.isEmpty, anchor == source.trackingBounds else { continue }
                self?.placement = (source, anchor)
                self?.present(target, lines: lines, finishing: finishing)
                return
            }
            self?.placement = (target, target.trackingBounds)
            Self.log.info("No stable letter geometry")
        }
    }

    func waitForLayout() async {
        await layout?.value
    }

    /// If the host did not report its background, keep the space between
    /// letters transparent until the instant its selection needs hiding.
    func coverSelection() {
        guard let selectionCover, selectionCover.isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selectionCover.isHidden = false
        CATransaction.commit()
        CATransaction.flush()
    }

    private func present(_ target: DropEditTarget, lines: [DropEditTarget.Line], finishing: Bool) {
        let rects = lines.map(\.rect)
        var box = rects.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -1, dy: -2).integral
        if let frame = target.field.frame?(), !frame.isEmpty {
            box = box.intersection(frame.integral)
        }
        guard !box.isEmpty, box.width * box.height <= 1_000_000,
              let primary = NSScreen.screens.first else {
            Self.log.info("Edit has no usable visible bounds")
            return
        }
        guard target.matches() else { return }
        let rect = CGRect(x: box.minX, y: primary.frame.maxY - box.maxY, width: box.width, height: box.height)
        guard NSScreen.screens.contains(where: { $0.frame.intersects(rect) }) else {
            Self.log.info("Edit outside visible displays")
            return
        }
        let style = target.field.attributes?(target.range)
        guard let stencil = Self.typeset(target.text, lines: lines, box: box, style: style) else {
            Self.log.info("Edit typesetting unavailable")
            return
        }
        guard target.matches() else { return }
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
        let host = NSView(frame: CGRect(origin: .zero, size: box.size))
        let root = CALayer()
        root.frame = host.bounds
        root.sublayers = Self.layers(stencil: stencil, box: box, lines: rects,
                                     reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                                     finishing: finishing)
        selectionCover = root.sublayers?.first
        host.layer = root
        host.wantsLayer = true
        overlay.contentView = host
        panel = overlay
        overlay.orderFrontRegardless()
        overlay.displayIfNeeded()
        Self.log.info("Edit overlay visible=\(overlay.isVisible) measured=\(lines[0].origins.isEmpty == false)")
    }

    struct Stencil {
        let mask: CGImage
        let background: CGColor
        let dark: Bool
        let hasBackground: Bool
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
                .font: NSFont.systemFont(ofSize: line.pointSize ?? min(512, line.rect.height * 0.82)),
                .foregroundColor: ink
            ])
            source?.enumerateAttribute(NSAttributedString.Key("AXFont"), in: line.local) { value, span, _ in
                guard let info = value as? [String: Any], let size = (info["AXFontSize"] as? NSNumber)?.doubleValue,
                      size.isFinite, size > 0, size < 512 else { return }
                let font = (info["AXFontName"] as? String).flatMap {
                    $0.hasPrefix(".") ? nil : NSFont(name: $0, size: size)
                } ?? NSFont.systemFont(ofSize: size)
                run.addAttribute(.font, value: font,
                                 range: NSRange(location: span.location - line.local.location, length: span.length))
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
                       hasBackground: paper?.alphaComponent == 1)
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

    /// The lower layer is opaque only over the original lines. It hides
    /// the editor's transient selection while the upper layer colors the ink.
    static func layers(stencil: Stencil, box: CGRect, lines: [CGRect],
                       reduced: Bool, finishing: Bool) -> [CALayer] {
        let base = CALayer()
        base.frame = CGRect(origin: .zero, size: box.size)
        base.isHidden = !stencil.hasBackground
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
        let glow = effect(size: box.size, dark: stencil.dark, reduced: reduced, finishing: finishing)
        let ink = CALayer()
        ink.frame = glow.bounds
        ink.contents = stencil.mask
        glow.mask = ink
        return [base, glow]
    }

    static func effect(size: CGSize, dark: Bool, reduced: Bool, finishing: Bool) -> CALayer {
        let palette = dark
            ? [0xcb9aff, 0xf396d4, 0xc69bff, 0x8d99ff, 0x70d6ff, 0xd7feff, 0x7adeff, 0x909dff, 0xb19aff]
            : [0xba37b0, 0xd12c79, 0xa41bc4, 0x6530ef, 0x245af8, 0x039fac, 0x126ecc, 0x7045ed, 0x5f54e3]
        let colors = palette.map { rgb in
            NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1).cgColor
        }
        let layer = CALayer()
        layer.frame = CGRect(origin: .zero, size: size)
        layer.masksToBounds = true
        func gradient() -> CAGradientLayer {
            let g = CAGradientLayer()
            g.frame = layer.bounds
            g.colors = colors
            g.locations = [0, 0.16, 0.31, 0.43, 0.55, 0.625, 0.70, 0.81, 1]
            g.startPoint = CGPoint(x: 0, y: 0.6)
            g.endPoint = CGPoint(x: 1, y: 0.4)
            layer.addSublayer(g)
            return g
        }
        let base = gradient()
        base.opacity = reduced ? 0.93 : 0.88
        if !reduced {
            let wave = gradient()
            wave.colors = colors.enumerated().map { i, color in
                i == 0 || i == colors.count - 1 ? color.copy(alpha: 0) ?? color : color
            }
            let sweep = CABasicAnimation(keyPath: "transform.translation.x")
            sweep.fromValue = -size.width
            sweep.toValue = size.width
            sweep.duration = finishing ? 1.05 : 1.68
            sweep.repeatCount = .infinity
            wave.add(sweep, forKey: "sweep")
        }
        return layer
    }
}
