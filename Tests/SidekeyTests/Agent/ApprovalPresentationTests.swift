import XCTest
@testable import Sidekey

final class ApprovalPresentationTests: XCTestCase {
    private func card(_ tool: String, _ input: [String: Any], summary: String = "") throws -> PermissionPrompt {
        let data = try JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes])
        return PermissionPrompt(id: "fixture", toolName: tool, summary: summary, inputJSON: String(decoding: data, as: UTF8.self))
    }

    private func check(_ prompt: PermissionPrompt, _ strings: String..., line: UInt = #line) {
        let visible = [prompt.heading, prompt.title, prompt.subtitle, prompt.attachmentPath ?? "", prompt.detail]
            .joined(separator: "\n")
        for value in strings { XCTAssertTrue(visible.contains(value), "Missing \(value) in \(visible)", line: line) }
    }

    func testNamesComeOnlyFromTheToolDeclaration() throws {
        for (name, expected) in [
            ("codex_apps__google_calendar_create_event", "Google Calendar · Create event"),
            ("codex_apps__notion_notion_create_pages", "Notion · Create pages"),
            ("codex_apps__atlassian_createjiraissue", "Jira · Create issue"),
            ("codex_apps__atlassian_updateconfluencecontent", "Confluence · Update content"),
            ("codex_apps__github_create_pull_request", "GitHub · Create pull request"),
            ("codex_apps__sites_deploy_site_version", "Sites · Deploy site version"),
            ("codex_apps__new_service_send_message", "New service · Send message"),
            ("plugin_slack_slack__slack_post_message", "Slack · Post message"),
            ("claude_ai_Google_Drive__shareFile", "Google Drive · Share file"),
            ("post_room__create_post_draft", "Post Room · Create post draft")
        ] {
            let item = try card("mcp__" + name, ["title": "Gmail", "body": "Telegram"])
            XCTAssertEqual(item.heading, expected)
            XCTAssertFalse(item.isGmail)
            XCTAssertNotEqual(item.icon, "paperplane.fill")
        }
        let other = try card("mcp__unknown__delete_entry", ["from": "gmail", "url": "https://github.com"])
        XCTAssertNil(other.tool?.asset)
        XCTAssertEqual(other.icon, "trash.fill")
        XCTAssertFalse(other.isGmail)
    }

    func testUnknownMCPKeepsNestedDataAndUntrustedTargets() throws {
        let prompt = try card("mcp__news_desk__publish_update", [
            "to": "actual@example.test", "payload": ["body": ["content": "Article"], "format": "plain"],
            "attachments": [["filename": "Brief.pdf", "url": "https://example.test/a"], ["url": "https://example.test/b"]],
            "allow_external": false, "opaquePolicy": ["threshold": 0, "flags": [1, 2]],
            "response_fields": ["preserved"], "future": NSNull(), "clear": "", "empty": [] as [Any]
        ], summary: "Alias")
        check(prompt, "Alias", "actual@example.test", "Article", "Brief.pdf", "https://example.test/a",
              "https://example.test/b", "Allow external: no", "Threshold: 0", "Flags: 1, 2",
              "preserved", "Future: null", "Clear: \"\"", "Empty: []")
        XCTAssertFalse(prompt.detail.contains("{"))
        let malformed = PermissionPrompt(id: "x", toolName: "mcp__new__rewrite", summary: "", inputJSON: "[1,2]")
        XCTAssertEqual(malformed.detail, "[1,2]")
    }

    func testAccessScheduleTicketPublishingAndDraft() throws {
        let share = try card("mcp__codex_apps__google_drive_share_file", [
            "permission": "owner", "url": "https://example.test/a", "user_email": "a@example.test",
            "anyone_at_company": true, "send_notification_email": false
        ])
        check(share, "owner", "https://example.test/a", "a@example.test", "Anyone at company: yes", "Send notification email: no")
        let event = try card("mcp__codex_apps__google_calendar_create_event", [
            "title": "Planning", "start_time": "10:00", "end_time": "11:00", "timezone_str": "Europe/Moscow",
            "attendees": ["a@example.test", "b@example.test"], "guests_can_modify": true, "notify": false,
            "reminders": ["overrides": [["method": "popup", "minutes": 12]]]
        ])
        check(event, "Planning", "10:00", "11:00", "Europe/Moscow", "a@example.test", "b@example.test",
              "Guests can modify: yes", "Notify: no", "popup", "12")
        let ticket = try card("mcp__codex_apps__linear_save_issue", [
            "id": "T-1", "assignee": "Owner", "dueDate": "2026-12-20",
            "patch": [["op": "replace", "old_string": "old", "new_string": "new", "replace_all": true]]
        ])
        check(ticket, "T-1", "Owner", "2026-12-20", "Old string: old", "New string: new", "Replace all: yes")
        let post = try card("mcp__post_room__create_post_draft", ["status": "published", "title_ru": "Заметка",
            "body_ru": "Текст", "body_en": "Text", "planned_at": "20:00"])
        check(post, "published", "Заметка", "Текст", "Text", "20:00")
        let draft = try card("mcp__codex_apps__gmail_create_draft", [
            "subject": "Agenda", "to": "a@example.test", "payload": ["mime_type": "text/html",
            "body": ["content": "<p>Today<br>Tomorrow</p>"]], "attachment_files": ["Plan.pdf"]
        ])
        check(draft, "Create draft", "Agenda", "a@example.test", "Today\nTomorrow", "Plan.pdf")
        XCTAssertEqual(draft.verb, "Create draft")
    }

    func testScheduleUsesOriginalTimeAndPrecisionOnlyInDateFields() throws {
        let start = "2026-12-17T15:00:00.250+03:00"
        let end = "2026-12-17T15:30:00+03:00"
        let event = try card("mcp__codex_apps__google_calendar_create_event", [
            "start_time": start, "end_time": end, "timezone_str": "Europe/Moscow", "description": start
        ])
        check(event, "17 Dec 2026, 15:00:00.250–15:30:00 UTC+03:00", "Europe/Moscow", "Description: " + start)
        let post = try card("mcp__post_room__create_post_draft", [
            "planned_at": "2026-12-18T10:00:00+03:00", "body_ru": end, "scheduled_at": "2026-01-03T08:01Z"
        ])
        check(post, "18 Dec 2026, 10:00:00 UTC+03:00", end, "3 Jan 2026, 08:01 UTC")
        let crossing = try card("mcp__new__create_event", [
            "start_time": start, "end_time": "2026-12-18T02:05:00-05:00", "planned_at": "next week"
        ])
        check(crossing, "17 Dec 2026, 15:00:00.250 UTC+03:00", "18 Dec 2026, 02:05:00 UTC-05:00", "next week")
        check(try card("mcp__jira__edit_issue", ["assignee": ["name": "Design"]]), "Assignee: Design")
        check(try card("mcp__jira__edit_issue", ["assignee": ["name": "Design", "id": "x"]]), "Design", "ID: x")
    }

    func testNativeToolsKeepExtraArgumentsAndDestructiveEdits() throws {
        let command = try card("Bash", ["command": "tool", "args": ["--force", "one two"],
                                       "cwd": "/demo", "run_in_background": true])
        check(command, "tool", "--force", "one two", "/demo", "Run in background: yes")
        check(try card("Edit", ["file_path": "/demo/test", "old_string": "A", "new_string": "B",
                                "replace_all": true]), "/demo/test", "- A", "+ B", "Replace all: yes")
        check(try card("NotebookEdit", ["notebook_path": "/demo/a.ipynb", "cell_id": "c1", "edit_mode": "delete"]),
              "a.ipynb", "c1", "delete")
        check(try card("Write", ["file_path": "/demo/zero", "content": "", "overwrite": true]),
              "/demo/zero", "Content: \"\"", "Overwrite: yes")
        check(try card("CustomAction", ["nested": ["flag": false]]), "Custom action", "Flag: no")
    }

    func testCodexPresentationKeepsCommandContextAndMixedFileOperations() throws {
        let rpc = CodexApprovals(workspace: URL(fileURLWithPath: "/workspace"), names: AgentNameIndex())
        func question(_ method: String, _ params: [String: Any]) throws -> PermissionPrompt {
            guard case .ask(.permissionRequest(let id, let name, let summary, let input)) =
                rpc.question(method, id: 1, params) else { throw NSError(domain: "No approval produced", code: 1) }
            return PermissionPrompt(id: id, toolName: name, summary: summary, inputJSON: input)
        }
        let shell = try question("item/commandExecution/requestApproval", ["command": "tool --write",
            "cwd": "/demo", "additionalPermissions": ["network": ["enabled": true]], "itemId": "routing-only"])
        check(shell, "tool --write", "/demo", "Network", "Enabled: yes")
        XCTAssertFalse(shell.detail.contains("routing-only"))
        rpc.observe("item/started", ["type": "fileChange", "id": "f", "changes": [
            ["path": "/demo/old", "kind": ["type": "delete"]],
            ["path": "/demo/current", "kind": ["type": "update", "move_path": "/demo/new"], "diff": "-A\n+B"]
        ]])
        check(try question("item/fileChange/requestApproval", ["itemId": "f", "grantRoot": "/other"]),
              "Change 2 files", "Delete\n/demo/old", "Edit\n/demo/current", "/demo/new", "-A\n+B", "/other")
    }

    func testClaudeProtocolAndCodexReachSameCardWithLongText() throws {
        let text = String(repeating: "Long body ", count: 800) + "End marker"
        let params = ["channel": "design", "text": text]
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: params), as: UTF8.self)
        let folder = URL(fileURLWithPath: "/workspace")
        let gate = ClaudeActionGate(workspace: folder, names: AgentNameIndex())
        _ = gate.request(id: "local", tool: "mcp__slack__post_message", summary: "", inputJSON: payload)
        guard case .ask(.permissionRequest(_, let name, let summary, let input)) = gate.statusTimedOut().first else {
            return XCTFail("Expected a synthetic card")
        }
        XCTAssertEqual(input, payload)
        let first = PermissionPrompt(id: "a", toolName: name, summary: summary, inputJSON: input)
        let rpc = CodexApprovals(workspace: folder, names: AgentNameIndex())
        let result = rpc.question("mcpServer/elicitation/request", id: 4, [
            "serverName": "codex_apps", "_meta": ["codex_approval_kind": "mcp_tool_call",
                "tool_name": "slack_post_message", "tool_params": params] as [String: Any]
        ])
        guard case .ask(.permissionRequest(_, let tool, let target, let json)) = result else { return XCTFail() }
        let second = PermissionPrompt(id: "b", toolName: tool, summary: target, inputJSON: json)
        for card in [first, second] {
            XCTAssertEqual(card.heading, "Slack · Post message")
            XCTAssertEqual(card.title, "design")
            XCTAssertEqual(card.detail, text)
        }
    }
}
