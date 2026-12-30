import AppKit
import XCTest
@testable import Sidekey

final class ScreenshotRedactionTests: XCTestCase {
    private let size = CGSize(width: 32, height: 16)

    private func fixture(scale: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width) * scale, height: Int(size.height) * scale,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return try XCTUnwrap(context.makeImage())
    }

    /// Verify the final PNG as displayed by another app. Any blended edge,
    /// transparent corner or extra masked pixel is a failure.
    private func checkPNG(_ image: CGImage, mask: CGRect) throws {
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: ScreenshotDownload.png(image))?.cgImage)
        let context = try XCTUnwrap(CGContext(data: nil, width: decoded.width, height: decoded.height,
            bitsPerComponent: 8, bytesPerRow: decoded.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height))
        let pixels = try XCTUnwrap(context.makeImage()?.dataProvider?.data) as Data
        for y in 0..<decoded.height {
            for x in 0..<decoded.width {
                let point = CGPoint(x: x, y: decoded.height - 1 - y)
                let start = (y * decoded.width + x) * 4
                let value: UInt8 = mask.contains(point) ? 0 : 255
                XCTAssertEqual(Array(pixels[start..<(start + 4)]),
                               [value, value, value, 255], "Unexpected mask at \(point)")
            }
        }
    }

    func testManualMaskCoversEveryTouchedPixelEvenWhenDrawingColorIsTransparent() throws {
        let area = CGRect(x: 4.25, y: 1.75, width: 8.5, height: 4.5)
        let mask = ScreenshotAnnotation(tool: .blur, points: [area.origin, CGPoint(x: area.maxX, y: area.maxY)],
                                        color: .clear, width: 0)
        for scale in [1, 2] {
            let source = try fixture(scale: scale)
            let image = try ScreenshotRenderer.image(source: source, size: size, annotations: [mask],
                                                     crop: CGRect(origin: .zero, size: size))
            try checkPNG(image, mask: scale == 1 ? CGRect(x: 4, y: 1, width: 9, height: 6)
                                                : CGRect(x: 8, y: 3, width: 18, height: 10))
        }
    }

    func testAutomaticMaskTracksSampledPixelsAcrossCropChangesWithoutFreezingEarlierMarks() throws {
        let source = try fixture(scale: 2)
        let crop = CGRect(x: 3.25, y: 2.25, width: 15.5, height: 7.5)
        let points = [crop.origin, CGPoint(x: crop.maxX, y: crop.maxY)]
        let previous = ScreenshotAnnotation(tool: .blur, points: points)
        let input = try ScreenshotRenderer.image(source: source, size: size, annotations: [previous], crop: crop)
        XCTAssertEqual(input.width, 32)
        XCTAssertEqual(input.height, 16)
        let boxes = [CGRect(x: 0, y: 0.5, width: 0.25, height: 0.5)]
        let regions = try ScreenshotRenderer.redactionRects(in: input, boxes: boxes, crop: crop, size: size, source: source)
        let detected = ScreenshotAnnotation(tool: .blur, points: points, redactions: regions)
        // The earlier manual mark was deleted. Restore the original white outside
        // the detector's 3 px margin, clipped to the exact sampled crop.
        let image = try ScreenshotRenderer.image(source: source, size: size, annotations: [detected],
                                                 crop: CGRect(origin: .zero, size: size))
        try checkPNG(image, mask: CGRect(x: 6, y: 9, width: 11, height: 11))
    }

    func testUnusableDetectionsCannotReportSuccessfulRedaction() throws {
        let source = try fixture(scale: 1)
        XCTAssertThrowsError(try ScreenshotRenderer.redactionRects(in: source, boxes: [.zero],
            crop: CGRect(origin: .zero, size: size), size: size, source: source)) {
            guard case ScreenshotImageError.noText = $0 else { return XCTFail("Unexpected error \($0)") }
        }
    }
}
