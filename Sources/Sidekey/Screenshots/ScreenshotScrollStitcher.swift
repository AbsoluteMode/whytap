import CoreGraphics
import Foundation

/// Coordinates are relative to the first frame. Keep the last accepted viewport
/// for alignment, even when the user retraces a previously captured region.
final class ScreenshotScrollStitcher {
    enum Update: Equatable { case appended, unchanged, noMatch, limit }
    private enum Axis { case vertical, horizontal }

    private static let maxLength = 32_768
    private static let maxPixels = 48_000_000
    private static let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    private let width: Int
    private let height: Int
    private let space: CGColorSpace
    private var current: [UInt32]
    private var axis: Axis?
    private var position = 0
    private var coverage = 0..<0
    private var bands: [Int: [UInt32]] = [:]

    var pixelHeight: Int { axis == .vertical ? coverage.count : height }
    var pixelWidth: Int { axis == .horizontal ? coverage.count : width }

    init(first: CGImage) throws {
        guard first.width > 0, first.height > 0, max(first.width, first.height) <= Self.maxLength,
              first.width <= Self.maxPixels / first.height else { throw ScreenshotImageError.rendering }
        width = first.width
        height = first.height
        space = first.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        current = try Self.pixels(first, space: space)
    }

    func append(_ image: CGImage) throws -> Update {
        try Task.checkCancellation()
        guard image.width == width, image.height == height else { return .noMatch }
        let next = try Self.pixels(image, space: space)
        guard next != current else { return .unchanged }

        // Detect actual pixel movement, independent of natural scrolling,
        // scrollbar drags, Shift-wheel translation or trackpad jitter.
        let direction: Axis
        let match: Vote
        if let axis {
            guard let vote = try alignment(current: current, next: next, axis: axis) else { return .noMatch }
            (direction, match) = (axis, vote)
        } else {
            let vertical = try alignment(current: current, next: next, axis: .vertical)
            let horizontal = try alignment(current: current, next: next, axis: .horizontal)
            switch (vertical, horizontal) {
            case (let vote?, nil): (direction, match) = (.vertical, vote)
            case (nil, let vote?): (direction, match) = (.horizontal, vote)
            default: return .noMatch
            }
        }

        let length = direction == .vertical ? height : width
        let across = direction == .vertical ? width : height
        let previous = axis == nil ? 0..<length : coverage
        let start = position + match.offset
        let end = start + length
        let expanded = min(start, previous.lowerBound)..<max(end, previous.upperBound)
        guard expanded.count <= min(Self.maxLength, Self.maxPixels / across) else { return .limit }
        try Task.checkCancellation()
        if expanded != previous {
            // Join inside moving content. Only the extreme frames contribute
            // their respective fixed header/footer or left/right column.
            let seam = start + match.midpoint
            let atFront = start < previous.lowerBound
            if axis == nil {
                axis = direction
                store(current, origin: 0, range: atFront ? seam..<length : 0..<seam)
            }
            store(next, origin: start, range: atFront ? start..<seam : seam..<end)
            coverage = expanded
        }
        position = start
        current = next
        return expanded == previous ? .unchanged : .appended
    }

    // Fixed-size bands allow linear growth at either edge without copying the
    // full document on every step. Each edge wastes less than one band.
    private static let bandLength = 128

    private func store(_ pixels: [UInt32], origin: Int, range: Range<Int>) {
        let length = Self.bandLength
        let vertical = axis == .vertical
        let count = length * (vertical ? width : height)
        pixels.withUnsafeBytes { bytes in
            guard let source = bytes.baseAddress else { return }
            var cursor = range.lowerBound
            while cursor < range.upperBound {
                // Round down to the start of the band, including negative positions.
                let base = cursor & ~(length - 1)
                let end = min(base + length, range.upperBound)
                bands[base, default: Array(repeating: 0, count: count)].withUnsafeMutableBytes { band in
                    guard let destination = band.baseAddress else { return }
                    copy(from: source, sourceWidth: width, sourceOffset: cursor - origin,
                         to: destination, destinationWidth: vertical ? width : length,
                         destinationOffset: cursor - base, length: end - cursor)
                }
                cursor = end
            }
        }
    }

    private func copy(from src: UnsafeRawPointer, sourceWidth: Int, sourceOffset: Int,
                      to dst: UnsafeMutableRawPointer, destinationWidth: Int, destinationOffset: Int,
                      length: Int) {
        if axis == .vertical {
            (dst + destinationOffset * width * 4).copyMemory(from: src + sourceOffset * width * 4, byteCount: length * width * 4)
        } else {
            for row in 0..<height {
                (dst + (row * destinationWidth + destinationOffset) * 4).copyMemory(
                    from: src + (row * sourceWidth + sourceOffset) * 4, byteCount: length * 4)
            }
        }
    }

    func finish() throws -> CGImage {
        try Task.checkCancellation()
        guard let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
                                      bytesPerRow: pixelWidth * 4, space: space, bitmapInfo: Self.format),
              let destination = context.data else { throw ScreenshotImageError.rendering }
        if axis == nil {
            current.withUnsafeBytes { bytes in
                if let source = bytes.baseAddress { destination.copyMemory(from: source, byteCount: bytes.count) }
            }
        }
        for (base, band) in bands {
            try Task.checkCancellation()
            let start = max(base, coverage.lowerBound)
            let end = min(base + Self.bandLength, coverage.upperBound)
            band.withUnsafeBytes { bytes in
                guard let source = bytes.baseAddress else { return }
                copy(from: source, sourceWidth: axis == .vertical ? width : Self.bandLength, sourceOffset: start - base,
                     to: destination, destinationWidth: pixelWidth, destinationOffset: start - coverage.lowerBound, length: end - start)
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

    /// Index fragments across the direction of travel. Fixed sidebars,
    /// blank rows and repeating list separators do not vote for a false offset.
    /// The second key describes edges and tolerates color noise.
    private func landmarks(_ pixels: [UInt32], columns: ArraySlice<Int>, height: Int, step: Int) -> [UInt64: Int] {
        var positions = [UInt64: Int](minimumCapacity: height * 2)
        var previous = [UInt64](repeating: 0, count: 32)
        for y in 1..<height {
            var color: UInt64 = 0
            var edges: UInt64 = 0
            for x in columns {
                let i = y * step + x
                let pixel = pixels[i]
                color = (color &* 16_777_619) ^ UInt64(pixel & 0x00ff_ffff)
                let delta = Int((pixel >> 8) & 255) - Int((pixels[i - step] >> 8) & 255)
                edges = (edges << 2) | (delta > 24 ? 1 : (delta < -24 ? 2 : 0))
            }
            // Combine neighboring strokes so repeated individual glyphs in
            // a table can still identify a unique part of a row or column.
            if y > 32 {
                let context = (color &* 31) ^ (previous[(y - 11) % 32] &* 131) ^ previous[y % 32]
                let patch = (context & 0x3fff_ffff_ffff_ffff) | (1 << 62)
                if positions.updateValue(y, forKey: patch) != nil { positions[patch] = -1 }
            }
            previous[y % 32] = color
            let key = color | (1 << 63)
            if positions.updateValue(y, forKey: key) != nil { positions[key] = -1 }
            if edges != 0, positions.updateValue(y, forKey: edges) != nil { positions[edges] = -1 }
        }
        return positions
    }

    private func alignment(current: [UInt32], next: [UInt32], axis: Axis) throws -> Vote? {
        // Work on strided rows or columns of the original image, without
        // transposing a full-resolution buffer on every horizontal scroll.
        let height = axis == .vertical ? self.height : self.width
        let width = axis == .vertical ? self.width : self.height
        let step = axis == .vertical ? self.width : 1
        let across = axis == .vertical ? 1 : self.width
        guard height >= 8 else { return nil }
        let margin = min(20, width / 40)
        let span = width - 2 * margin
        let samples = min(span, 192)
        let columns = (0..<samples).map { (margin + ($0 * span + span / 2) / samples) * across }
        var votes = [Vote](repeating: Vote(), count: 2 * height)
        for start in stride(from: 0, to: samples, by: 24) {
            try Task.checkCancellation()
            let band = columns[start ..< min(start + 24, samples)]
            let old = landmarks(current, columns: band, height: height, step: step)
            let new = landmarks(next, columns: band, height: height, step: step)
            for (key, y) in new where y >= 0 {
                guard let previous = old[key], previous >= 0, previous != y else { continue }
                votes[height + previous - y].record(old: previous, new: y)
            }
        }

        guard let best = votes.max(by: { $0.count < $1.count }),
              best.count >= 3, best.offset != 0, height - abs(best.offset) >= max(5, height / 6),
              best.last - best.first >= min(16, height / 10),
              !votes.contains(where: { $0.offset != best.offset && $0.count * 3 >= best.count * 2 }) else { return nil }

        // A shared title or floating button may move over unrelated content.
        // Verify the entire changed viewport, including rows with no distinctive
        // landmarks. Stationary headers and footers do not extend its bounds.
        func changed(_ y: Int) -> Bool {
            let start = y * step
            return columns.contains { x in
                Self.difference(current[start + x], next[start + x]) > 16
            }
        }
        guard let top = (0..<height).first(where: changed),
              let bottom = (0..<height).last(where: changed),
              bottom - top - abs(best.offset) >= min(16, height / 10) else { return nil }

        // Stationary pixels and whitespace cannot improve the confidence score.
        let shift = best.offset * step
        var evidence = 0, mismatches = 0
        for y in (top + max(0, -best.offset))...(bottom - max(0, best.offset)) {
            if y.isMultiple(of: 128) { try Task.checkCancellation() }
            let start = y * step
            for x in columns {
                let i = start + x
                guard Self.difference(current[i], next[i]) > 16 else { continue }
                evidence += 1
                if Self.difference(current[i + shift], next[i]) > 28 { mismatches += 1 }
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
