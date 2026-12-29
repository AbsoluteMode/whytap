import AppKit
import XCTest
import os
@testable import Sidekey

@MainActor
final class ScreenshotTextCopyTests: XCTestCase {
    private enum ReadError: Error { case unavailable }

    private func fixture() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    private func board() throws -> NSPasteboard {
        let board = NSPasteboard(name: .init("ScreenshotTextCopyTests.\(UUID().uuidString)"))
        let first = NSPasteboardItem(), second = NSPasteboardItem()
        first.setString("Previous text", forType: .string)
        first.setData(Data("{\\rtf1 Previous text}".utf8), forType: .rtf)
        second.setData(Data([0, 1, 2, 255]), forType: .init("test.whytap.binary"))
        second.setString("file:///synthetic-fixture.txt", forType: .fileURL)
        XCTAssertTrue(board.writeObjects([first, second]))
        return board
    }

    func testSuccessfulCopyCommitsPlainText() async throws {
        let board = try board(); defer { board.releaseGlobally() }
        let image = try fixture()
        let result = await ScreenshotTextCopy.perform(source: image, size: CGSize(width: 40, height: 20), annotations: [],
            crop: CGRect(x: 0, y: 0, width: 40, height: 20), pasteboard: board,
            recognize: { _ in "Invoice 401\nПривет 123456" }, isCurrent: { true })
        XCTAssertEqual(result, .copied)
        XCTAssertEqual(board.string(forType: .string), "Invoice 401\nПривет 123456")
        XCTAssertEqual(board.pasteboardItems?.count, 1)
        XCTAssertNil(board.data(forType: .rtf))
    }

    func testProcessFailureRecoversEditedRetinaCropWithRealWorker() async throws {
        let board = try board(); defer { board.releaseGlobally() }
        let (source, _) = try ScreenshotOCRFixture.mixed.screenshot()
        // The first two fixture lines and our annotation are inside the crop.
        let crop = CGRect(x: 0, y: 200, width: 620, height: 60)
        let label = ScreenshotAnnotation(tool: .text, points: [CGPoint(x: 370, y: 219)],
                                         color: .black, width: 5, text: "EXTRA 902")
        let result = await ScreenshotTextCopy.perform(source: source, size: ScreenshotOCRFixture.displaySize,
            annotations: [label], crop: crop, pasteboard: board, recognize: { image in
                try await ScreenshotTextCopy.recognizeWithRecovery(image, primary: { _ in throw ReadError.unavailable })
            }, isCurrent: { true })
        XCTAssertEqual(result, .copied)
        let text = try XCTUnwrap(board.string(forType: .string))
        XCTAssertTrue(text.contains("Build 4310"))
        XCTAssertTrue(text.contains("Сборка 4311"))
        XCTAssertTrue(text.contains("EXTRA 902"))
        XCTAssertFalse(text.contains("4312"))
    }

    func testRecoverySkipsSuccessNoTextAndCancellation() async throws {
        let image = try fixture()
        let unexpected: @Sendable (CGImage) async throws -> String = { _ in
            XCTFail("Unexpected second recognition")
            return "Unexpected"
        }
        for value in ["Ready 123", "", " \n"] {
            let result = try await ScreenshotTextCopy.recognizeWithRecovery(image, primary: { _ in value },
                                                                            isolated: unexpected)
            XCTAssertEqual(result, value)
        }
        do {
            _ = try await ScreenshotTextCopy.recognizeWithRecovery(image, primary: { _ in throw CancellationError() },
                                                                    isolated: unexpected)
            XCTFail("Cancellation must propagate")
        } catch is CancellationError {}
    }

    func testEscapeDuringEitherAttemptDiscardsLateResult() async throws {
        let board = try board(); defer { board.releaseGlobally() }
        let previous = Pasteboard.snapshot(of: board), count = board.changeCount, image = try fixture()
        for cancelDuringRecovery in [false, true] {
            let entered = expectation(description: "Request running"), release = DispatchSemaphore(value: 0)
            let copy = Task {
                await ScreenshotTextCopy.perform(source: image, size: CGSize(width: 40, height: 20),
                    annotations: [], crop: CGRect(x: 0, y: 0, width: 40, height: 20), pasteboard: board,
                    recognize: { crop in
                        try await ScreenshotTextCopy.recognizeWithRecovery(crop, primary: { _ in
                            if !cancelDuringRecovery { entered.fulfill(); release.wait() }
                            throw ReadError.unavailable
                        }, isolated: { _ in
                            guard cancelDuringRecovery else { XCTFail("Recovery after Escape"); return "" }
                            entered.fulfill(); release.wait()
                            return "Late recovery"
                        })
                    }, isCurrent: { true })
            }
            await fulfillment(of: [entered], timeout: 2)
            copy.cancel(); release.signal()
            let result = await copy.value
            XCTAssertEqual(result, .discarded)
            XCTAssertEqual(board.changeCount, count)
            XCTAssertEqual(Pasteboard.snapshot(of: board), previous)
        }
    }

    func testFailedOrEmptyRecoveryLeavesClipboardIntactAndNextCopyCanRecover() async throws {
        let board = try board(); defer { board.releaseGlobally() }
        let previous = Pasteboard.snapshot(of: board), count = board.changeCount, image = try fixture()
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        for (index, expected) in [ScreenshotTextCopy.Outcome.failed, .empty, .copied].enumerated() {
            let result = await ScreenshotTextCopy.perform(source: image, size: CGSize(width: 40, height: 20),
                annotations: [], crop: CGRect(x: 0, y: 0, width: 40, height: 20), pasteboard: board,
                recognize: { crop in
                    try await ScreenshotTextCopy.recognizeWithRecovery(crop, primary: { _ in throw ReadError.unavailable },
                        isolated: { retry in
                            XCTAssertTrue(retry === crop)
                            attempts.withLock { $0 += 1 }
                            if index == 0 { throw ReadError.unavailable }
                            return index == 1 ? "" : "Recovered"
                        })
                }, isCurrent: { true })
            XCTAssertEqual(result, expected)
            XCTAssertEqual(attempts.withLock { $0 }, index + 1)
            if expected != .copied {
                XCTAssertEqual(board.changeCount, count)
                XCTAssertEqual(Pasteboard.snapshot(of: board), previous)
            }
        }
        XCTAssertEqual(board.string(forType: .string), "Recovered")
    }

    func testBackToBackCopiesReadDenseRetinaAndSmallMixedCrops() async throws {
        let board = try board(); defer { board.releaseGlobally() }

        let full = ScreenshotOCRFixture.full
        let (fullSource, _) = try full.screenshot()
        let fullCopy = await ScreenshotTextCopy.perform(source: fullSource, size: ScreenshotOCRFixture.displaySize,
            annotations: [], crop: full.crop, pasteboard: board, isCurrent: { true })
        XCTAssertEqual(fullCopy, .copied)
        let fullText = try XCTUnwrap(board.string(forType: .string))
        XCTAssertTrue(fullText.contains("Build 4310"))
        XCTAssertTrue(fullText.contains("Сборка"))
        XCTAssertTrue(fullText.contains("Build 4411"))

        let mixed = ScreenshotOCRFixture.mixed
        let (mixedSource, _) = try mixed.screenshot()
        let mixedCopy = await ScreenshotTextCopy.perform(source: mixedSource, size: ScreenshotOCRFixture.displaySize,
            annotations: [], crop: mixed.crop, pasteboard: board, isCurrent: { true })
        XCTAssertEqual(mixedCopy, .copied)
        let mixedText = try XCTUnwrap(board.string(forType: .string))
        XCTAssertTrue(mixedText.contains("Build 4310"))
        XCTAssertTrue(mixedText.contains("Сборка 4311"))
        XCTAssertFalse(mixedText.contains("Build 4411"))
    }

    func testWriteFailureRestoresAllPreviousItemsAndFormats() async throws {
        let board = try board(); defer { board.releaseGlobally() }
        let previous = Pasteboard.snapshot(of: board), image = try fixture()
        var writes = 0
        let result = await ScreenshotTextCopy.perform(source: image, size: CGSize(width: 40, height: 20), annotations: [],
            crop: CGRect(x: 0, y: 0, width: 40, height: 20), pasteboard: board,
            recognize: { _ in "New text" }, write: { _, target in
                writes += 1
                XCTAssertTrue(target.setString("Partial write", forType: .string))
                return false
            }, isCurrent: { true })
        XCTAssertEqual(result, .failed); XCTAssertEqual(writes, 1)
        XCTAssertEqual(Pasteboard.snapshot(of: board), previous)
    }

    func testFailedWriteDoesNotRestoreOverANewerClipboardOwner() async throws {
        let board = try board(); defer { board.releaseGlobally() }
        let image = try fixture()
        let result = await ScreenshotTextCopy.perform(source: image, size: CGSize(width: 40, height: 20), annotations: [],
            crop: CGRect(x: 0, y: 0, width: 40, height: 20), pasteboard: board,
            recognize: { _ in "Old result" }, write: { _, target in
                target.clearContents()
                XCTAssertTrue(target.setString("Newer owner", forType: .string))
                return false
            }, isCurrent: { true })
        XCTAssertEqual(result, .failed)
        XCTAssertEqual(board.string(forType: .string), "Newer owner")
    }

    func testEmptyAndFailedRecognitionLeaveClipboardUntouched() async throws {
        let board = try board(); defer { board.releaseGlobally() }
        let previous = Pasteboard.snapshot(of: board), count = board.changeCount, image = try fixture()
        for fails in [false, true] {
            var writes = 0
            let result = await ScreenshotTextCopy.perform(source: image, size: CGSize(width: 40, height: 20), annotations: [],
                crop: CGRect(x: 0, y: 0, width: 40, height: 20), pasteboard: board,
                recognize: { _ in if fails { throw ReadError.unavailable }; return " \n\t" },
                write: { _, _ in writes += 1; return true }, isCurrent: { true })
            XCTAssertEqual(result, fails ? .failed : .empty); XCTAssertEqual(writes, 0)
            XCTAssertEqual(board.changeCount, count); XCTAssertEqual(Pasteboard.snapshot(of: board), previous)
        }
    }

    func testCancellationDiscardsARecognizerThatReturnsLate() async throws {
        let board = try board(); defer { board.releaseGlobally() }
        let previous = Pasteboard.snapshot(of: board), count = board.changeCount, image = try fixture()
        let entered = expectation(description: "Recognizer entered"), release = DispatchSemaphore(value: 0)
        let task = Task {
            await ScreenshotTextCopy.perform(source: image, size: CGSize(width: 40, height: 20), annotations: [],
                crop: CGRect(x: 0, y: 0, width: 40, height: 20), pasteboard: board,
                recognize: { _ in
                    entered.fulfill(); release.wait()
                    XCTAssertTrue(Task.isCancelled)
                    return "Late cancelled result"
                }, isCurrent: { true })
        }
        await fulfillment(of: [entered], timeout: 2)
        task.cancel(); release.signal()
        let result = await task.value
        XCTAssertEqual(result, .discarded)
        XCTAssertEqual(board.changeCount, count); XCTAssertEqual(Pasteboard.snapshot(of: board), previous)
    }

    /// A copy started during the launch preparation waits for it, reads once
    /// afterwards, and an Escape while waiting reads nothing.
    func testCopyDuringPreparationWaitsForItAndReadsOnce() async throws {
        let board = try board(); defer { board.releaseGlobally() }
        let image = try fixture(), gate = DispatchSemaphore(value: 0)
        let events = OSAllocatedUnfairLock(initialState: [String]())
        let preparation = Task.detached(priority: .utility) {
            events.withLock { $0.append("prepare start") }
            gate.wait()
            events.withLock { $0.append("prepare end") }
        }
        let copy = Task {
            await ScreenshotTextCopy.perform(source: image, size: CGSize(width: 40, height: 20), annotations: [],
                crop: CGRect(x: 0, y: 0, width: 40, height: 20), pasteboard: board,
                recognize: { image in
                    try await ScreenshotTextCopy.read(image, after: preparation) { _ in
                        events.withLock { $0.append("read") }
                        return "Ready 123"
                    }
                }, isCurrent: { true })
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(events.withLock { $0 }, ["prepare start"], "the copy must not read while preparing")
        gate.signal()
        let result = await copy.value
        XCTAssertEqual(result, .copied)
        XCTAssertEqual(board.string(forType: .string), "Ready 123")
        XCTAssertEqual(events.withLock { $0 }, ["prepare start", "prepare end", "read"])

        let slow = Task.detached(priority: .utility) { gate.wait() }
        let cancelled = Task {
            try await ScreenshotTextCopy.read(image, after: slow) { _ in
                events.withLock { $0.append("read after Escape") }
                return "Late"
            }
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        cancelled.cancel(); gate.signal()
        do { _ = try await cancelled.value; XCTFail("a cancelled copy must not read") } catch is CancellationError {}
        XCTAssertFalse(events.withLock { $0 }.contains("read after Escape"))
    }

    func testNewGenerationDiscardsAResultFromTheOldCapture() async throws {
        let board = try board(); defer { board.releaseGlobally() }
        let image = try fixture(), token = UUID()
        var generation = token
        let entered = expectation(description: "Old recognizer entered"), release = DispatchSemaphore(value: 0)
        let task = Task {
            await ScreenshotTextCopy.perform(source: image, size: CGSize(width: 40, height: 20), annotations: [],
                crop: CGRect(x: 0, y: 0, width: 40, height: 20), pasteboard: board,
                recognize: { _ in
                    entered.fulfill(); release.wait()
                    return "Late old-generation result"
                }, isCurrent: { generation == token })
        }
        await fulfillment(of: [entered], timeout: 2)
        generation = UUID()
        board.clearContents(); XCTAssertTrue(board.setString("New capture clipboard", forType: .string))
        let current = Pasteboard.snapshot(of: board), count = board.changeCount
        release.signal()
        let result = await task.value
        XCTAssertEqual(result, .discarded)
        XCTAssertEqual(board.changeCount, count); XCTAssertEqual(Pasteboard.snapshot(of: board), current)
    }
}
