import AppKit

enum AgentShotRenderer {
    static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func render(source: AgentShotSource, state: AgentShot.State) async throws -> CGImage {
        try Task.checkCancellation()
        if state.marks.isEmpty, state.crop == source.bounds { return source.image }
        let pixels = CGSize(width: source.image.width, height: source.image.height)
        let crop = ScreenshotGeometry.pixelRect(state.crop, size: source.size, pixels: pixels)
        guard !crop.isNull, !crop.isEmpty, let clipped = source.image.cropping(to: crop),
              let context = bitmap(clipped.width, clipped.height) else { throw ScreenshotImageError.rendering }
        context.draw(clipped, in: CGRect(x: 0, y: 0, width: clipped.width, height: clipped.height))
        context.translateBy(x: -crop.minX, y: -(pixels.height - crop.maxY))
        context.scaleBy(x: source.scale, y: source.scale)
        for mark in state.marks where mark.kind != "redact" {
            try Task.checkCancellation()
            try draw(mark, context: context, bounds: source.bounds)
        }
        // Finish with opaque rectangles snapped outwards to full pixels,
        // regardless of the other marks, backing scale or crop origin.
        context.setShouldAntialias(false)
        context.setBlendMode(.copy)
        context.setAlpha(1)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for mark in state.marks where mark.kind == "redact" {
            for region in mark.regions {
                context.fill(context.convertToUserSpace(context.convertToDeviceSpace(region).integral))
            }
        }
        guard let result = context.makeImage() else { throw ScreenshotImageError.rendering }
        return result
    }

    private static func draw(_ mark: AgentShot.Mark, context: CGContext, bounds: CGRect) throws {
        let color: NSColor
        switch mark.color {
        case "red": color = .systemRed
        case "yellow": color = .systemYellow
        case "orange": color = .systemOrange
        case "green": color = .systemGreen
        case "blue": color = .systemBlue
        case "purple": color = .systemPurple
        case "white": color = .white
        case "black": color = .black
        default: throw AgentWorkError.invalid
        }
        let width = CGFloat(mark.width)
        if mark.kind == "highlight" {
            context.saveGState()
            context.setFillColor(color.withAlphaComponent(0.38).cgColor)
            mark.regions.forEach { context.fill($0) }
            context.restoreGState()
            return
        }
        let tool = mark.kind == "underline" ? ScreenshotTool.pen : ScreenshotTool(rawValue: mark.kind)
        guard let tool else { throw AgentWorkError.invalid }
        var paths: [[CGPoint]] = mark.regions.map { rect in
            let end = CGPoint(x: rect.maxX, y: mark.kind == "underline" ? rect.minY : rect.maxY)
            return [rect.origin, end]
        }
        if paths.isEmpty { paths = [mark.points] }
        for path in paths {
            var annotation = ScreenshotAnnotation(tool: tool, points: path, color: color, width: width, text: mark.text)
            if tool == .text, let anchor = path.first {
                annotation.textWidth = max(1, bounds.maxX - anchor.x)
                let height = ScreenshotTextLayout.size(annotation).height
                annotation.points[0].y = max(bounds.minY, anchor.y - height)
            }
            ScreenshotRenderer.draw(annotation, in: context, bounds: bounds)
        }
    }
}
