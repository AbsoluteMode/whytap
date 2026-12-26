import XCTest
import WebKit
@testable import Sidekey

@MainActor
final class DashWebViewTests: XCTestCase {
    func testHTMLIsAnAlternativeToWidgetsAndSurvivesRoundTrip() throws {
        let json = #"{"id":"proof","title":"Sales","html":"<h1>Report</h1>"}"#
        let board = try MonitorDashboard.decode(Data(json.utf8))
        XCTAssertEqual(board.html, "<h1>Report</h1>")
        XCTAssertEqual(board.preferredWidth, 760)
        XCTAssertEqual(board.preferredHeight, 440)
        XCTAssertTrue(board.widgets.isEmpty)
        XCTAssertEqual(try MonitorDashboard.decode(JSONEncoder().encode(board)), board)
        let small = #"{"id":"tiny","title":"Clock","preferredWidth":200,"preferredHeight":160,"html":"<b>10</b>"}"#
        XCTAssertEqual(try MonitorDashboard.decode(Data(small.utf8)).preferredWidth, 200)
    }

    func testRejectsAmbiguousEmptyOrInvalidDocuments() {
        for fields in [
            #""html":"  \n ""#, #""html":123"#, #""html":"ok","preferredWidth":-1"#,
            #""html":"ok","preferredHeight":10001"#, #""html":"ok","widgets":null"#,
            #""html":"ok","widgets":[{"id":"cpu","kind":"metric","title":"CPU"}]"#,
            #""widgets":[]"#
        ] {
            let json = #"{"id":"proof","title":"Sales",\#(fields)}"#
            XCTAssertThrowsError(try MonitorDashboard.decode(Data(json.utf8)), fields)
        }
    }

    func testPageIsIsolatedAndOnlyLocalPresentationSurvives() async throws {
        let fixture = Page(width: 540)
        defer { fixture.close() }
        XCTAssertFalse(fixture.web.configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(fixture.web.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        fixture.update("""
          <!doctype html><html lang="ru"><head>
          <meta http-equiv="refresh" content="0;url=about:blank">
          <link rel="preconnect" href="about:blank">
          <style>.ink { color: rgb(40, 50, 60) }</style></head>
          <body class="ink"><script>document.body.textContent = "Unexpected"</script>
          <iframe srcdoc="<p>Hidden</p>"></iframe><input type="file">
          <a href="about:blank" target="_blank">Тренд</a>
          <svg width="20" height="20"><circle cx="10" cy="10" r="9"/></svg></body></html>
          """)
        try await fixture.wait { fixture.height != nil }
        let result = try await fixture.web.evaluateJavaScript("""
          [document.documentElement.lang, document.body.textContent.trim(),
           getComputedStyle(document.body).color, document.querySelectorAll("svg circle").length,
           document.querySelectorAll("script,iframe,input,link,a[href],meta[http-equiv=refresh]").length,
           typeof window.webkit?.messageHandlers?.dashHeight].join("|")
          """)
        XCTAssertEqual(result as? String, "ru|Тренд|rgb(40, 50, 60)|1|0|undefined")
        XCTAssertEqual(fixture.web.url?.absoluteString, "about:blank")
    }

    func testNaturalHeightCanShrinkAndExpandWithoutReloadingUnchangedContent() async throws {
        let fixture = Page(width: 540)
        defer { fixture.close() }
        let html = """
          <style>main{height:130px} summary{height:28px} p{margin:0;height:210px}</style>
          <main></main><details><summary>More</summary><p>Details</p></details>
          """
        fixture.update(html)
        try await fixture.wait { fixture.height == 158 }
        _ = try await fixture.web.evaluateJavaScript("document.querySelector('summary').click()")
        try await fixture.wait { fixture.height == 368 }
        fixture.update(html)
        let opened = try await fixture.web.evaluateJavaScript("document.querySelector('details').open")
        XCTAssertEqual(opened as? Bool, true)
        _ = try await fixture.web.evaluateJavaScript("document.querySelector('summary').click()")
        try await fixture.wait { fixture.height == 158 }
        fixture.update("<main style='height:85px'></main>")
        try await fixture.wait { fixture.height == 85 }
    }

    func testLiveUpdatePreservesDisclosureStateAndSummaryFocusByID() async throws {
        let fixture = Page(width: 540)
        defer { fixture.close() }
        fixture.update("""
          <details id="sales"><summary tabindex="0">Sales</summary>12</details>
          <details id="cost"><summary>Cost</summary>10</details>
          """)
        try await fixture.wait { fixture.height != nil }
        _ = try await fixture.web.evaluateJavaScript("""
          document.querySelector("summary").click();
          document.querySelector("summary").focus()
          """)
        fixture.height = nil
        fixture.update("""
          <details id="cost" open><summary>Cost</summary>12</details>
          <details id="sales"><summary tabindex="0">New sales</summary>15</details>
          <details id="other" open><summary>Other</summary>5</details>
          """)
        try await fixture.wait { fixture.height != nil }
        let state = try await fixture.web.evaluateJavaScript("""
          [...document.querySelectorAll("details[open]")].map(item => item.id)
            .concat(document.activeElement.textContent).join("|")
          """)
        XCTAssertEqual(state as? String, "sales|other|New sales")
    }

    func testSelectionReportsOnlyTheQuoteAndClearsItWithoutRefreshingThePage() async throws {
        let fixture = Page(width: 540)
        defer { fixture.close() }
        let html = "<p>Доход вырос за месяц</p><div>\(String(repeating: "🌿", count: 501))</div>"
        var quotes: [String] = []
        fixture.update(html) { quotes.append($0) }
        try await fixture.wait { fixture.height != nil }
        let visible = try await fixture.web.evaluateJavaScript("typeof window.webkit?.messageHandlers?.dashSelection")
        XCTAssertEqual(visible as? String, "undefined")
        _ = try await fixture.web.evaluateJavaScript("""
            const text = document.querySelector("p").firstChild;
            window.getSelection().setBaseAndExtent(text, 6, text, 11)
            """)
        try await fixture.wait { quotes.last == "вырос" }
        fixture.update(html) { quotes.append($0) }
        let preserved = try await fixture.web.evaluateJavaScript("String(window.getSelection())")
        XCTAssertEqual(preserved as? String, "вырос")
        _ = try await fixture.web.evaluateJavaScript("window.getSelection().selectAllChildren(document.querySelector('div'))")
        try await fixture.wait { quotes.last?.count == 500 }
        XCTAssertEqual(quotes.last, String(repeating: "🌿", count: 500))
        _ = try await fixture.web.evaluateJavaScript("window.getSelection().removeAllRanges()")
        try await fixture.wait { quotes.last == "" }
        XCTAssertFalse(fixture.window.isVisible || fixture.window.isKeyWindow)
    }

    func testMixedPageDoesNotQuoteInputValuesOrPreviousRevisions() async throws {
        let fixture = Page(width: 540)
        defer { fixture.close() }
        let artwork = "<p>Illustration</p><input value='Private'>"
        let notes = "<p>Check billing</p><textarea>Draft</textarea>"
        var quotes: [String] = []
        fixture.update(notes, leadingDocument: artwork) { quotes.append($0) }
        try await fixture.wait { fixture.height != nil }
        _ = try await fixture.web.evaluateJavaScript("""
            const art = document.querySelector("article").shadowRoot;
            window.getSelection().selectAllChildren(art.querySelector("p"))
            """)
        try await fixture.wait { quotes.last == "Illustration" }
        _ = try await fixture.web.evaluateJavaScript("""
            const field = art.querySelector("input");
            field.focus(); field.select();
            document.dispatchEvent(new Event("selectionchange")); field.blur()
            """)
        try await fixture.wait { quotes.last == "" }
        _ = try await fixture.web.evaluateJavaScript("window.getSelection().selectAllChildren(document.querySelector('p'))")
        try await fixture.wait { quotes.last == "Check billing" }
        _ = try await fixture.web.evaluateJavaScript("window.getSelection().selectAllChildren(document.body)")
        try await fixture.wait { quotes.last == "" }
        _ = try await fixture.web.evaluateJavaScript("window.getSelection().selectAllChildren(document.querySelector('p'))")
        try await fixture.wait { quotes.last == "Check billing" }

        fixture.height = nil
        fixture.update("<p>Updated</p>") { quotes.append($0) }
        try await fixture.wait { fixture.height != nil && quotes.last == "" }
        _ = try await fixture.web.callAsyncJavaScript("""
            window.webkit.messageHandlers.dashSelection.postMessage([1, "Stale"]);
            window.getSelection().selectAllChildren(document.querySelector("p"));
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await fixture.wait { quotes.last == "Updated" }
        XCTAssertTrue(quotes.allSatisfy { ["Illustration", "Check billing", "", "Updated"].contains($0) })
        XCTAssertFalse(fixture.window.isVisible || fixture.window.isKeyWindow)
    }

    func testPersonalDashHasNoSelectionBridgeEvenAfterReusingAReviewView() async throws {
        let fixture = Page(width: 540)
        defer { fixture.close() }
        for enabled in [false, true, false] {
            fixture.height = nil
            let observe: ((String) -> Void)? = enabled ? { _ in } : nil
            fixture.update("<p>Report</p>", onSelection: observe)
            try await fixture.wait { fixture.height != nil }
            let installed = try await fixture.web.callAsyncJavaScript("""
                return !!window.webkit?.messageHandlers?.dashSelection;
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
            XCTAssertEqual(installed as? Bool, enabled)
        }
        XCTAssertFalse(fixture.window.isVisible || fixture.window.isKeyWindow)
    }

    func testExampleSnapshots() async throws {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_DASH_PREVIEW_DIR"] else { return }
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for name in ["print-sales", "golden-hour"] {
            let url = project.appendingPathComponent("docs/customization/dash-examples/\(name).html")
            let html = try String(contentsOf: url, encoding: .utf8)
            for width in [860, 400] {
                let fixture = Page(width: CGFloat(width))
                defer { fixture.close() }
                fixture.update(html)
                try await fixture.wait { fixture.height != nil }
                fixture.web.setFrameSize(NSSize(width: CGFloat(width), height: try XCTUnwrap(fixture.height)))
                let overflow = try await fixture.web.evaluateJavaScript("document.documentElement.scrollWidth - innerWidth")
                XCTAssertEqual(overflow as? Int, 0, "\(name) at \(width)")
                let image = try await fixture.web.takeSnapshot(configuration: nil)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name)-\(width).png"), options: .atomic)
            }
        }
    }

    @MainActor
    private final class Page {
        let coordinator = DashWebView.Coordinator()
        let window: NSWindow
        let web: WKWebView
        var height: CGFloat?

        init(width: CGFloat) {
            let frame = NSRect(x: 0, y: 0, width: width, height: 620)
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            web = coordinator.makeWebView(frame: frame)
            window.contentView?.addSubview(web)
        }

        func update(_ html: String, leadingDocument: String? = nil, onSelection: ((String) -> Void)? = nil) {
            coordinator.update(html: html, leadingDocument: leadingDocument, onHeight: { [weak self] in self?.height = $0 },
                               webView: web, onSelection: onSelection)
        }

        func wait(until ready: () -> Bool) async throws {
            let start = ContinuousClock.now
            while !ready() && ContinuousClock.now - start < .seconds(6) {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(ready(), "Last reported height: \(String(describing: height))")
        }

        func close() {
            DashWebView.dismantleNSView(web, coordinator: coordinator)
            window.close()
        }
    }
}
