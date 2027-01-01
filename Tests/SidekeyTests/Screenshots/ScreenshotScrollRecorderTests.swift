import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class ScreenshotScrollRecorderTests: XCTestCase {
    private func page() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 200, height: 400, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for y in 0..<400 {
            let shade = CGFloat((y * 79) % 251) / 255
            context.setFillColor(CGColor(gray: shade, alpha: 1))
            context.fill(CGRect(x: 0, y: y, width: 200, height: 1))
        }
        return try XCTUnwrap(context.makeImage())
    }

    func testCropIncludesHalfPointEdgesAndConvertsSecondaryDisplayCoordinates() throws {
        let crop = try ScreenshotScrollCrop(selection: CGRect(x: 13.5, y: 504.5, width: 323.5, height: 160.5),
            display: CGRect(x: -1728, y: -120, width: 1728, height: 1117), imageSize: CGSize(width: 3456, height: 2234))
        XCTAssertEqual(crop.frame, CGRect(x: -1714.5, y: 384.5, width: 323.5, height: 160.5))
        XCTAssertEqual(crop.capturePoints, CGRect(x: 13, y: 452, width: 324, height: 161))
        XCTAssertEqual(crop.localPixels, CGRect(x: 1, y: 0, width: 647, height: 321))
        XCTAssertEqual(crop.pixels, CGRect(x: 27, y: 904, width: 647, height: 321))
    }

    func testWheelBurstCoalescesAndDoneWaitsForSettledLastFrame() async throws {
        let source = try page()
        let first = try XCTUnwrap(source.cropping(to: CGRect(x: 0, y: 0, width: 200, height: 200)))
        let finish = expectation(description: "Complete")
        var samples = 0
        var completed: CGImage?
        let recorder = ScreenshotScrollRecorder(capture: {
            samples += 1
            return try XCTUnwrap(source.cropping(to: CGRect(x: 0, y: samples * 50, width: 200, height: 200)))
        }, status: { _, _, _ in }, completion: { result in
            if case .finished(let image) = result { completed = image }
            finish.fulfill()
        })
        recorder.start(first: first)
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(samples, 0)
        for _ in 0..<100 { recorder.didScroll() }
        recorder.finish()
        await fulfillment(of: [finish], timeout: 3)
        XCTAssertEqual(samples, 2)
        XCTAssertEqual(completed?.height, 300)
        recorder.didScroll()
        recorder.finish()
        recorder.cancel()
        XCTAssertEqual(samples, 2)
    }

    func testHorizontalCaptureReportsBothDimensionsAndKeepsTheWidestResultOnReturn() async throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 180, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for x in 0..<400 {
            context.setFillColor(CGColor(gray: CGFloat((x * 79) % 251) / 255, alpha: 1))
            context.fill(CGRect(x: x, y: 0, width: 1, height: 180))
        }
        let page = try XCTUnwrap(context.makeImage())
        func crop(_ x: Int) throws -> CGImage {
            try XCTUnwrap(page.cropping(to: CGRect(x: x, y: 0, width: 200, height: 180)))
        }
        let finish = expectation(description: "Wide capture")
        var samples = 0
        var sizes: [String] = []
        let recorder = ScreenshotScrollRecorder(capture: {
            samples += 1
            return try crop(samples == 1 ? 40 : 100)
        }, status: { status, _, _ in
            if case .scrolling = status { sizes.append(status.text()) }
        }, completion: { result in
            guard case .finished(let image) = result else { return XCTFail("Missing wide capture") }
            XCTAssertEqual(image.width, 260)
            XCTAssertEqual(image.height, 180)
            finish.fulfill()
        })
        recorder.start(first: try crop(100))
        recorder.didScroll()
        recorder.finish()
        await fulfillment(of: [finish], timeout: 3)
        XCTAssertEqual(sizes, ["Scroll slowly · 200 × 180 px", "Scroll slowly · 260 × 180 px", "Scroll slowly · 260 × 180 px"])
    }

    func testCancelOrTimeoutDiscardsLateFrames() async throws {
        let source = try page()
        for cancel in [true, false] {
            let capture = expectation(description: "Capture started")
            let finish = expectation(description: "Stopped")
            var pending: CheckedContinuation<CGImage, Never>?
            var stopped = 0
            let recorder = ScreenshotScrollRecorder(capture: {
                await withCheckedContinuation { continuation in
                    pending = continuation
                    capture.fulfill()
                }
            }, timeout: .milliseconds(100), status: { _, _, _ in }, completion: { result in
                switch result {
                case .cancelled: XCTAssertTrue(cancel)
                case .failed: XCTAssertFalse(cancel)
                case .finished: XCTFail("Unexpected image")
                }
                stopped += 1
                finish.fulfill()
            })
            recorder.start(first: source)
            recorder.didScroll()
            await fulfillment(of: [capture], timeout: 2)
            if cancel { recorder.cancel() }
            await fulfillment(of: [finish], timeout: 2)
            pending?.resume(returning: source)
            await Task.yield()
            recorder.didScroll()
            XCTAssertEqual(stopped, 1)
        }
    }
}
