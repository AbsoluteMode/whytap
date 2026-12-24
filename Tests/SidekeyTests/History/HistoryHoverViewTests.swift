import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class HistoryHoverViewTests: XCTestCase {
    func testConstantsMatchHoverHistoryContract() {
        XCTAssertEqual(HistoryHoverView.visibleRowCount, 5)
        XCTAssertEqual(HistoryHoverView.modeOrder, [.agent, .drop, .clipboard])
    }

    func testRowsStayReadableOverBusyWallpapers() {
        XCTAssertGreaterThanOrEqual(HistoryHoverVisualStyle.rowIdleOpacity, 0.8)
        XCTAssertGreaterThan(HistoryHoverVisualStyle.rowHoverOpacity, HistoryHoverVisualStyle.rowIdleOpacity)
        XCTAssertGreaterThanOrEqual(HistoryHoverVisualStyle.hintOpacity, 0.8)
    }

    func testViewportHeightHugsTheActualCardCount() {
        // A near-empty feed must not render a full fixed-height window —
        // the results viewport hugs the rows it actually has, capped at 5.
        XCTAssertEqual(HistoryHoverView.viewportHeight(forCardCount: 0), 34)   // empty-state slot
        XCTAssertEqual(HistoryHoverView.viewportHeight(forCardCount: 1), 34)
        XCTAssertEqual(HistoryHoverView.viewportHeight(forCardCount: 3), 34 * 3 + 6 * 2)
        XCTAssertEqual(
            HistoryHoverView.viewportHeight(forCardCount: 10),
            HistoryHoverView.resultViewportHeight
        )
    }

    func testHistoryHoverBandFitsFullContent() {
        // The island hover band is a fixed-height clipped region. The History
        // inline panel must declare a band tall enough for its full content
        // (mode row + visible rows + hint); rendering it into the default
        // 145pt band clips the view down to a floating sliver of row #1 —
        // the original "click History and nothing happens" bug.
        XCTAssertGreaterThanOrEqual(
            IslandDropModeControl.historyHoverPanelHeight,
            IslandDropModeControl.detachedPanelGap
                + HistoryHoverView.requiredContentHeight
        )
    }

    func testHintNamesCapturedTarget() {
        XCTAssertEqual(
            HistoryHoverView.hints(targetAppName: "Telegram").last,
            HistoryHint(text: "Enter to paste to", target: "Telegram")
        )
        XCTAssertNil(HistoryHoverView.hints(targetAppName: nil).compactMap(\.target).first)
    }

    func testDisplayTextUsesOnlyResultContent() {
        let agent = HistoryStripCard.agent(.init(
            id: 1,
            createdAt: Date(timeIntervalSince1970: 1),
            title: "Ignored title",
            responseMarkdown: "Agent answer only",
            links: []
        ))
        let drop = HistoryStripCard.drop(.init(
            id: 2,
            createdAt: Date(timeIntervalSince1970: 2),
            formattedText: "Drop result only",
            targetApp: "Ignored target"
        ))
        let clipboard = HistoryStripCard.clipboard(.init(
            id: 3,
            createdAt: Date(timeIntervalSince1970: 3),
            payload: .text("Clipboard contents only")
        ))

        XCTAssertEqual(HistoryHoverContent.displayText(for: agent), "Agent answer only")
        XCTAssertEqual(HistoryHoverContent.displayText(for: drop), "Drop result only")
        XCTAssertEqual(HistoryHoverContent.displayText(for: clipboard), "Clipboard contents only")
    }

    // MARK: - Preview policy

    func testNeedsPreviewForOverflowingAndMultilineTextOnly() {
        let short = HistoryStripCard.clipboard(.init(
            id: 1, createdAt: Date(timeIntervalSince1970: 1), payload: .text("hi")
        ))
        let long = HistoryStripCard.clipboard(.init(
            id: 2, createdAt: Date(timeIntervalSince1970: 2),
            payload: .text(String(repeating: "wide text ", count: 40))
        ))
        let multiline = HistoryStripCard.clipboard(.init(
            id: 3, createdAt: Date(timeIntervalSince1970: 3), payload: .text("a\nb")
        ))

        XCTAssertFalse(HistoryHoverPreviewPolicy.needsPreview(for: short, availableTextWidth: 200))
        XCTAssertTrue(HistoryHoverPreviewPolicy.needsPreview(for: long, availableTextWidth: 200))
        XCTAssertTrue(HistoryHoverPreviewPolicy.needsPreview(for: multiline, availableTextWidth: 200))
    }

    func testPreviewTextTrimsSurroundingWhitespaceSoTheBubbleHugsContent() {
        let trailingNewlines = HistoryStripCard.clipboard(.init(
            id: 1, createdAt: Date(timeIntervalSince1970: 1), payload: .text("hi\n\n\n")
        ))
        XCTAssertEqual(HistoryHoverPreviewPolicy.previewText(for: trailingNewlines), "hi")
        XCTAssertFalse(
            HistoryHoverPreviewPolicy.needsPreview(for: trailingNewlines, availableTextWidth: 200),
            "Trailing newlines alone must not summon a preview for a short row."
        )
    }

    func testNeedsPreviewAlwaysTrueForImagesAndFiles() {
        let image = HistoryStripCard.clipboard(.init(
            id: 1, createdAt: Date(timeIntervalSince1970: 1),
            payload: .image(ClipboardImagePayload(
                uuid: UUID(), fileExtension: "png", thumbnailData: Data()
            ))
        ))
        let files = HistoryStripCard.clipboard(.init(
            id: 2, createdAt: Date(timeIntervalSince1970: 2),
            payload: .fileURLs([URL(fileURLWithPath: "/tmp/a.txt")])
        ))

        XCTAssertTrue(HistoryHoverPreviewPolicy.needsPreview(for: image, availableTextWidth: 10_000))
        XCTAssertTrue(HistoryHoverPreviewPolicy.needsPreview(for: files, availableTextWidth: 10_000))
    }

    func testImageDisplaySizeNeverUpscalesAndFitsCap() {
        let cap = CGSize(width: 264, height: 344)
        XCTAssertEqual(
            HistoryHoverPreviewPolicy.imageDisplaySize(natural: CGSize(width: 100, height: 50), cap: cap),
            CGSize(width: 100, height: 50)
        )
        let fitted = HistoryHoverPreviewPolicy.imageDisplaySize(natural: CGSize(width: 1000, height: 500), cap: cap)
        XCTAssertEqual(fitted.width, 264, accuracy: 0.5)
        XCTAssertEqual(fitted.height, 132, accuracy: 0.5)
        XCTAssertEqual(HistoryHoverPreviewPolicy.imageDisplaySize(natural: .zero, cap: cap), .zero)
    }

    private func png(_ width: Int, _ height: Int) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width,
            pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testFastHoverOnlyShowsTheFinalImageAndDoesNotReuseAnotherRowsPreview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func bubble(_ id: Int64, width: Int, height: Int) throws -> HistoryHoverPreviewBubble {
            let item = ClipboardImagePayload(uuid: UUID(), fileExtension: "png", thumbnailData: Data())
            try png(width, height).write(to: item.sidecarURL(in: root))
            return HistoryHoverPreviewBubble(
                card: .clipboard(.init(id: id, createdAt: Date(), payload: .image(item))), assetsDirectory: root)
        }
        let wide = try bubble(1, width: 64, height: 24)
        let tall = try bubble(2, width: 20, height: 56)
        let host = NSHostingView(rootView: wide)
        host.sizingOptions = [.intrinsicContentSize, .minSize]
        let panel = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 300, height: 360),
                             styleMask: .borderless, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }
        panel.contentView = host
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(panel))
        func waitForPreview(_ size: CGSize) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            repeat {
                host.layoutSubtreeIfNeeded()
                if host.intrinsicContentSize == size { return }
                try await Task.sleep(for: .milliseconds(10))
            } while ContinuousClock.now < deadline
            XCTAssertEqual(host.intrinsicContentSize, size)
        }
        let wideSize = CGSize(width: 80, height: 40)
        let tallSize = CGSize(width: 36, height: 72)
        try await waitForPreview(wideSize)
        for index in 0..<11 {
            host.rootView = index.isMultiple(of: 2) ? tall : wide
            host.layoutSubtreeIfNeeded()
            await Task.yield()
        }
        try await waitForPreview(tallSize)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(host.intrinsicContentSize, tallSize)
    }

    func testLargeHoverImagesAreDownsampledAndMissingOriginalsUseTheEmbeddedThumbnail() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = HistoryHoverImageLoader()
        let payload = ClipboardImagePayload(uuid: UUID(), fileExtension: "png", thumbnailData: try png(64, 32))
        let file = payload.sidecarURL(in: root)
        try png(1800, 900).write(to: file)
        let preview = await loader.preview(for: payload, assetsDirectory: root)
        XCTAssertEqual(preview?.width, 720)
        XCTAssertEqual(preview?.height, 360)
        try Data([0, 1, 2]).write(to: file)
        let fallback = await loader.preview(for: payload, assetsDirectory: root)
        XCTAssertEqual(fallback?.width, 64)
        try FileManager.default.removeItem(at: file)
        let missing = await loader.preview(for: payload, assetsDirectory: root)
        XCTAssertEqual(missing?.height, 32)
        let broken = ClipboardImagePayload(uuid: UUID(), fileExtension: "png", thumbnailData: Data())
        let unavailable = await loader.preview(for: broken, assetsDirectory: nil)
        XCTAssertNil(unavailable)
    }

    func testEnterPasteUsesLocalKeyMonitorLikeTheBottomStrip() throws {
        // The bottom strip's proven Enter path: a local NSEvent keyDown
        // monitor matching Return(36)/NumpadEnter(76), swallowing the event
        // when a row is hovered. SwiftUI `.onKeyPress` + focus never worked
        // reliably on the non-activating island panel (system beep).
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("Sources/Sidekey/History/HistoryHoverView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(source.contains("addLocalMonitorForEvents(matching: .keyDown)"))
        XCTAssertTrue(source.contains("HistoryKeyDecision.action("))
        XCTAssertEqual(HistoryKeyDecision.returnKeyCode, 36)
        XCTAssertEqual(HistoryKeyDecision.keypadEnterKeyCode, 76)
        XCTAssertFalse(
            source.contains("onKeyPress"),
            "Replaced by the local key monitor — keep one Enter path only."
        )
    }

    func testRowsHaveNoExpandAffordance() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("Sources/Sidekey/History/HistoryHoverView.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(
            source.contains("ExpandIconButton"),
            "Hover rows must not carry the ↗ expand button — the hover preview replaced it."
        )
        XCTAssertFalse(
            source.contains("onExpand"),
            "The expand chain is removed end-to-end."
        )
    }

    func testViewRendersWithoutCrashing() {
        let view = HistoryHoverView(
            mode: .constant(.drop),
            cards: [
                .drop(.init(
                    id: 1,
                    createdAt: Date(timeIntervalSince1970: 1),
                    formattedText: "Meeting intro paragraph.",
                    targetApp: "Telegram"
                ))
            ],
            targetAppName: "Telegram",
            onSelectMode: { _ in },
            onCopy: { _ in },
            onPreviewAnchorChange: { _, _ in },
            onPaste: { _ in }
        )
        let hosting = NSHostingController(rootView: view)
        XCTAssertNotNil(hosting.view)
    }
}
