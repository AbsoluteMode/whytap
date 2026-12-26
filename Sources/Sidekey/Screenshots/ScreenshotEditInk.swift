import AppKit

/// A frozen copy of just the visible Edit decoration. The original panel is
/// never made shareable, even for a single frame.
// WHY: docs/decisions/2026-12-26-shot-capture.md
struct ScreenshotEditInk {
    let frame: CGRect
    let image: CGImage

    @MainActor
    static func isEditPanel(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue == "DropEditGlow" && window is NSPanel
    }

    @MainActor
    static func capture(in windows: [NSWindow], protected: Bool) -> Self? {
        guard !protected,
              let panel = windows.first(where: { isEditPanel($0) && $0.isVisible && $0.isOnActiveSpace }),
              panel.alphaValue > 0,
              let layer = panel.contentView?.layer, let id = CGWindowID(exactly: panel.windowNumber),
              let top = NSScreen.screens.first?.frame.maxY,
              let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements], id)
                as? [[String: Any]] else { return nil }

        // WindowServer gives top-down screen coordinates. Clear covered areas
        // conservatively, including translucent windows with rectangular bounds.
        var covered: [CGRect] = []
        for window in above {
            guard (window[kCGWindowAlpha as String] as? CGFloat ?? 1) > 0.01,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  var rect = CGRect(dictionaryRepresentation: bounds) else { continue }
            rect.origin.y = top - rect.maxY
            if rect.intersects(panel.frame) { covered.append(rect) }
        }
        return render(layer: layer.presentation() ?? layer, frame: panel.frame,
                      scale: panel.backingScaleFactor, alpha: panel.alphaValue, covered: covered)
    }

    @MainActor
    static func render(layer: CALayer, frame: CGRect, scale: CGFloat, alpha: CGFloat, covered: [CGRect]) -> Self? {
        guard !frame.isEmpty, !covered.contains(where: { $0.contains(frame) }),
              let context = CGContext(data: nil, width: Int(ceil(frame.width * scale)), height: Int(ceil(frame.height * scale)),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setAlpha(alpha)
        layer.render(in: context)
        for rect in covered {
            context.clear(rect.offsetBy(dx: -frame.minX, dy: -frame.minY))
        }
        guard let image = context.makeImage() else { return nil }
        return Self(frame: frame, image: image)
    }

    /// Only displays touched by the decoration need a second bitmap.
    nonisolated func applying(to source: CGImage, screen: CGRect) async throws -> CGImage {
        guard frame.intersects(screen) else { return source }
        guard let context = CGContext(data: nil, width: source.width, height: source.height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: source.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw ScreenshotImageError.rendering }
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        context.scaleBy(x: CGFloat(source.width) / screen.width, y: CGFloat(source.height) / screen.height)
        context.draw(image, in: frame.offsetBy(dx: -screen.minX, dy: -screen.minY))
        guard let result = context.makeImage() else { throw ScreenshotImageError.rendering }
        return result
    }
}
