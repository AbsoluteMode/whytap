import XCTest
@testable import Sidekey

final class NotificationCompatibilityTests: XCTestCase {
    func testNotificationFitsBesideHardwareCutoutAndOnExternalDisplays() {
        for x: CGFloat in [-1920, 0, 1920] {
            for inset: CGFloat in [0, 38] {
                let frame = NSRect(x: x, y: 0, width: 1920, height: 1080)
                let visible = NSRect(x: x, y: 52, width: 1920, height: 1028 - max(inset, 24))
                var screen = IslandScreenDescriptor(uuid: "fixture", frame: frame, visibleFrame: visible,
                    safeAreaTopInset: inset, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
                for side in [IslandPosition.left, .right, .top, .bottom] {
                    screen.edge = EdgeAnchor(side: side, fraction: 0.47)
                    let panel = IslandFrameLayout.notificationPanelFrame(on: screen)
                    XCTAssertGreaterThanOrEqual(panel.height, IslandNotificationPill.pillHeight * IslandNotificationPill.hoverScale)
                    XCTAssertEqual(panel.width, IslandNotificationPill.pillMaxWidth + IslandNotificationPill.panelLeadingOverflow)
                    XCTAssertTrue(visible.contains(panel))
                    XCTAssertFalse(panel.contains(screen.edge.orbCenter(in: visible)))
                }
            }
        }
    }

    func testEnlargedCardAndClickAreaFitInsidePanelAndReduceMotionKeepsOriginalSize() {
        for side in [IslandPosition.left, .right, .top, .bottom] {
            let insets = IslandNotificationPill.panelInsets(side: side)
            let layout = CGRect(x: insets.leading, y: insets.top,
                                width: IslandNotificationPill.pillMaxWidth, height: IslandNotificationPill.pillHeight)
            let panel = CGRect(origin: .zero, size: IslandNotificationPill.panelFrame(around: layout, side: side).size)
            let enlarged = IslandNotificationPill.visualFrame(for: layout, hovered: true, reduceMotion: false, side: side)
            XCTAssertEqual(enlarged.width, layout.width * 1.03, accuracy: 0.001)
            XCTAssertEqual(enlarged.height, layout.height * 1.03, accuracy: 0.001)
            XCTAssertTrue(panel.contains(enlarged))
            let x = side == .left ? layout.maxX + 1 : layout.minX - 1
            XCTAssertTrue(enlarged.contains(CGPoint(x: x, y: layout.midY)))
            XCTAssertEqual(IslandNotificationPill.visualFrame(for: layout, hovered: false, reduceMotion: false, side: side), layout)
            XCTAssertEqual(IslandNotificationPill.visualFrame(for: layout, hovered: true, reduceMotion: true, side: side), layout)
        }
    }

    @MainActor
    func testBuiltInCardsAndArchivedEventsUseWhytapWithoutChangingExternalLogos() throws {
        func glyph(_ event: LocalNotificationEvent) -> LogoGlyph {
            IslandNotificationPill.resolvedGlyph(for: event, imageExists: { ["whytap", "codex"].contains($0) })
        }

        let sources = [("builtin.drop", "Drop"), ("builtin.history", "History"),
                       ("builtin.meeting-ready", "Meeting Notes"), ("builtin.input-language", "Input language")]
        for (source, name) in sources {
            let event = LocalNotificationEvent(id: "fixture", source: source, sourceName: name,
                                               title: "Test", body: "", link: nil, timestamp: Date())
            XCTAssertEqual(glyph(event), .brandImage(name: "whytap"), source)
            let data = try JSONEncoder().encode(event)
            let restored = try JSONDecoder().decode(LocalNotificationEvent.self, from: data)
            XCTAssertNil(restored.customLogo)
            XCTAssertEqual(glyph(restored), .brandImage(name: "whytap"), source)
        }

        let external = LocalNotificationEvent(id: "fixture", source: "custom", sourceName: "Drop",
                                              title: "Test", body: "", link: nil, timestamp: Date())
        XCTAssertEqual(glyph(external), .initial("D"))
        let script = NotifyScript(id: "builtin.example", name: "Drop", command: ["/bin/echo"], logo: "codex")
        let payload = try JSONDecoder().decode(NotifyPayload.self, from: Data("{}".utf8))
        XCTAssertEqual(glyph(try .make(payload, script: script)), .brandImage(name: "codex"))
    }

    func testClaudeDesktopOnlyOpensAnExactExistingCodeSession() throws {
        let script = NotifyScript(id: "claude", name: "Claude Code", command: ["/bin/echo"])
        let session = "local_00000000-1111-2222-3333-444444444444"
        let link = "claude://code/continue?session=\(session)"
        func payload(_ link: String) throws -> NotifyPayload {
            try JSONDecoder().decode(NotifyPayload.self, from: JSONSerialization.data(withJSONObject: ["link": link]))
        }
        XCTAssertEqual(try LocalNotificationEvent.make(payload(link), script: script).link?.absoluteString, link)
        for invalid in ["claude://code/new", "claude://code/continue?session=last",
                        "claude://code/continue?session=unknown", "claude://code/continue?session=\(session)&q=run",
                        "claude://code/continue?session=\(session)&session=\(session)",
                        "claude://user@code/continue?session=\(session)", link + "#fragment",
                        "claude://claude.ai/new?q=run"] {
            XCTAssertThrowsError(try LocalNotificationEvent.make(payload(invalid), script: script), invalid)
        }
    }

    func testRetiredIconSourceAndPayloadBecomeCardsWithoutLosingLinksOrLabels() throws {
        let source = try JSONDecoder().decode(NotifyScript.self, from: Data(#"{"id":"codex","name":"Codex","command":["/bin/echo"],"presentation":"icon","logo":"codex"}"#.utf8))
        let payload = try JSONDecoder().decode(NotifyPayload.self, from: Data(#"{"id":"done","presentation":"icon","link":"codex://threads/session-123"}"#.utf8))
        let event = try LocalNotificationEvent.make(payload, script: source)
        XCTAssertEqual(event.title, "Codex")
        XCTAssertEqual(event.resolvedDuration, 8)
        XCTAssertEqual(event.customLogo, "codex")
        XCTAssertEqual(event.link?.absoluteString, "codex://threads/session-123")
        let sourceBytes = try JSONEncoder().encode(source)
        XCTAssertFalse(String(decoding: sourceBytes, as: UTF8.self).contains("presentation"))
        var archived = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(event)) as? [String: Any])
        archived["presentation"] = "icon"
        let restored = try JSONDecoder().decode(LocalNotificationEvent.self, from: JSONSerialization.data(withJSONObject: archived))
        XCTAssertEqual(restored, event)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(restored), as: UTF8.self).contains("presentation"))
    }

    func testCodexLinksOnlyAllowExistingSessionNavigation() throws {
        let script = NotifyScript(id: "x", name: "X", command: ["/bin/echo"])
        for link in ["codex://plugins/install/test", "codex://new?prompt=run", "codex://threads/new",
                     "codex://threads/id?prompt=run", "codex://threads/a/b", "codex://user@threads/id"] {
            let data = try JSONSerialization.data(withJSONObject: ["title": "X", "link": link])
            let payload = try JSONDecoder().decode(NotifyPayload.self, from: data)
            XCTAssertThrowsError(try LocalNotificationEvent.make(payload, script: script), link)
        }
    }
}
