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

        func update(_ html: String) {
            coordinator.update(html: html, onHeight: { [weak self] in self?.height = $0 }, webView: web)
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
