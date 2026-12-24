import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeRetryCenterTests: XCTestCase {
    func testRetryRingStaysOnButtonAxis() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
        let bridge = IslandHoverHitBridge()
        let prefs = DisplayPreferences(defaults: defaults)
        let view = IslandView(compactHeight: 38, edge: .init(side: .top, fraction: 0.5),
                              appState: state, hoverHitBridge: bridge, actions: .noOp,
                              agentFlow: flow, displayPreferences: prefs,
                              hoverLayout: HoverLayoutStore(defaults: defaults))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 910, height: 671),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
        for (index, message) in ["Couldn't paste — app not in front", "Whytap has focus", "Refocus the field"].enumerated() {
            state.phase = .recording
            flow.dropPhaseChanged(.recording)
            try await Task.sleep(for: .milliseconds(260))
            state.phase = .deliveryFailed
            flow.dropPhaseChanged(.deliveryFailed, failureMessage: message)
            for delay in [175, 350] {
                try await Task.sleep(for: .milliseconds(delay))
                host.layoutSubtreeIfNeeded()
                let rect = try XCTUnwrap(bridge.regionFrame(.deliveryFailure, in: window))
                let retry = try XCTUnwrap(bridge.targetFrame(.init(deliveryFailure: .retry), in: window))
                if delay == 350 {
                    let close = try XCTUnwrap(bridge.targetFrame(.init(deliveryFailure: .dismiss), in: window))
                    XCTAssertEqual(retry.midY, close.midY, accuracy: 0.5)
                    XCTAssertFalse(retry.intersects(close))
                    XCTAssertEqual(close.width, IslandDeliveryFailureView.closeWidth, accuracy: 0.5)
                    XCTAssertEqual(retry.width, IslandDeliveryFailureView.retryWidth, accuracy: 0.5)
                }
                let width = IslandFrameLayout.leftSideWidth
                let crop = CGRect(x: rect.minX.rounded() - width, y: 0,
                                  width: width + IslandDeliveryFailureView.faceWidth(message: message), height: 38)
                let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: crop))
                host.cacheDisplay(in: crop, to: image)
                let scale = CGFloat(image.pixelsHigh) / crop.height
                if let path = ProcessInfo.processInfo.environment["RING_DIR"] {
                    try image.representation(using: .png, properties: [:])?.write(
                        to: URL(fileURLWithPath: path).appendingPathComponent("pill-\(index)-\(delay).png"))
                }
                // During the insertion the whole surface fades. Measure the
                // brightest rim relative to that frame, never the outer border.
                let brightness = (0..<image.pixelsHigh).map { y in
                    (Int(width * scale / 4)..<Int(width * scale * 0.75)).reduce(CGFloat.zero) { peak, x in
                        guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return peak }
                        return max(peak, color.redComponent * color.alphaComponent)
                    }
                }
                let peak = try XCTUnwrap(brightness.max())
                XCTAssertGreaterThan(peak, 0.35)
                let ring = brightness.indices.filter { brightness[$0] >= 0.75 * peak }
                let center = CGFloat(try XCTUnwrap(ring.first) + XCTUnwrap(ring.last) + 1) / (2 * scale)
                let axis = host.bounds.height - retry.midY
                print("frame:", index, delay, "ring", center, "axis", axis)
                XCTAssertEqual(center, axis, accuracy: 0.75)
            }
        }
    }
}
