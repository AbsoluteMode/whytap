import AppKit

extension DropEditGlow {
    private static let shortInkWidth: CGFloat = 235
    private static let inkRest: CFTimeInterval = 0.33
    static let inkFadeDuration: CFTimeInterval = 0.24

    static func inkDuration(width: CGFloat, finishing: Bool) -> CFTimeInterval {
        let short = width < shortInkWidth
        if finishing { return short ? 0.47 : 0.74 }
        return (short ? 1.32 : 2.54) + inkRest
    }

    static func inkFadeDelay(width: CGFloat, reduced: Bool) -> CFTimeInterval {
        reduced ? 0.41 : inkDuration(width: width, finishing: true) - 0.055
    }

    static func underlineLayer(box: CGRect, lines: [CGRect], reduced: Bool, finishing: Bool,
                               scale: CGFloat = 2) -> CALayer {
        let glow = effect(size: box.size, reduced: reduced, finishing: finishing)
        let mask = CALayer()
        mask.frame = glow.bounds
        mask.contentsScale = scale
        mask.sublayers = lines.enumerated().map { index, row in
            let nextTop = index + 1 < lines.count ? lines[index + 1].minY : nil
            return underline(for: row, in: box, nextTop: nextTop, scale: scale)
        }
        glow.mask = mask
        return glow
    }

    /// AX rows run down from the top of the screen. The panel's layer runs up
    /// from its bottom edge. Keep clipping on the parent so scrolling a row
    /// offscreen cannot pin its underline to the edge of the editor.
    static func underline(for row: CGRect, in box: CGRect, nextTop: CGFloat?, scale: CGFloat) -> CAGradientLayer {
        // A clipped last row can leave just half a point below a descender.
        // Thin the stroke before moving it into the editor's last ink pixel.
        let space = max(0, min(nextTop ?? box.maxY, box.maxY) - row.maxY)
        let bottom = floor((row.maxY + min(2, space)) * scale) / scale
        let available = (floor(space * scale) + 1) / scale
        let thickness = min(scale > 1 ? 1.5 : 2, max(1, available))
        let line = CAGradientLayer()
        line.contentsScale = scale
        line.frame = CGRect(x: row.minX - box.minX, y: box.maxY - bottom,
                            width: row.width, height: thickness)
        line.startPoint = CGPoint(x: 0, y: 0.5)
        line.endPoint = CGPoint(x: 1, y: 0.5)
        let edge = NSColor(white: 1, alpha: 0).cgColor
        let body = NSColor.white.cgColor
        line.colors = [edge, body, body, edge]
        let taper = min(0.06, 14 / max(1, row.width))
        line.locations = [0, NSNumber(value: taper), NSNumber(value: 1 - taper), 1]
        return line
    }

    /// Keep a full-strength gradient under one moving reflection. Shearing
    /// the horizontal gradients leaves the angle in points constant across wraps.
    static func effect(size: CGSize, reduced: Bool, finishing: Bool) -> CALayer {
        let layer = CALayer()
        layer.frame = CGRect(origin: .zero, size: size)
        layer.masksToBounds = true
        // Chromium can omit both AX colors. A narrow stroke needs a midtone
        // that survives on either paper, independent of the app appearance.
        let palette = [0x9664f7, 0x8752fa, 0x80e5ff, 0x04b9e2, 0x159bde]
        func color(_ index: Int, alpha: CGFloat = 1) -> CGColor {
            let rgb = palette[index]
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: alpha).cgColor
        }
        func gradient(width: CGFloat, slope: CGFloat, colors: [CGColor]) -> CAGradientLayer {
            let stripe = CAGradientLayer()
            stripe.bounds = CGRect(x: 0, y: 0, width: width, height: size.height)
            stripe.position = CGPoint(x: size.width / 2, y: size.height / 2)
            stripe.startPoint = CGPoint(x: 0, y: 0.5)
            stripe.endPoint = CGPoint(x: 1, y: 0.5)
            stripe.colors = colors
            stripe.setAffineTransform(CGAffineTransform(a: 1, b: 0, c: slope, d: 1, tx: 0, ty: 0))
            layer.addSublayer(stripe)
            return stripe
        }
        let tilt = tan(CGFloat.pi * 11 / 180)
        let base = [color(0), NSColor(srgbRed: 0.33, green: 0.47, blue: 0.98, alpha: 1).cgColor, color(4)]
        _ = gradient(width: size.width + size.height * tilt, slope: tilt, colors: base)
        guard !reduced else { return layer }

        let band = size.width < shortInkWidth ? max(48, size.width * 0.52) : min(255, size.width * 0.65)
        let slope = tan(CGFloat.pi / 18)
        let wave = gradient(width: band * 1.12, slope: slope, colors: [
            color(0, alpha: 0), color(1, alpha: 151 / 255), color(1), color(2),
            color(3), color(3, alpha: 136 / 255), color(4, alpha: 0)
        ])
        wave.locations = [0, 24, 44, 56, 68, 88, 112].map { NSNumber(value: Double($0) / 112) }
        // Park both ends entirely outside the mask so the repeat has no seam.
        let margin = (wave.bounds.width + size.height * slope) / 2
        let end = size.width + margin
        wave.position.x = end
        let sweep = CAKeyframeAnimation(keyPath: "position.x")
        sweep.duration = inkDuration(width: size.width, finishing: finishing)
        if finishing {
            sweep.values = [-margin, end]
            sweep.timingFunctions = [CAMediaTimingFunction(controlPoints: 1/3, 1.52/3, 2/3, 1 - 0.74/3)]
        } else {
            sweep.values = [-margin, end, end]
            sweep.keyTimes = [0, NSNumber(value: 1 - inkRest / sweep.duration), 1]
            sweep.timingFunctions = [CAMediaTimingFunction(controlPoints: 1/3, 0.7/3, 2/3, 1 - 0.7/3),
                                     CAMediaTimingFunction(name: .linear)]
            sweep.repeatCount = .infinity
        }
        wave.add(sweep, forKey: "sweep")
        return layer
    }
}
