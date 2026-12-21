import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// The island window is always dark, so error text is always light, while the
/// desktop under it can be any color.
@MainActor
final class StateErrorContrastTests: XCTestCase {
    func testRetryableErrorDoesNotAddAnInertButton() {
        func height(retryable: Bool, actions: [UIAction]? = nil) -> CGFloat {
            let block = StateErrorBlock(actions: actions, message: "Failed", retryable: retryable)
            return NSHostingView(rootView: StateErrorView(block: block).frame(width: 336)).fittingSize.height
        }
        let retry = UIAction(type: .retry, label: "Retry")
        let plain = height(retryable: false)
        XCTAssertEqual(height(retryable: true), plain)
        XCTAssertEqual(height(retryable: true, actions: [retry]), plain)

        let copy = UIAction(type: .copy, label: "Copy", payload: .string("Result"))
        let open = UIAction(type: .open, label: "Open", url: URL(string: "https://example.com"))
        XCTAssertEqual(AgentActionButtonRow(actions: [copy, retry, open]).actions, [copy, open])
    }

    func testErrorTextIsReadableOverLightAndDarkDesktops() throws {
        for (name, desktop) in [("white", Color.white), ("blue", Color(red: 0.66, green: 0.75, blue: 0.88)), ("black", .black)] {
            XCTAssertGreaterThan(try contrast(over: desktop, name: name), 4.5, name)
        }
    }

    /// Contrast of the brightest text pixel against the card surface.
    private func contrast(over desktop: Color, name: String) throws -> Double {
        let block = StateErrorBlock(title: "Agent error", subtitle: "native_agent",
                                    message: AgentActionReceipt.unconfirmedMessage, code: "native_agent", retryable: true)
        let host = NSHostingView(rootView: StateErrorView(block: block).frame(width: 336).padding(16).background(desktop))
        host.appearance = NSAppearance(named: .darkAqua)
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let output = ProcessInfo.processInfo.environment["WHYTAP_ACCEPT_PREVIEWS"] {
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: output).appendingPathComponent("error-\(name).png"))
        }
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        func luminance(_ x: CGFloat, _ y: CGFloat) throws -> Double {
            let color = try XCTUnwrap(bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
            func linear(_ v: CGFloat) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        }
        let surface = try luminance(340, 24)
        var text = surface
        for y in stride(from: 24, to: host.bounds.height - 24, by: 0.5) {
            for x in stride(from: 27, to: 200, by: 0.5) { text = max(text, try luminance(x, y)) }
        }
        return (text + 0.05) / (surface + 0.05)
    }
}
