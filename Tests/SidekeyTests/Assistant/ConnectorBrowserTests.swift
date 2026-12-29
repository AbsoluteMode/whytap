import XCTest
@testable import Sidekey

@MainActor
final class ConnectorBrowserTests: XCTestCase {
    func testBrowserMenuShowsDefaultOnceAndSkipsHelpersAndTestRunners() throws {
        let apps = [
            "/Applications/Safari.app": "com.apple.Safari",
            "/Applications/Mullvad Browser.app": "net.mullvad.mullvadbrowser",
            "/Applications/Dia.app": "company.thebrowser.dia",
            "/Duplicate/Dia.app": "company.thebrowser.dia",
            "/Applications/iTerm.app": "com.googlecode.iterm2",
            "/Applications/Hammerspoon.app": "org.hammerspoon.Hammerspoon",
            "/Test/Google Chrome for Testing.app": "com.google.chrome.for.testing"
        ]
        let options = ConnectorBrowser.options(
            defaultURL: URL(fileURLWithPath: "/Applications/Mullvad Browser.app"),
            handlers: apps.keys.sorted().map { URL(fileURLWithPath: $0) },
            identifier: { apps[$0.path] })
        XCTAssertEqual(options.map(\.name), ["Mullvad Browser (default)", "Dia", "Safari"])
        XCTAssertEqual(options.first?.browser, .system)
        let dia = try XCTUnwrap(options.first { $0.name == "Dia" })
        XCTAssertEqual(dia.browser.applicationURL?.path, "/Applications/Dia.app")
        let empty = ConnectorBrowser.options(defaultURL: nil, handlers: [], identifier: { _ in nil })
        XCTAssertEqual(empty.map(\.browser), [.system])
    }

    func testSelectedBrowserOnlyAndNoFallbackAfterLaunchFailure() async throws {
        let destination = try XCTUnwrap(URL(string: "https://example.com/login"))
        let application = URL(fileURLWithPath: "/Applications/Browser.app")
        let selected = ConnectorBrowser(applicationURL: application)
        var attempts: [URL?] = []
        let opened = await selected.open(destination) { url, app in
            XCTAssertEqual(url, destination)
            attempts.append(app)
            throw CocoaError(.fileNoSuchFile)
        }
        XCTAssertFalse(opened)
        XCTAssertEqual(attempts, [application])
        let systemOpened = await ConnectorBrowser.system.open(destination) { url, app in
            XCTAssertEqual(url, destination)
            attempts.append(app)
        }
        XCTAssertTrue(systemOpened)
        XCTAssertEqual(attempts, [application, nil])
    }

    func testUnsafeDestinationsAndCancelledAttemptsNeverLaunch() async throws {
        for raw in ["file:///tmp/file", "http://example.com", "https://name:pw@example.com/"] {
            let opened = await ConnectorBrowser.system.open(try XCTUnwrap(URL(string: raw))) { _, _ in
                XCTFail("Invalid destination")
            }
            XCTAssertFalse(opened)
        }
        let url = try XCTUnwrap(URL(string: "https://example.com"))
        let task = Task { @MainActor in
            await ConnectorBrowser.system.open(url) { _, _ in XCTFail("Cancelled sign-in") }
        }
        task.cancel()
        let opened = await task.value
        XCTAssertFalse(opened)
    }
}
