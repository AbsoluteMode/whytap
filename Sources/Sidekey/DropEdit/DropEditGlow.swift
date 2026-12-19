import AppKit
import ScreenCaptureKit
import CoreText

/// The bitmap never leaves the Mac. The mask and backing image live only for this edit.
/// All input rects are top-left display coordinates in points.
struct DropEditStencil {
    let mask: CGImage
    let dark: Bool

    static func make(image: CGImage, frame: CGRect, lines: [CGRect]) -> Self? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, w * h <= 4_000_000, !frame.isEmpty else { return nil }
        var gray = [UInt8](repeating: 0, count: w * h)
        let rendered = gray.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard rendered else { return nil }
        var inkPixels = [UInt8](repeating: 0, count: w * h * 4)
        var covered = 0, dark = 0
        for line in lines {
            let rect = line.intersection(frame)
            guard !rect.isEmpty else { continue }
            let sx = CGFloat(w) / frame.width, sy = CGFloat(h) / frame.height
            let x0 = Int((rect.minX - frame.minX) * sx), x1 = min(w, Int(ceil((rect.maxX - frame.minX) * sx)))
            let y0 = Int((rect.minY - frame.minY) * sy), y1 = min(h, Int(ceil((rect.maxY - frame.minY) * sy)))
            let area = (x1 - x0) * (y1 - y0)
            guard area > 0 else { continue }
            var histogram = [Int](repeating: 0, count: 256)
            for y in y0..<y1 {
                for x in x0..<x1 { histogram[Int(gray[y * w + x])] += 1 }
            }
            func percentile(_ fraction: Double) -> Int {
                var total = 0
                for index in histogram.indices {
                    total += histogram[index]
                    if Double(total) >= fraction * Double(area) { return index }
                }
                return 255
            }
            let background = percentile(0.5)
            let sign = background < 128 ? 1 : -1
            let peak = (percentile(sign > 0 ? 0.99 : 0.01) - background) * sign
            guard peak > 30 else { continue }
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let i = y * w + x
                    let ink = (Int(gray[i]) - background) * sign - 5
                    inkPixels[i * 4 + 3] = UInt8(clamping: ink * 255 / (peak - 5))
                }
            }
            covered += area
            if sign > 0 { dark += area }
        }
        guard covered > 0, let data = CGDataProvider(data: Data(inkPixels) as CFData),
              let mask = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                 provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        return Self(mask: mask, dark: dark * 2 > covered)
    }
}

@MainActor
final class DropEditGlow {
    private var panel: NSPanel?
    private var capture: Task<Void, Never>?
    private var layout: Task<Void, Never>?

    func hide() {
        capture?.cancel()
        capture = nil
        panel?.orderOut(nil)
        panel = nil
        layout?.cancel()
        layout = nil
    }

    /// Begin on the letters immediately. With existing permission, refine
    /// the local rendering with a single crop of the target application.
    func show(_ target: DropEditTarget, finishing: Bool = false) {
        hide()
        layout = Task { [weak self] in
            let lines = await target.lineRects()
            guard !Task.isCancelled else { return }
            self?.present(target, lines: lines, finishing: finishing)
        }
    }

    private func present(_ target: DropEditTarget, lines layout: [DropEditTarget.Line], finishing: Bool) {
        guard let first = layout.first else { return }
        let lines = layout.map(\.rect)
        let box = lines.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -1, dy: -2).integral
        guard !box.isEmpty, box.width * box.height <= 1_000_000,
              let screen = NSScreen.screens.first(where: { CGDisplayBounds($0.displayIDForEdit).contains(box) }),
              let primary = NSScreen.screens.first, target.matches() else { return }
        let rect = CGRect(x: box.minX, y: primary.frame.maxY - box.maxY, width: box.width, height: box.height)
        let overlay = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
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
        host.wantsLayer = true
        overlay.contentView = host
        guard let root = host.layer else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let sample = NSRange(location: target.range.location + first.local.location, length: first.local.length)
        let style = target.field.attributes?(sample) ?? [:]
        if let typeset = Self.typeset(target.text, lines: layout, box: box, attributes: style),
           let stencil = DropEditStencil.make(image: typeset, frame: box, lines: lines) {
            root.sublayers = Self.layers(image: typeset, stencil: stencil, box: box, lines: lines,
                                         reduced: reduced, finishing: finishing)
        }
        panel = overlay
        overlay.orderFrontRegardless()
        guard CGPreflightScreenCaptureAccess() else { return }
        let id = screen.displayIDForEdit
        let pid = target.recipient.pid
        capture = Task { [weak self, weak root] in
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
                  !Task.isCancelled, let display = content.displays.first(where: { $0.displayID == id }),
                  let app = content.applications.first(where: { $0.processID == pid }), target.matches() else { return }
            let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = box.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            config.width = Int(box.width * CGFloat(filter.pointPixelScale))
            config.height = Int(box.height * CGFloat(filter.pointPixelScale))
            config.showsCursor = false
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                  !Task.isCancelled else { return }
            let stencil = await Task.detached(priority: .userInitiated) {
                DropEditStencil.make(image: image, frame: box, lines: lines)
            }.value
            guard !Task.isCancelled, let stencil, let root, self?.panel != nil, target.matches() else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            root.sublayers = Self.layers(image: image, stencil: stencil, box: box, lines: lines,
                                         reduced: reduced, finishing: finishing)
            CATransaction.commit()
        }
    }

    /// Rebuild the original lines from the confirmed fragment, even when
    /// Screen Recording is off. Only font and ink come from Accessibility.
    static func typeset(_ text: String, lines: [DropEditTarget.Line], box: CGRect,
                        attributes: [NSAttributedString.Key: Any]) -> CGImage? {
        guard let first = lines.first, !box.isEmpty, box.width * box.height <= 1_000_000,
              let context = CGContext(data: nil, width: Int(box.width * 2), height: Int(box.height * 2),
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: 2, y: 2)
        func color(_ key: String) -> NSColor? {
            guard let value = attributes[NSAttributedString.Key(key)] as CFTypeRef?,
                  CFGetTypeID(value) == CGColor.typeID else { return nil }
            return NSColor(cgColor: value as! CGColor)?.usingColorSpace(.sRGB)
        }
        let ink = color("AXForegroundColor") ?? NSColor.textColor.usingColorSpace(.sRGB) ?? .black
        let paper = color("AXBackgroundColor")
        let dark = ink.brightnessComponent > 0.6
        let fallback = dark ? NSColor(white: 0.13, alpha: 1) : .white
        let background = paper.flatMap { $0.alphaComponent == 1 ? $0 : nil } ?? fallback
        context.setFillColor(background.cgColor)
        context.fill(CGRect(origin: .zero, size: box.size))
        let info = attributes[NSAttributedString.Key("AXFont")] as? [String: Any]
        let size = (info?["AXFontSize"] as? NSNumber)?.doubleValue ?? first.rect.height * 0.82
        guard size.isFinite, size > 0, size < 512 else { return nil }
        let font = (info?["AXFontName"] as? String).flatMap {
            $0.hasPrefix(".") ? nil : NSFont(name: $0, size: size)
        } ?? NSFont.systemFont(ofSize: size)
        for line in lines {
            let string = (text as NSString).substring(with: line.local)
            let run = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: ink])
            let glyphs = CTLineCreateWithAttributedString(run)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let width = CTLineGetTypographicBounds(glyphs, &ascent, &descent, nil)
            guard width > 0, ascent + descent > 0 else { continue }
            let rect = line.rect
            context.saveGState()
            context.translateBy(x: rect.minX - box.minX, y: box.maxY - rect.midY)
            context.scaleBy(x: rect.width / width, y: min(1, rect.height / (ascent + descent)))
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: 0, y: (descent - ascent) / 2)
            CTLineDraw(glyphs, context)
            context.restoreGState()
        }
        return context.makeImage()
    }

    /// The lower layer is opaque only over the original lines. It hides
    /// the editor's transient selection while the upper layer colors the ink.
    static func layers(image: CGImage, stencil: DropEditStencil, box: CGRect, lines: [CGRect],
                       reduced: Bool, finishing: Bool) -> [CALayer] {
        let base = CALayer()
        base.frame = CGRect(origin: .zero, size: box.size)
        base.contents = image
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
        let colors = palette.enumerated().map { i, rgb in
            NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: i == 0 || i == 8 ? 0 : 1).cgColor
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
        base.opacity = reduced ? 0.93 : 0.76
        if !reduced {
            let wave = gradient()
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

private extension NSScreen {
    var displayIDForEdit: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
