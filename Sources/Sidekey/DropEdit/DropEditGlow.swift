import AppKit
import ScreenCaptureKit

/// The bitmap never leaves the Mac. Only the alpha stencil survives capture.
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

    /// Show a thin glint immediately. With existing permission, replace it
    /// with the moving ink mask as soon as the single cropped frame arrives.
    func show(_ target: DropEditTarget, finishing: Bool = false) {
        hide()
        layout = Task { [weak self] in
            let lines = await target.lineRects()
            guard !Task.isCancelled else { return }
            self?.present(target, lines: lines, finishing: finishing)
        }
    }

    private func present(_ target: DropEditTarget, lines: [CGRect], finishing: Bool) {
        let box = lines.reduce(CGRect.null) { $0.union($1) }.integral
        guard !box.isEmpty, box.width * box.height <= 1_000_000,
              let screen = NSScreen.screens.first(where: { CGDisplayBounds($0.displayIDForEdit).contains(box) }),
              let primary = NSScreen.screens.first, target.matches() else { return }
        let rect = CGRect(x: box.minX, y: primary.frame.maxY - box.maxY, width: box.width, height: box.height)
        let overlay = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        overlay.isOpaque = false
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
        let underline = CAShapeLayer()
        let path = CGMutablePath()
        for line in lines {
            path.addRoundedRect(in: CGRect(x: line.minX - box.minX, y: box.maxY - line.maxY,
                                           width: line.width, height: 2), cornerWidth: 1, cornerHeight: 1)
        }
        underline.path = path
        underline.frame = host.bounds
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let effect = Self.effect(size: box.size, dark: true, reduced: reduced, finishing: finishing)
        effect.mask = underline
        root.addSublayer(effect)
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
            let glow = Self.effect(size: box.size, dark: stencil.dark, reduced: reduced, finishing: finishing)
            let mask = CALayer()
            mask.frame = glow.bounds
            mask.contents = stencil.mask
            glow.mask = mask
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            root.sublayers = [glow]
            CATransaction.commit()
        }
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
        base.opacity = reduced ? 0.93 : 0.46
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
