import CoreGraphics
import CoreText
import XCTest
@testable import Sidekey

final class ScreenshotScrollStitcherTests: XCTestCase {
    private func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
        try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue))
    }

    private func frame(offset: Int, width: Int = 256, height: Int = 152, seed: Int = 0,
                       period: Int? = nil, chrome: Bool = false) throws -> CGImage {
        let context = try bitmap(width, height)
        let data = try XCTUnwrap(context.data?.assumingMemoryBound(to: UInt32.self))
        for y in 0..<height {
            for x in 0..<width {
                let row = (y + offset) % (period ?? Int.max)
                var value = UInt32(truncatingIfNeeded: row * 31_415 + x * 9_875 + seed * 7_919)
                value = (value ^ (value >> 15)) &* 2_246_822_519
                if chrome {
                    if y < 14 { value = UInt32(y * 1_337) }
                    else if y >= height - 12 { value = UInt32((height - y) * 5_711) }
                    else if x < 60 { value = 0x315376 }
                }
                data[y * width + x] = value | 0xff00_0000
            }
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func bytes(_ image: CGImage) throws -> Data {
        try XCTUnwrap(image.dataProvider?.data) as Data
    }

    func testVariableScrollDistancesKeepEveryPixelAndOnlyOneHeaderAndFooter() throws {
        let stitcher = try ScreenshotScrollStitcher(first: frame(offset: 0, chrome: true))
        for offset in [4, 65, 96, 151, 154, 223, 287] {
            let next = try frame(offset: offset, chrome: true)
            XCTAssertEqual(try stitcher.append(next), .appended)
            XCTAssertEqual(try stitcher.append(next), .unchanged)
            XCTAssertEqual(stitcher.pixelHeight, 152 + offset)
            let output = try stitcher.finish()
            let expected = try frame(offset: 0, height: 152 + offset, chrome: true)
            XCTAssertEqual(try bytes(output), try bytes(expected))
        }
    }

    func testFailedFramesDoNotAdvanceReferenceAndScrollingBackCanRecover() throws {
        let first = try frame(offset: 0)
        let stitcher = try ScreenshotScrollStitcher(first: first)
        XCTAssertEqual(try stitcher.append(frame(offset: 70)), .appended)
        for bad in [first, try frame(offset: 75, width: 252), try frame(offset: 75, height: 146),
                    try frame(offset: 80, seed: 1), try frame(offset: 209), try frame(offset: 500)] {
            XCTAssertEqual(try stitcher.append(bad), .noMatch)
            XCTAssertEqual(stitcher.pixelHeight, 222)
        }
        XCTAssertEqual(try stitcher.append(frame(offset: 133)), .appended)
        XCTAssertEqual(try bytes(stitcher.finish()), try bytes(frame(offset: 0, height: 285)))
    }

    func testPeriodicRowsAndBlankFramesDoNotInventAScrollDistance() throws {
        for period in [1, 18] {
            let first = try frame(offset: 0, period: period)
            let stitcher = try ScreenshotScrollStitcher(first: first)
            XCTAssertEqual(try stitcher.append(frame(offset: 7, period: period)), period == 1 ? .unchanged : .noMatch)
            XCTAssertEqual(try bytes(stitcher.finish()), try bytes(first))
        }
    }

    func testSharedMovingFragmentCannotJoinUnrelatedPages() throws {
        let first = try frame(offset: 0)
        let context = try bitmap(256, 152)
        context.draw(try frame(offset: 20, seed: 117), in: CGRect(x: 0, y: 0, width: 256, height: 152))
        let logo = try XCTUnwrap(first.cropping(to: CGRect(x: 0, y: 40, width: 256, height: 25)))
        context.draw(logo, in: CGRect(x: 0, y: 152 - 20 - 25, width: 256, height: 25))
        let stitcher = try ScreenshotScrollStitcher(first: first)
        XCTAssertEqual(try stitcher.append(XCTUnwrap(context.makeImage())), .noMatch)
        XCTAssertEqual(try bytes(stitcher.finish()), try bytes(first))
    }

    func testHeightLimitKeepsAcceptedImage() throws {
        let first = try frame(offset: 0, width: 16, height: 32_760)
        let stitcher = try ScreenshotScrollStitcher(first: first)
        XCTAssertEqual(try stitcher.append(frame(offset: 20, width: 16, height: 32_760)), .limit)
        XCTAssertEqual(try bytes(stitcher.finish()), try bytes(first))
    }

    private func page() throws -> CGImage {
        let context = try bitmap(640, 880)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 880))
        let font = CTFontCreateWithName("Menlo" as CFString, 17, nil)
        for row in 1...31 {
            context.textPosition = CGPoint(x: 26, y: row * 27)
            let text = NSAttributedString(string: "Message \(row) · Скриншот \(row * 371) · document",
                                          attributes: [.init(kCTFontAttributeName as String): font])
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        return try XCTUnwrap(context.makeImage())
    }

    func testTextPageUsesOnlyTheSelectedCropAndToleratesSmallChanges() throws {
        let full = try page()
        func crop(_ y: Int) throws -> CGImage {
            try XCTUnwrap(full.cropping(to: CGRect(x: 12, y: y, width: 552, height: 360)))
        }
        let first = try crop(0)
        let stitcher = try ScreenshotScrollStitcher(first: first)
        for offset in [107, 317, 520] {
            XCTAssertEqual(try stitcher.append(crop(offset)), .appended)
        }
        let expected = try bitmap(552, 880)
        expected.draw(full, in: CGRect(x: -12, y: 0, width: 640, height: 880))
        XCTAssertEqual(try bytes(stitcher.finish()), try bytes(XCTUnwrap(expected.makeImage())))

        let noisy = try bitmap(552, 360)
        noisy.draw(try crop(136), in: CGRect(x: 0, y: 0, width: 552, height: 360))
        noisy.setFillColor(CGColor(gray: 0, alpha: 0.012))
        noisy.fill(CGRect(x: 0, y: 0, width: 552, height: 360))
        noisy.setFillColor(CGColor(gray: 0, alpha: 1))
        noisy.fill(CGRect(x: 117, y: 178, width: 2, height: 18))
        let retry = try ScreenshotScrollStitcher(first: first)
        XCTAssertEqual(try retry.append(XCTUnwrap(noisy.makeImage())), .appended)
        XCTAssertEqual(retry.pixelHeight, 496)
    }
}
