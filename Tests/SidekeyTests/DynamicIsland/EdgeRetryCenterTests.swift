import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeRetryCenterTests: XCTestCase {
    func testRetryAndCloseStayCenteredWithoutAnExtraOrb() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil })
        let bridge = IslandHoverHitBridge()
        let prefs = DisplayPreferences(defaults: defaults)
        var presentation: EdgePresentation?
        var actions = IslandActions.noOp
        var retries = 0, dismissals = 0
        actions.retryDelivery = { retries += 1 }
        actions.dismissDeliveryFailure = { dismissals += 1 }
        let view = IslandView(compactHeight: 38, edge: .init(side: .top, fraction: 0.5),
                              onEdgeChange: { presentation = $0 },
                              appState: state, hoverHitBridge: bridge, actions: actions,
                              agentFlow: flow, displayPreferences: prefs,
                              hoverLayout: HoverLayoutStore(defaults: defaults))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: IslandHoverPanelHitZone.hostWidth(compactWidth: 310), height: 671),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
        for (index, message) in ["Smart failed", "Couldn't paste — app not in front", String(repeating: "Long error ", count: 8)].enumerated() {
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
                    XCTAssertLessThan(close.maxX, retry.minX)
                    XCTAssertEqual(close.minX - rect.minX, 12, accuracy: 0.5)
                    XCTAssertEqual(rect.maxX - retry.maxX, 12, accuracy: 0.5)
                    let gap = CGPoint(x: close.maxX + 4, y: retry.midY)
                    XCTAssertFalse(bridge.mouseDown(at: gap, in: window, allowed: true))
                    func click(_ target: CGRect) {
                        let point = CGPoint(x: target.midX, y: target.midY)
                        XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: true))
                        bridge.mouseUp(at: point, in: window, allowed: true)
                    }
                    click(retry)
                    XCTAssertEqual(retries, index + 1)
                    XCTAssertEqual(dismissals, index)
                    click(close)
                    XCTAssertEqual(retries, index + 1)
                    XCTAssertEqual(dismissals, index + 1)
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
                let axis = host.bounds.height - retry.midY
                XCTAssertEqual(axis, crop.midY, accuracy: 0.75)
                let surface = try XCTUnwrap(presentation)
                XCTAssertTrue(surface.showsRow)
                let leading = surface.row(in: host.bounds).width - IslandFrameLayout.rightSideWidth
                if leading == 0 {
                    // The activity light lives at the screen boundary. A second
                    // orb or a blank leading capsule must not reappear here.
                    XCTAssertLessThan(peak, 0.05)
                    let background = try XCTUnwrap(image.colorAt(x: Int(width * scale / 2), y: image.pixelsHigh / 2))
                    XCTAssertLessThan(background.alphaComponent, 0.05)
                } else {
                    XCTAssertEqual(leading, width)
                    XCTAssertGreaterThan(peak, 0.35)
                    let ring = brightness.indices.filter { brightness[$0] >= 0.75 * peak }
                    let center = CGFloat(try XCTUnwrap(ring.first) + XCTUnwrap(ring.last) + 1) / (2 * scale)
                    XCTAssertEqual(center, axis, accuracy: 0.75)
                }
            }
        }
    }
}
