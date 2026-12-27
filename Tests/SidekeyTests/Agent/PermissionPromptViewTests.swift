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
        let notion = prompt("mcp__notion__create_page", "", [
            "parent": ["data_source_id": "abc"], "connector": "Notion 2",
            "pages": [["properties": ["html": "<b>Keep this literal</b>"], "content": "Body\ntext"]]
        ])
        XCTAssertEqual(notion.title, "<b>Keep this literal</b>")
        XCTAssertTrue(notion.subtitle.contains("html"))
        for value in ["Notion 2", "Data source ID: abc", "Body\ntext"] { XCTAssertTrue(notion.detail.contains(value)) }

        let event = prompt("mcp__claude_ai_Google_Calendar__create_event", "",
                           ["title": "Созвон", "guests": ["a@b.c"], "notify": true, "minutes": 30])
        XCTAssertEqual(event.heading, "Google Calendar · Create event")
        XCTAssertEqual(event.title, "Созвон")
        for piece in ["a@b.c", "Notify: yes", "Minutes: 30"] { XCTAssertTrue(event.detail.contains(piece), piece) }

        let message = prompt("mcp__telegram__send_message", "Ирина\n@irina", ["chat": "12345", "text": "Привет", "silent": true])
        XCTAssertEqual([message.title, message.subtitle, message.detail], ["Ирина", "@irina", "Silent: yes\n\nПривет"])
        let unresolved = prompt("mcp__telegram__send_message", "Unverified", ["chat_id": 42, "text": "Hi"])
        XCTAssertEqual([unresolved.title, unresolved.detail], ["42", "Hi"])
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
        let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/UsefulLinkIcons")
        ProviderBrandIconAsset.setResourceDirectoryForTesting(assets)
        CalendarSourceLogo.resourceDirectoryForTesting = assets
        defer {
            ProviderBrandIconAsset.setResourceDirectoryForTesting(nil)
            CalendarSourceLogo.resourceDirectoryForTesting = nil
        }
        let gmail = "mcp__codex_apps__gmail_send_email"
        let examples: [(String, Int, PermissionPrompt)] = [
            ("gmail-personal", 336, prompt("mcp__gmail__send_email", "", [
                "connector": "Gmail 2", "to": ["anna@example.test", "linda@example.test"],
                "cc": ["team@example.test"], "bcc": ["archive@example.test"],
                "subject": "Обновление макета", "body": "Добрый день!\n\nОбложка готова. Проверьте, пожалуйста."
            ])),
            ("gmail-narrow", 260, prompt("mcp__gmail__send_email", "", [
                "connector": "Gmail", "to": (1...8).map { "designer-\($0)@example.test" },
                "subject": "Обновление макета и изменения в расписании проекта", "body": long
            ])),
            ("slack-personal", 336, prompt("mcp__slack__slack_post_message", "", [
                "connector": "Slack", "channel": "#design (C1234567890)", "from": "sam · Mobile", "text": "Проверьте, пожалуйста, новую обложку."
            ])),
            ("notion-personal", 336, prompt("mcp__notion__create_page", "", [
                "connector": "Notion", "parent": ["page_id": "aba16246-a070-4894-afbb-46527487c9dc"],
                "pages": [["properties": ["title": "Итоги встречи"], "content": "Проверить обложку до пятницы."]]
            ])),
            ("gmail", 336, prompt(gmail, "", [
                "to": "test@example.com", "subject": "", "response_fields": ["id", "label_ids"],
                "payload": ["mime_type": "text/html", "charset": "UTF-8",
                            "body": ["content": "<p>Проверка отправки из Gmail.</p>"]]
            ])),
            ("gmail-files", 336, prompt(gmail, "", [
                "to": "team@example.test", "from_address": "design@example.test",
                "cc": "editor@example.test", "bcc": "archive@example.test",
                "subject": "Новая обложка", "attachment_files": ["Обложка.pdf"],
                "payload": ["mime_type": "text/html", "body": [
                    "content": #"<p>Добрый день!<br>В приложении — макет обложки.</p><a href="https://example.test/cover">История изменений</a>"#
                ]]
            ])),
            ("calendar", 336, prompt("mcp__codex_apps__google_calendar_create_event", "", [
                "title": "Обсуждение макета", "start_time": "2026-12-17T15:00:00", "end_time": "2026-12-17T15:30:00",
                "timezone_str": "Europe/Moscow", "attendees": ["team@example.test"], "notify": true,
                "visibility": "private", "guests_can_modify": false
            ])),
            ("share", 336, prompt("mcp__codex_apps__google_drive_share_file", "", [
                "user_email": "editor@example.test", "permission": "writer", "anyone_at_company": false,
                "url": "https://example.test/brief", "send_notification_email": true
            ])),
            ("issue", 336, prompt("mcp__codex_apps__atlassian_createjiraissue", "", [
                "summary": "Проверить новую обложку", "projectKey": "DEMO", "issueType": "Task", "priority": "High",
                "assignee": ["name": "Design"], "description": "Сверить текст и отступы."
            ])),
            ("publish", 336, prompt("mcp__post_room__create_post_draft", "", [
                "title_ru": "Новости проекта", "status": "ready", "planned_at": "2026-12-18T10:00:00+03:00",
                "body_ru": "В пятницу покажем новый дизайн."
            ])),
            ("github", 336, prompt("mcp__codex_apps__github_create_pull_request", "", [
                "repository_full_name": "demo/site", "title": "Update header", "base": "main",
                "head": "header", "draft": true, "body": "Align the navigation."
            ])),
            ("unknown", 336, prompt("mcp__news_desk__publish_update", "", [
                "title": "Зимний выпуск", "audience": "public", "overwrite": true,
                "attachments": [["name": "Макет.pdf", "url": "https://example.test/design"]],
                "custom_policy": ["notify": false, "delay": 10], "text": "Материалы к выпуску."
            ])),
            ("mixed", 336, prompt("Files", "", [
                "changes": [["kind": "delete", "path": "/demo/old.txt"],
                            ["kind": "update", "path": "/demo/site.txt", "diff": "-draft\n+published"]]
            ])),
            ("message", 336, prompt("mcp__telegram__send_message", user, ["chat": "12345", "text": "Привет! Встречаемся в 15:00?"])),
            ("attachment", 336, prompt("mcp__telegram__send_file", user, ["chat": "12345", "path": "/srv/team/Макет.pdf", "caption": "Ира, отправляю макет."])),
            ("event", 336, prompt("mcp__claude_ai_Google_Calendar__create_event", "", ["title": "Созвон по макету", "start": "2026-12-17 15:00", "minutes": 30])),
            ("command", 336, prompt("Bash", "Удалить старую сборку", ["command": "rm -rf ~/Projects/site/build"])),
            ("file", 336, prompt("Edit", "", ["file_path": "/demo/notes/plan.md", "old_string": "Срок: среда", "new_string": "Срок: пятница"])),
            ("long", 336, prompt("mcp__telegram__send_message", user, ["chat": "12345", "text": long])),
            ("narrow", 260, prompt("mcp__telegram__send_message", user, ["chat": "12345", "text": String(repeating: "а", count: 4096)])),
        ]
        for (name, width, prompt) in examples {
            let keys = AgentApprovalKeys()
            keys.present(prompt, flags: { [] }) { _ in XCTFail() }
            defer { keys.dismiss() }
            let view = PermissionPromptView(prompt: prompt, keys: keys).frame(width: CGFloat(width)).padding(12)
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
