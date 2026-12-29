import AppKit
import os
import XCTest
@testable import Sidekey

@MainActor
final class ScreenshotCaptureAndExportTests: XCTestCase {
    private func baseImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        return try XCTUnwrap(context.makeImage())
    }

    func testInkUsesRealEditMaskOnRetinaDisplayAndClearsCoveredRows() async throws {
        _ = NSApplication.shared
        let frame = CGRect(x: -180, y: 80, width: 78, height: 14)
        let screen = CGRect(x: -200, y: 50, width: 200, height: 100)
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: frame.size)
        root.addSublayer(DropEditGlow.underlineLayer(box: root.frame,
            lines: [CGRect(x: 1, y: 1, width: 76, height: 11)], reduced: true, finishing: false, scale: 2))
        let cover = CGRect(x: frame.midX, y: frame.minY, width: 50, height: 14)
        let ink = try XCTUnwrap(ScreenshotEditInk.render(layer: root, frame: frame, scale: 2, alpha: 1, covered: [cover]))
        let source = try baseImage()
        let output = try await ink.applying(to: source, screen: screen)
        let bitmap = NSBitmapImageRep(cgImage: output)
        var count = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                let pixel = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                if max(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) > 0.3 {
                    XCTAssertTrue((40..<118).contains(x) && (136..<140).contains(y))
                    count += 1
                }
            }
        }
        XCTAssertGreaterThan(count, 100)
        XCTAssertNil(ScreenshotEditInk.render(layer: root, frame: frame, scale: 2, alpha: 1, covered: [frame]))
        let other = try await ink.applying(to: source, screen: screen.offsetBy(dx: 200, dy: 0))
        XCTAssertTrue(other === source)
    }

    func testDisplayMismatchCannotSilentlyDropOneScreen() throws {
        XCTAssertThrowsError(try ScreenshotCaptureConfiguration.validateDisplays([], available: []))
        XCTAssertThrowsError(try ScreenshotCaptureConfiguration.validateDisplays([1, 0], available: [1]))
        XCTAssertThrowsError(try ScreenshotCaptureConfiguration.validateDisplays([1, 3], available: [1, 2]))
        XCTAssertNoThrow(try ScreenshotCaptureConfiguration.validateDisplays([3, 1], available: [1, 2, 3]))
    }

    func testOnlySelectedDisplayRetainsItsImage() throws {
        _ = NSApplication.shared
        var panels = try (0..<3).map { _ -> ScreenshotCapturePanel in
            let panel = ScreenshotCapturePanel(contentRect: CGRect(x: -20000, y: -20000, width: 200, height: 100),
                                               styleMask: .borderless, backing: .buffered, defer: true)
            panel.isReleasedWhenClosed = false
            panel.contentView = ScreenshotCanvas(image: try baseImage(), size: panel.frame.size)
            return panel
        }
        let first = panels[0], selected = panels[1], last = panels[2]
        defer { selected.contentView = nil; selected.close() }
        ScreenshotCoordinator.releaseOtherDisplays(&panels, keeping: selected)
        XCTAssertEqual(panels, [selected])
        XCTAssertNil(first.contentView)
        XCTAssertNil(last.contentView)
        XCTAssertNotNil(selected.contentView)
    }

    func testQueuedCopyPublishesExactDownloadOnce() async throws {
        let bytes = try ScreenshotDownload.png(baseImage())
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let result = await ScreenshotPNGExport.perform(download: true, prepare: {
            calls.withLock { $0 += 1 }
            return bytes
        }, save: { try ScreenshotDownload.write($0, directory: directory) },
        copyRequested: { true }, isCurrent: { true }, publish: { ScreenshotPNGExport.commit($0, to: board) })
        XCTAssertEqual(result, .copied)
        XCTAssertEqual(calls.withLock { $0 }, 1)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.first)), bytes)
        XCTAssertEqual(board.data(forType: .png), bytes)
    }

    func testClipboardFailureCannotTurnSuccessfulDownloadIntoFailure() async {
        let file = URL(fileURLWithPath: "/test/shot.png")
        for copy in [false, true] {
            var attempts = 0
            let result = await ScreenshotPNGExport.perform(download: true, prepare: { Data([1]) }, save: { _ in file },
                copyRequested: { copy }, isCurrent: { true }, publish: { _ in attempts += 1; return false })
            XCTAssertEqual(result, .saved(file, copyFailed: copy))
            XCTAssertEqual(attempts, copy ? 1 : 0)
        }
    }

    func testCancelledOrSupersededDownloadNeverCopies() async {
        for cancel in [false, true] {
            let task = Task { @MainActor in
                var checks = 0
                return await ScreenshotPNGExport.perform(download: true, prepare: { Data([1]) }, save: { _ in
                    URL(fileURLWithPath: "/test/shot.png")
                }, copyRequested: { true }, isCurrent: {
                    checks += 1
                    return cancel || checks == 1
                }, publish: { _ in XCTFail("A discarded export touched the board"); return false })
            }
            if cancel { task.cancel() }
            let result = await task.value
            XCTAssertEqual(result, .discarded)
        }
    }

    func testPNGStagingFailureAndOwnershipChangePreserveClipboard() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("original", forType: .string)
        XCTAssertFalse(ScreenshotPNGExport.commit(Data([1]), to: board, stage: { _, _ in false }))
        XCTAssertEqual(board.string(forType: .string), "original")
        XCTAssertFalse(ScreenshotPNGExport.commit(Data([1]), to: board, stage: { item, bytes in
            board.clearContents()
            board.setString("new", forType: .string)
            return item.setData(bytes, forType: .png)
        }))
        XCTAssertEqual(board.string(forType: .string), "new")
    }
}
