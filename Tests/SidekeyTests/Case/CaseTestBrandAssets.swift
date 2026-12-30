import AppKit
import XCTest
@testable import Sidekey

/// The app bundles the agent marks. Standalone XCTest loads those same assets from the checkout.
@MainActor
func withBrandAssets(_ body: () throws -> Void) throws {
    var root = URL(fileURLWithPath: #filePath)
    while root.path != "/", !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
        root.deleteLastPathComponent()
    }
    ProviderBrandIconAsset.setResourceDirectoryForTesting(root.appendingPathComponent("Resources/UsefulLinkIcons"))
    defer {
        ProviderBrandIconAsset.setResourceDirectoryForTesting(nil)
        ProviderBrandIconAsset.clearCacheForTesting()
    }
    XCTAssertTrue(IslandCaseConnectedApps.usesAgentRing(CaseKnownClient.builtInOpenCode.identity))
    XCTAssertNil(IslandCaseConnectedApps.brandAsset(for: CaseKnownClient.builtInOpenCode.identity))
    // Every other Connect row draws a bundled brand mark, never the generic fallback.
    let outside = CaseKnownClient.connectableClients.filter { !IslandCaseConnectedApps.usesAgentRing($0.identity) }
    XCTAssertEqual(outside, [.claudeCode, .codex, .cursor])
    let assets = outside.compactMap { IslandCaseConnectedApps.brandAsset(for: $0.identity) }
    XCTAssertEqual(assets, ["claude-code", "codex", "cursor"])
    for asset in assets {
        let image = try XCTUnwrap(ProviderBrandIconAsset.image(named: asset, pointSize: 22))
        XCTAssertEqual(image.size, NSSize(width: 22, height: 22))
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        let inkPixels = (0..<bitmap.pixelsHigh).reduce(0) { count, y in
            count + (0..<bitmap.pixelsWide).filter {
                (bitmap.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.1
            }.count
        }
        XCTAssertGreaterThan(inkPixels, bitmap.pixelsWide * bitmap.pixelsHigh / 10,
                             "\(asset) must contain visible artwork, not an empty PDF mask")
    }
    try body()
}
