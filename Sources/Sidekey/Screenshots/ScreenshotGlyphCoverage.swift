import CoreGraphics
import Foundation

/// Fast path for dense text on a flat background. Inspect original pixels, before
/// OCR color conversion. Even one differing pixel in a gap requires the normal
/// glyph pass on the unmodified OCR input.
enum ScreenshotGlyphCoverage {
    static func canSkipContours(in image: CGImage, boxes: [CGRect]) throws -> Bool {
        let width = image.width, height = image.height
        guard boxes.count >= 32, width * height >= 1_000_000,
              image.bitsPerPixel == 32, image.bitsPerComponent == 8,
              image.colorSpace?.model == .rgb, image.decode == nil,
              image.bytesPerRow == width * 4, let data = image.dataProvider?.data,
              CFDataGetLength(data) == image.bytesPerRow * height,
              let pixels = CFDataGetBytePtr(data) else { return false }

        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        var spanBudget = 64 * height
        var rows = [[Range<Int>]](repeating: [], count: height)
        for box in boxes.sorted(by: { $0.minX < $1.minX }) {
            let rect = CGRect(x: box.minX * bounds.width, y: box.minY * bounds.height,
                              width: box.width * bounds.width, height: box.height * bounds.height)
            // Only count pixels wholly inside the detector's 2 px exclusion.
            // The renderer adds 3 px and rounds by at most 3 px. Even a corner
            // is covered (hypot(2, 2) < 3), unless clipping moves that corner.
            guard bounds.contains(rect.insetBy(dx: -3, dy: -3)), !rect.isEmpty else { continue }
            let span = Int(ceil(rect.minX - 2))..<Int(floor(rect.maxX + 2))
            let lines = Int(ceil(rect.minY - 2))..<Int(floor(rect.maxY + 2))
            spanBudget -= lines.count
            guard spanBudget >= 0 else { return false }
            for y in lines {
                rows[height - 1 - y].append(span)
            }
        }
        return try withExtendedLifetime(data) {
            for y in rows.indices {
                if y.isMultiple(of: 128) { try Task.checkCancellation() }
                let row = pixels + y * image.bytesPerRow
                var start = 0
                func uniform(until end: Int) -> Bool {
                    guard end > start else { return true }
                    let gap = row + start * 4
                    // Equal to the first image pixel, then equal to itself shifted one pixel.
                    return memcmp(gap, pixels, 4) == 0 && memcmp(gap, gap + 4, (end - start - 1) * 4) == 0
                }
                for span in rows[y] {
                    guard uniform(until: span.lowerBound) else { return false }
                    start = max(start, span.upperBound)
                }
                guard uniform(until: width) else { return false }
            }
            return true
        }
    }
}
