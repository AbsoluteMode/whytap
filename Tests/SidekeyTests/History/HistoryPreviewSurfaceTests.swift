import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// The History preview sits left of the drawer, over whatever window is
/// there. On macOS 26+ it used the drawer's adaptive Regular glass, which
/// turned light over a bright window and left its white text unreadable.
// WHY: .project-docs/decisions/2026-11-30-history-preview-solid-plate.md
@MainActor
final class HistoryPreviewSurfaceTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private static func luminance(_ color: NSColor) -> CGFloat {
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
            + 0.0722 * linear(color.blueComponent)
    }

    // MARK: - Contract

    func test_the_plate_is_opaque_and_dark() throws {
        let fill = try XCTUnwrap(NSColor(HoverPreviewPlate.fill).usingColorSpace(.sRGB))
        XCTAssertEqual(fill.alphaComponent, 1, accuracy: 0.001, "nothing behind the preview can change it")
        XCTAssertLessThan(Self.luminance(fill), 0.05)
    }

    func test_preview_text_keeps_its_contrast_on_the_plate() throws {
        let fill = try XCTUnwrap(NSColor(HoverPreviewPlate.fill).usingColorSpace(.sRGB))
        // The dimmest preview text is white at 50% ("Image unavailable");
        // body text is white at 88%.
        for (opacity, minimum) in [(0.88, 7.0), (0.5, 4.5)] {
            let base = fill.redComponent
            let mixed = base + (1 - base) * opacity
            let text = NSColor(srgbRed: mixed, green: mixed, blue: mixed, alpha: 1)
            let ratio = (Self.luminance(text) + 0.05) / (Self.luminance(fill) + 0.05)
            XCTAssertGreaterThanOrEqual(ratio, minimum, "white at \(opacity)")
        }
    }

    func test_the_preview_does_not_use_glass_that_adapts_to_what_is_behind() throws {
        let preview = try source("Sources/Sidekey/History/HistoryHoverPreview.swift")
        XCTAssertFalse(preview.contains("islandHoverGlassSurface"))
        XCTAssertFalse(preview.contains("glassEffect"))
        XCTAssertFalse(preview.contains("Material)"))
        XCTAssertTrue(preview.contains(".hoverPreviewPlate(cornerRadius: 11)"))
    }

    // MARK: - Render

    private static func pngData(_ color: NSColor, side: Int) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private static func cards() throws -> [(String, HistoryStripCard)] {
        let date = Date(timeIntervalSince1970: 1)
        return [
            ("clipboard-text", .clipboard(.init(id: 1, createdAt: date, payload: .text(
                "Список покупок на неделю: хлеб, молоко и сыр.\nВторая строка, чтобы текст не помещался в ряд."
            )))),
            ("clipboard-image", .clipboard(.init(id: 2, createdAt: date, payload: .image(.init(
                uuid: UUID(), fileExtension: "png", thumbnailData: try pngData(.systemYellow, side: 64)
            ))))),
            ("clipboard-image-missing", .clipboard(.init(id: 3, createdAt: date, payload: .image(.init(
                uuid: UUID(), fileExtension: "png", thumbnailData: Data()
            ))))),
            ("clipboard-files", .clipboard(.init(id: 4, createdAt: date, payload: .fileURLs([
                URL(fileURLWithPath: "/Users/demo/Documents/Invoice.pdf"),
            ])))),
            ("drop", .drop(.init(id: 5, createdAt: date,
                                 formattedText: "A dictated note that is long enough\nto need a preview.",
                                 targetApp: "Notes"))),
            ("agent", .agent(.init(id: 6, createdAt: date, title: nil,
                                   responseMarkdown: "An agent answer\nwith a second line.", links: []))),
        ]
    }

    /// Colour of the plate just inside its top edge (padding, no content),
    /// with the bubble drawn over `backdrop` in a window of `appearance`.
    private func plateColor(
        _ card: HistoryStripCard, over backdrop: Color, appearance: NSAppearance.Name,
        saveTo url: URL? = nil
    ) throws -> NSColor {
        let inset: CGFloat = 24
        let scene = HistoryHoverPreviewBubble(card: card, assetsDirectory: nil)
            .padding(inset)
            .background(backdrop)
        let host = NSHostingView(rootView: scene)
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isKeyWindow)
        if let url {
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        let x = Int((size.width / 2) * scale)
        let y = Int((inset + 3) * scale)
        return try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
    }

    /// Every kind of preview draws the same dark plate over a white page and
    /// over a black one, in both macOS appearances. Offscreen windows only.
    /// `WHYTAP_HISTORY_PREVIEW_RENDER_DIR` also saves the images for review.
    func test_every_preview_is_the_same_dark_plate_over_any_window() throws {
        let directory = ProcessInfo.processInfo.environment["WHYTAP_HISTORY_PREVIEW_RENDER_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let expected = try XCTUnwrap(NSColor(HoverPreviewPlate.fill).usingColorSpace(.sRGB))
        for (name, card) in try Self.cards() {
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                for (backdropName, backdrop) in [("white", Color.white), ("black", Color.black)] {
                    let label = "\(name)-\(appearance == .aqua ? "light" : "dark")-over-\(backdropName)"
                    let color = try plateColor(
                        card, over: backdrop, appearance: appearance,
                        saveTo: directory?.appendingPathComponent("\(label).png")
                    )
                    XCTAssertEqual(color.redComponent, expected.redComponent, accuracy: 0.03, label)
                    XCTAssertEqual(color.greenComponent, expected.greenComponent, accuracy: 0.03, label)
                    XCTAssertEqual(color.blueComponent, expected.blueComponent, accuracy: 0.03, label)
                }
            }
        }
    }
}
