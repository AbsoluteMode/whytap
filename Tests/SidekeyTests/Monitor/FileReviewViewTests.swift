import AppKit
import SwiftUI
import WebKit
import WhytapCaseKit
import XCTest
@testable import Sidekey

@MainActor
final class FileReviewViewTests: XCTestCase {
    func testOffscreenFileReview() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = ProcessInfo.processInfo.environment["WHYTAP_FEEDBACK_PREVIEW_DIR"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let planner = PlannerStore(url: folder.appendingPathComponent("planner.json"))
        let author = HandoffAuthor(provider: .codex, sessionID: UUID())
        let file = TodoHandoff(result: "В декабре продали на 18 % больше книг, чем в ноябре.",
                               check: ["Сверить продажи с отчётом магазина", "Проверить возвраты за декабрь"],
                               author: author)
        let task = PlannerTask(title: "Продажи книжного магазина", handoff: file)
        XCTAssertTrue(planner.saveTask(task))
        let answer = "Да, возвраты уже вычтены. Добавлю разбивку по неделям."
        let feedback = HandoffFeedback(taskID: task.id, snapshot: file, planner: planner, notify: {}) { _, _, _, _ in
            .replied(answer)
        }

        func show(_ name: String, _ scheme: ColorScheme, width: CGFloat = 640,
                  expanded: Bool = true, select: Bool = false) async throws {
            var height: CGFloat = 0
            let view = FileReviewView(feedback: feedback, title: task.title, onHeight: { height = $0 }, expanded: expanded)
            let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, scheme))
            let frame = NSRect(x: -22000, y: -22000, width: width, height: expanded ? 620 : 360)
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            host.layoutSubtreeIfNeeded()
            let deadline = ContinuousClock.now + .seconds(6)
            while height == 0 && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let web = try XCTUnwrap(page(in: host))
            XCTAssertGreaterThan(height, 0)
            window.setContentSize(NSSize(width: width, height: ceil(height)))
            host.layoutSubtreeIfNeeded()
            if select {
                let quote = try await web.evaluateJavaScript("""
                    window.getSelection().selectAllChildren(document.querySelector("p"));
                    String(window.getSelection())
                    """)
                XCTAssertEqual(quote as? String, file.result)
            }
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            XCTAssertFalse(window.isVisible || window.isKeyWindow)
            XCTAssertEqual(host.bounds.width, width, accuracy: 1)
            XCTAssertEqual(web.bounds.width, width, accuracy: 1)
            XCTAssertGreaterThan(web.bounds.height, 0)
            let bar = host.bounds.height - web.bounds.height
            XCTAssertTrue(expanded ? bar > 100 : (1...65).contains(bar))
            if let output {
                try await capture(host, web: web, to: output.appendingPathComponent("feedback-\(name).png"))
            }
        }

        try await show("quote-light", .light, select: true)
        XCTAssertNil(feedback.draft)
        XCTAssertTrue(feedback.add("Возвраты здесь уже учтены?", quote: file.result))
        XCTAssertTrue(feedback.add("Покажи продажи по неделям.", quote: nil))
        if output != nil { try await show("drafts-dark", .dark) }
        try await show("narrow-light", .light, width: 320)
        let draft = try XCTUnwrap(feedback.draft)
        XCTAssertEqual(draft.comments.compactMap(\.quote), [file.result])
        XCTAssertEqual(draft.comments.count, 2)
        let delivery = try XCTUnwrap(feedback.send(draft))
        await delivery.value
        XCTAssertEqual(feedback.batches.last?.reply, answer)
        if output != nil { try await show("reply-light", .light) }
        try await show("collapsed-dark", .dark, expanded: false)
        XCTAssertNil(feedback.draft)
        XCTAssertNil(feedback.error)
    }

    private func page(in view: NSView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        for child in view.subviews {
            if let web = page(in: child) { return web }
        }
        return nil
    }

    private func capture(_ host: NSView, web: WKWebView, to url: URL) async throws {
        // AppKit's offscreen cache omits WebKit's remote rendering layer.
        // Ask the actual page for its pixels and place them in its native frame.
        let page = try await web.takeSnapshot(configuration: nil)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        var rect = web.convert(web.bounds, to: host)
        if host.isFlipped { rect.origin.y = host.bounds.maxY - rect.maxY }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        page.draw(in: rect)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: url, options: .atomic)
    }
}
