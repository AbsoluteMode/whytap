import CoreGraphics
import Foundation

/// One serial capture session. Keep only the accepted crop and the strips
/// above it. A failed match never moves the reference frame.
final class ScreenshotScrollStitcher {
    enum Update: Equatable { case appended, unchanged, noMatch, limit }

    private static let maxRows = 32_768
    private static let maxPixels = 48_000_000
    private static let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    private let width: Int
    private let height: Int
    private let space: CGColorSpace
    private var current: [UInt32]
    private var firstRow = 0
    private var strips: [[UInt32]] = []
    private(set) var pixelHeight: Int

    init(first: CGImage) throws {
        guard first.height <= Self.maxRows, first.width > 0, first.height > 0,
              first.width <= Self.maxPixels / first.height else { throw ScreenshotImageError.rendering }
        width = first.width
        height = first.height
        pixelHeight = height
        space = first.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        current = try Self.pixels(first, space: space)
    }

    func append(_ image: CGImage) throws -> Update {
        try Task.checkCancellation()
        guard image.width == width, image.height == height else { return .noMatch }
        let next = try Self.pixels(image, space: space)
        guard next != current else { return .unchanged }
        guard let match = try alignment(with: next) else { return .noMatch }
        let newHeight = pixelHeight + match.offset
        guard newHeight <= min(Self.maxRows, Self.maxPixels / width) else { return .limit }

        // Cut inside the moving content. The header comes from the first
        // frame, the footer from the last. Never repeat either at a join.
        let seam = max(firstRow - match.offset, match.midpoint)
        let end = seam + match.offset
        guard seam <= match.last, end <= height else { return .noMatch }
        try Task.checkCancellation()
        if end > firstRow { strips.append(Array(current[firstRow * width ..< end * width])) }
        current = next
        firstRow = seam
        pixelHeight = newHeight
        return .appended
    }

    func finish() throws -> CGImage {
        try Task.checkCancellation()
        guard let context = CGContext(data: nil, width: width, height: pixelHeight, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space, bitmapInfo: Self.format),
              var destination = context.data else { throw ScreenshotImageError.rendering }
        for strip in strips {
            try Task.checkCancellation()
            strip.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress { destination.copyMemory(from: base, byteCount: bytes.count) }
                destination += bytes.count
            }
        }
        current.withUnsafeBytes { bytes in
            let skip = firstRow * width * 4
            if let base = bytes.baseAddress {
                destination.copyMemory(from: base + skip, byteCount: bytes.count - skip)
            }
        }
        guard let output = context.makeImage() else { throw ScreenshotImageError.rendering }
        return output
    }

    // A CGImage crop can retain its whole display. Make an independent,
    // tightly packed copy in a common color space, with row zero at the top.
    private static func pixels(_ image: CGImage, space: CGColorSpace) throws -> [UInt32] {
        try [UInt32](unsafeUninitializedCapacity: image.width * image.height) { buffer, count in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                          bitmapInfo: format) else { throw ScreenshotImageError.rendering }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            count = buffer.count
        }
    }

    private struct Vote {
        var count = 0
        var first = Int.max
        var last = 0
        var midpoint: Int { first + (last - first) / 2 }
        var offset = 0

        mutating func record(old: Int, new: Int) {
            offset = old - new
            count += 1
            first = min(first, new)
            last = max(last, new)
        }
    }

    /// Index unique horizontal fragments independently, so fixed sidebars,
    /// blank rows and repeating list separators do not vote for a false offset.
    /// The second key describes vertical edges and tolerates color noise.
    private func landmarks(_ pixels: [UInt32], columns: ArraySlice<Int>) -> [UInt64: Int] {
        var positions = [UInt64: Int](minimumCapacity: height * 2)
        for y in 1..<height {
            var color: UInt64 = 0
            var edges: UInt64 = 0
            for x in columns {
                let i = y * width + x
                let pixel = pixels[i]
                color = (color &* 16_777_619) ^ UInt64(pixel & 0x00ff_ffff)
                let delta = Int((pixel >> 8) & 255) - Int((pixels[i - width] >> 8) & 255)
                edges = (edges << 2) | (delta > 24 ? 1 : (delta < -24 ? 2 : 0))
            }
            let key = color | (1 << 63)
            if positions.updateValue(y, forKey: key) != nil { positions[key] = -1 }
            if edges != 0, positions.updateValue(y, forKey: edges) != nil { positions[edges] = -1 }
        }
        return positions
    }

    private func alignment(with next: [UInt32]) throws -> Vote? {
        guard height >= 8 else { return nil }
        let margin = min(20, width / 40)
        let span = width - 2 * margin
        let samples = min(span, 192)
        let columns = (0..<samples).map { margin + ($0 * span + span / 2) / samples }
        var votes = [Vote](repeating: Vote(), count: 2 * height)
        for start in stride(from: 0, to: samples, by: 24) {
            try Task.checkCancellation()
            let band = columns[start ..< min(start + 24, samples)]
            let old = landmarks(current, columns: band)
            let new = landmarks(next, columns: band)
            for (key, y) in new where y >= 0 {
                guard let previous = old[key], previous >= 0, previous != y else { continue }
                votes[height + previous - y].record(old: previous, new: y)
            }
        }

        guard let best = votes.max(by: { $0.count < $1.count }),
              best.count >= 3, best.offset > 0, height - best.offset >= max(5, height / 6),
              best.last - best.first >= min(16, height / 10),
              !votes.contains(where: { $0.offset != best.offset && $0.count * 3 >= best.count * 2 }) else { return nil }

        // A shared title or floating button may move over unrelated content.
        // Verify the entire changed viewport, including rows with no distinctive
        // landmarks. Stationary headers and footers do not extend its bounds.
        func changed(_ y: Int) -> Bool {
            let start = y * width
            return columns.contains { x in
                Self.difference(current[start + x], next[start + x]) > 16
            }
        }
        guard let top = (0..<height).first(where: changed),
              let bottom = (0..<height).last(where: changed),
              bottom - top - best.offset >= min(16, height / 10) else { return nil }

        // Stationary pixels and whitespace cannot improve the confidence score.
        let step = best.offset * width
        var evidence = 0, mismatches = 0
        for y in top...(bottom - best.offset) {
            let start = y * width
            for x in columns {
                let i = start + x
                guard Self.difference(current[i], next[i]) > 16 else { continue }
                evidence += 1
                if Self.difference(current[i + step], next[i]) > 28 { mismatches += 1 }
            }
        }
        guard evidence >= 4, mismatches * 5 <= evidence else { return nil }
        return best
    }

    private static func difference(_ a: UInt32, _ b: UInt32) -> Int {
        max(abs(Int(a & 255) - Int(b & 255)),
            abs(Int((a >> 8) & 255) - Int((b >> 8) & 255)),
            abs(Int((a >> 16) & 255) - Int((b >> 16) & 255)))
    }
}
