import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class IslandTileTitleTests: XCTestCase {
    func testMultiwordCapsuleTitlesPreserveSpacesWithoutForcedLineBreaks() {
        XCTAssertEqual(IslandHoverPanelControl.displayTitle("Input Language"), "Input Language")
        XCTAssertEqual(IslandHoverPanelControl.displayTitle("Drop Mode"), "Drop Mode")
        XCTAssertEqual(IslandHoverPanelControl.displayTitle("Output Language"), "Output Language")
    }

    func testCapsuleTitlesPreserveTheirOriginalCase() {
        XCTAssertEqual(IslandHoverPanelControl.displayTitle("Hotkeys"), "Hotkeys")
        XCTAssertEqual(IslandHoverPanelControl.displayTitle("Filler"), "Filler")
        XCTAssertEqual(IslandHoverPanelControl.displayTitle("Case"), "Case")
    }

    func testRealCapsulesKeepWholeWordsOnOneLineAtCompactWidths() throws {
        let tools: [HoverTool] = [.calendar, .settings, .subtitles, .translate, .dropMode, .outputLang]
        for width in [CGFloat(300), 310, 312, 325] {
            let tileWidth = IslandHoverControlsLayout.tileWidth(panelWidth: width)
            let tiles = tools.map { tool -> IslandHoverPanelControl in
                let info = HoverToolRegistry.info(for: tool)
                return IslandHoverPanelControl(title: info.title, systemImage: info.sfSymbol, pdfResource: nil,
                                               label: nil, circleSize: 30, accessibilityLabel: info.title,
                                               width: tileWidth, action: {})
            }
            let renderer = ImageRenderer(content: VStack(spacing: 0) {
                ForEach(tiles.indices, id: \.self) { tiles[$0] }
            }.background(Color.black))
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            if let path = ProcessInfo.processInfo.environment["EXODIA_CASE_PROOF_DIR"] {
                let url = URL(fileURLWithPath: path, isDirectory: true)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                try bitmap.representation(using: .png, properties: [:])?.write(to: url.appendingPathComponent("tiles-\(Int(width)).png"))
            }
            let stride = Int(IslandHoverPanelControl.tileHeight * renderer.scale)
            XCTAssertEqual(bitmap.pixelsHigh, stride * tiles.count)
            for (index, tile) in tiles.enumerated() {
                let rows = (0..<stride).filter { row in
                    // Only the white lettering, excluding the 30 pt disk and the outer rim.
                    (80..<(bitmap.pixelsWide - 5)).contains { x in
                        let ink = bitmap.colorAt(x: x, y: index * stride + row)?.usingColorSpace(.sRGB)
                        return (ink?.redComponent ?? 0) > 0.6
                    }
                }
                let height = try XCTUnwrap(rows.last) - (try XCTUnwrap(rows.first)) + 1
                XCTAssertEqual(height <= 28, !tile.title.contains(" "), "\(tile.title), \(width) pt, \(height) pixels")
            }
        }
    }
}
