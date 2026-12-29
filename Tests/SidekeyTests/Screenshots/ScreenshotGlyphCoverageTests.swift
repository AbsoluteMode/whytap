import CoreGraphics
import XCTest
@testable import Sidekey

final class ScreenshotGlyphCoverageTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    private var boxes: [CGRect] {
        (0..<32).map { row in
            CGRect(x: 30, y: 23 + row * 28, width: 88, height: 16)
                .applying(CGAffineTransform(scaleX: 1.0 / 1024, y: 1.0 / 1024))
        }
    }

    private func page(extra: CGRect? = nil) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1024, height: 1024,
            bitsPerComponent: 8, bytesPerRow: 4096, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(bounds)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        for box in boxes {
            context.fill(box.applying(CGAffineTransform(scaleX: 1024, y: 1024)))
        }
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 28, y: 21, width: 1, height: 1))
        if let extra {
            context.setFillColor(red: 1, green: 1, blue: 254.0 / 255, alpha: 1)
            context.fill(extra)
        }
        return try XCTUnwrap(context.makeImage())
    }

    func testCoveredInkIncludesOnlyPixelsInsideTheOpaqueRedaction() throws {
        let image = try page()
        let reversed = Array(boxes.reversed()) + boxes
        XCTAssertTrue(try ScreenshotGlyphCoverage.canSkipContours(in: image, boxes: reversed))
        let regions = try ScreenshotRenderer.redactionRects(in: image, boxes: boxes, crop: bounds, size: bounds.size, source: image)
        let mask = ScreenshotAnnotation(tool: .blur, points: [.zero, CGPoint(x: 1024, y: 1024)], redactions: regions)
        let result = try ScreenshotRenderer.image(source: image, size: bounds.size, annotations: [mask], crop: bounds)
        func corner(_ frame: CGImage) throws -> UInt8 {
            let pixel = try XCTUnwrap(frame.cropping(to: CGRect(x: 28, y: 1024 - 22, width: 1, height: 1)))
            let data = try XCTUnwrap(pixel.dataProvider?.data)
            return (data as Data)[0]
        }
        XCTAssertEqual(try corner(image), 255)
        XCTAssertEqual(try corner(result), 0)
    }

    func testEvenOneUncoveredColorStepRequiresOriginalContourPass() throws {
        for (x, y) in [(27, 21), (120, 25), (28, 20), (28, 41), (1023, 0), (0, 1023)] {
            let image = try page(extra: CGRect(x: x, y: y, width: 1, height: 1))
            XCTAssertFalse(try ScreenshotGlyphCoverage.canSkipContours(in: image, boxes: boxes), "\(x),\(y)")
        }
    }
}
