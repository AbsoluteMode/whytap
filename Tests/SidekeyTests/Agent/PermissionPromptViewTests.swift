import SwiftUI
import XCTest
@testable import Sidekey

/// The approval card's words and size for each kind of action.
/// `WHYTAP_APPROVAL_RENDER_DIR` saves the pictures for review.
// WHY: .project-docs/decisions/2026-12-13-agent-accept.md
@MainActor
final class PermissionPromptViewTests: XCTestCase {
    private func prompt(_ tool: String, _ summary: String = "", _ input: [String: Any]) -> PermissionPrompt {
        let data = try! JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])
        return PermissionPrompt(id: "fixture", toolName: tool, summary: summary, inputJSON: String(decoding: data, as: UTF8.self))
    }

    func testEveryArgumentIsVisible() {
        let event = prompt("mcp__claude_ai_Google_Calendar__create_event", "",
                           ["title": "Созвон", "guests": ["a@b.c"], "notify": true, "minutes": 30])
        XCTAssertEqual(event.heading, "Google Calendar · Create event")
        XCTAssertEqual(event.title, "Созвон")
        for piece in ["a@b.c", "Notify: yes", "Minutes: 30"] { XCTAssertTrue(event.detail.contains(piece), piece) }

        let message = prompt("mcp__telegram__send_message", "Ирина\n@irina", ["chat": "12345", "text": "Привет", "silent": true])
        XCTAssertEqual([message.title, message.subtitle, message.detail], ["Ирина", "@irina", "Silent: yes\n\nПривет"])
        let unknown = prompt("mcp__telegram__send_message", "", ["destination": "77", "text": "Привет"])
        XCTAssertTrue(unknown.detail.contains("Destination: 77"), "a recipient the card cannot name is still shown")

        let edit = prompt("Edit", "", ["file_path": "/Users/x/a.md", "old_string": "one\ntwo", "new_string": "three"])
        XCTAssertEqual(edit.title, "a.md")
        XCTAssertEqual(edit.detail, "/Users/x/a.md\n\n- one\n- two\n+ three")
        let files = prompt(PermissionPrompt.filesTool, "", ["changes": [["path": "/a/b.md", "kind": "delete"], ["path": "/a/c.md", "kind": "delete"]]])
        XCTAssertEqual(files.heading, "Delete 2 files")
        XCTAssertTrue(files.detail.contains("/a/b.md") && files.detail.contains("/a/c.md"))

        let command = prompt("Bash", "List files", ["command": "rm -rf build"])
        XCTAssertTrue(command.detail.hasPrefix("rm -rf build"), "the command comes before the agent's words about it")
        XCTAssertEqual(prompt("CronCreate", "", ["cron": "* * * * *"]).heading, "Cron create")
    }

    func testCardLayout() async throws {
        let long = String(repeating: "Собрал в одном месте всё, о чём договорились на встрече. Проверь, пожалуйста, ничего ли я не упустил.\n\n", count: 12)
        let user = "Ирина\n@irina"
        let examples: [(String, Int, PermissionPrompt)] = [
            ("message", 336, prompt("mcp__telegram__send_message", user, ["chat": "12345", "text": "Привет! Встречаемся в 15:00?"])),
            ("attachment", 336, prompt("mcp__telegram__send_file", user, ["chat": "12345", "path": "/srv/team/Макет.pdf", "caption": "Ира, отправляю макет."])),
            ("event", 336, prompt("mcp__claude_ai_Google_Calendar__create_event", "", ["title": "Созвон по макету", "start": "2026-12-17 15:00", "minutes": 30])),
            ("command", 336, prompt("Bash", "Удалить старую сборку", ["command": "rm -rf ~/Projects/site/build"])),
            ("file", 336, prompt("Edit", "", ["file_path": "/Users/maxim/notes/plan.md", "old_string": "Срок: среда", "new_string": "Срок: пятница"])),
            ("long", 336, prompt("mcp__telegram__send_message", user, ["chat": "12345", "text": long])),
            ("narrow", 260, prompt("mcp__telegram__send_message", user, ["chat": "12345", "text": String(repeating: "а", count: 4096)])),
        ]
        for (name, width, prompt) in examples {
            let view = PermissionPromptView(prompt: prompt, onAllow: {}, onDeny: {}).frame(width: CGFloat(width)).padding(12)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width + 24, height: 450),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(600))
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThan(host.fittingSize.height, 450, name)
            if let output = ProcessInfo.processInfo.environment["WHYTAP_APPROVAL_RENDER_DIR"] {
                host.setFrameSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: output).appendingPathComponent("card-\(name).png"))
            }
        }
    }

    func testSettingsWarnAboutBypassMode() throws {
        let name = "PermissionPromptViewTests.settings"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AgentSettingsStore(defaults: defaults, codexConfig: .init())
        let directory = ProcessInfo.processInfo.environment["WHYTAP_APPROVAL_RENDER_DIR"].map(URL.init(fileURLWithPath:))
        for (bypass, dark) in [(false, true), (true, true), (true, false)] {
            settings.bypassMode = bypass
            let view = AgentFeatureSettings(settings: settings).padding(20)
                .frame(width: 620, height: 190, alignment: .top).background(MacSettingsTheme.bgContent)
            try FeaturesFixture.render(view, size: NSSize(width: 620, height: 190), dark: dark,
                                       to: directory?.appendingPathComponent("settings-\(bypass ? "on" : "off")-\(dark ? "dark" : "light").png"))
        }
    }
}
