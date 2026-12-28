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

    func testAgentErrorsFitTheEdgeAndNotchPanels() async throws {
        for edge in [true, false] {
            let width = edge ? EdgeAnchor.answerWidth : IslandFrameLayout.agentAnswerPanelWidth
            let store = AskResponseStore()
            let detail = "Invalid structured answer. finish_answer.answer must be empty for status done. "
                + "Earlier file edits, commands or Whytap changes may have completed. Check before retrying."
            await store.consume(AsyncStream { stream in
                stream.yield(.error(code: "native_agent", message: detail, retryable: false))
                stream.finish()
            })
            let bridge = IslandHoverHitBridge()
            var reportedHeight: CGFloat = 0
            let panel = IslandAgentAnswerPanelView(responseStore: store, linksSelection: .init(), panelWidth: width)
                .environment(\.islandEdgeStyle, edge)
                .environment(\.islandAnswerHitBridge, bridge)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { reportedHeight = $0 }
                .environment(\.colorScheme, .dark)
                .transaction { $0.disablesAnimations = true }
            let host = NSHostingView(rootView: panel)
            let bounds = CGRect(x: -20_000, y: -20_000, width: width, height: IslandFrameLayout.agentAnswerZoneHeight)
            let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            defer { window.close() }

            for long in [false, true] {
                if long {
                    let message = String(repeating: "very_long_field", count: 30) + "\n" + String(repeating: detail + "\n", count: 24) + "End of error"
                    store.markErrorBlock(.init(title: "Agent error", subtitle: "Transcription failed", message: message, retryable: false))
                }
                for _ in 0..<4 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(15))
                }
                let size = host.fittingSize
                XCTAssertEqual(size.width, width, accuracy: 1)
                XCTAssertGreaterThan(size.height, long ? 400 : 70)
                XCTAssertLessThanOrEqual(size.height, long ? IslandFrameLayout.agentAnswerZoneHeight : 230)
                if !long {
                    XCTAssertEqual(reportedHeight, size.height, accuracy: 1)
                    XCTAssertNil(findScrollView(in: host))
                }
                window.setContentSize(size)
                host.layoutSubtreeIfNeeded()
                if long {
                    let scroll = try XCTUnwrap(findScrollView(in: host))
                    let document = try XCTUnwrap(scroll.documentView)
                    let clip = scroll.contentView
                    XCTAssertGreaterThan(document.bounds.height, clip.bounds.height)
                    XCTAssertLessThanOrEqual(document.bounds.width, clip.bounds.width + 1)
                    XCTAssertEqual(document.visibleRect.minY, 0, accuracy: 1)
                    clip.scroll(to: NSPoint(x: 0, y: document.bounds.height - clip.bounds.height))
                    scroll.reflectScrolledClipView(clip)
                    host.layoutSubtreeIfNeeded()
                    XCTAssertEqual(document.visibleRect.maxY, document.bounds.maxY, accuracy: 1)
                }
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                if edge {
                    // A second panel used to extend below the rim on short
                    // errors. Both edges must have the same, neutral stroke.
                    for y in [0, bitmap.pixelsHigh - 1] {
                        let rim = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: y)?.usingColorSpace(.sRGB))
                        XCTAssertGreaterThan(rim.alphaComponent, 0.95)
                        XCTAssertGreaterThan(rim.greenComponent, 0.20)
                        XCTAssertEqual(rim.redComponent, rim.greenComponent, accuracy: 0.07)
                    }
                }
                if let output = ProcessInfo.processInfo.environment["WHYTAP_ACCEPT_PREVIEWS"] {
                    let name = "error-\(edge ? "edge" : "notch")-\(long ? "long" : "short").png"
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                        .write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
                }
            }
            XCTAssertFalse(window.isVisible || window.isKeyWindow)
        }
    }

    private func findScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
            if let scroll = findScrollView(in: subview) { return scroll }
        }
        return nil
    }

    func testTelegramNoticesAtEdgeWidth() async throws {
        for issue in [AgentActionIssue.deliveryUnconfirmed, .connectorError] {
            let store = AskResponseStore()
            store.showTitle("Напиши в Telegram")
            await store.consume(AsyncStream { stream in
                stream.yield(issue.event)
                stream.finish()
            })
            let width = EdgeAnchor.answerWidth
            let view = IslandAgentAnswerPanelView(responseStore: store, linksSelection: .init(), panelWidth: width)
                .environment(\.islandEdgeStyle, true)
                .frame(width: width)
            let host = NSHostingView(rootView: view)
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, width, accuracy: 1)
            XCTAssertTrue((55...170).contains(host.bounds.height))
            XCTAssertNil(findScrollView(in: host))
            if let output = ProcessInfo.processInfo.environment["WHYTAP_ACCEPT_PREVIEWS"] {
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: output).appendingPathComponent(issue.rawValue + ".png"))
            }
        }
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
