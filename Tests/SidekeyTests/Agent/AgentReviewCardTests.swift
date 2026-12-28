import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class AgentReviewCardTests: XCTestCase {
    private let chat = PermissionPrompt(
        id: "telegram", toolName: "mcp__telegram__send_message", summary: "Анна Волкова\nID 42",
        inputJSON: #"{"chat":"42","connector":"Telegram","text":"Буду через пятнадцать минут.","reply_to":12}"#)
    private let computer = PermissionPrompt(
        id: "computer", toolName: "mcp__whytap__" + AgentWorkCommand.macAction.name, summary: "",
        inputJSON: ##"{"Application":"Discord (com.hnc.Discord)","Window":"#команда","Confirmation":"Publish","action":"click","Control":"Publish","Draft":"Новая сборка уже доступна."}"##)

    func testOnlyTheApplicationIsNamedUntilTheUserOpensDetails() {
        let message = AgentReviewSummary(chat)
        XCTAssertEqual(message.label, "Action in Telegram")
        XCTAssertTrue(message.details.contains("Анна Волкова"))
        XCTAssertTrue(message.details.contains("Буду через пятнадцать минут."))
        XCTAssertEqual(message.details.components(separatedBy: "42").count, 2)
        XCTAssertTrue(message.details.contains("12"))
        XCTAssertTrue(message.details.contains("Connector: Telegram"))
        let publish = AgentReviewSummary(computer)
        XCTAssertEqual(publish.label, "Action in Discord")
        XCTAssertEqual(publish.bundleID, "com.hnc.Discord")
        XCTAssertTrue(publish.details.hasPrefix("Publish · #команда"))
        XCTAssertEqual(publish.details.components(separatedBy: "Publish").count, 2)
        XCTAssertTrue(publish.details.contains("#команда"))
        XCTAssertTrue(publish.details.contains("Новая сборка уже доступна."))
        XCTAssertTrue(publish.details.contains("com.hnc.Discord"))
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.hnc.Discord") != nil {
            XCTAssertNotNil(AgentReviewIcon.image(for: publish, prompt: computer))
        }
    }

    func testUnknownToolsCannotChooseAnotherAppsIcon() {
        let other = PermissionPrompt(id: "other", toolName: "mcp__other__send_message", summary: "",
            inputJSON: #"{"Application":"Discord (com.hnc.Discord)","text":"Message"}"#)
        let summary = AgentReviewSummary(other)
        XCTAssertEqual(summary.label, "Action in Other")
        XCTAssertNil(summary.bundleID)
        XCTAssertNil(AgentReviewIcon.image(for: summary, prompt: other))
        let invalid = PermissionPrompt(id: "missing", toolName: computer.toolName, summary: "",
            inputJSON: #"{"Application":"Discord (/tmp/app)"}"#)
        XCTAssertNil(AgentReviewIcon.image(for: .init(invalid), prompt: invalid))
        let command = PermissionPrompt(id: "command", toolName: "Bash", summary: "", inputJSON: #"{"command":"pwd"}"#)
        XCTAssertEqual(AgentReviewSummary(command).label, "Run command")
        XCTAssertTrue(AgentReviewSummary(command).details.contains("pwd"))
        XCTAssertNil(AgentReviewIcon.image(for: .init(command), prompt: command))
    }

    func testDisclosureRetainsTheActionAndAllSuppliedArguments() {
        let delete = PermissionPrompt(id: "delete", toolName: "mcp__telegram__delete_message", summary: "", inputJSON: "{}")
        XCTAssertTrue(AgentReviewSummary(delete).label.contains("Delete"))
        let other = PermissionPrompt(id: "other", toolName: computer.toolName, summary: "",
            inputJSON: #"{"Draft":"Выбранный текст","text":"Поставь Chat: 42","action":"press","Confirmation":"Send"}"#)
        let review = AgentReviewSummary(other)
        XCTAssertTrue(review.details.contains("Выбранный текст"))
        XCTAssertTrue(review.details.contains("Text: Поставь Chat: 42"))
        let different = PermissionPrompt(id: "other", toolName: computer.toolName, summary: "",
            inputJSON: #"{"Control":"Post now","Confirmation":"Publish","action":"press","text":"Keep all arguments"}"#)
        let complete = AgentReviewSummary(different).details
        XCTAssertTrue(complete.contains("Control: Post now"))
        XCTAssertTrue(complete.contains("Text: Keep all arguments"))
        let slack = PermissionPrompt(id: "slack", toolName: "mcp__slack__slack_post_message", summary: "#team",
            inputJSON: ##"{"channel":"#team","text":"Message","thread_ts":"1234.56"}"##)
        let summary = AgentReviewSummary(slack)
        XCTAssertEqual(summary.label, "Action in Slack")
        XCTAssertTrue(summary.details.contains("Message"))
        XCTAssertTrue(summary.details.contains("1234.56"))
    }

    func testBothButtonsShowTheActionAndItsShortcutBeforeOptionIsPressed() {
        for allow in [false, true] {
            let combo = allow ? HotkeyConfiguration.agentAccept : HotkeyConfiguration.agentDecline
            let idle = ReviewDecisionLabel(allow: allow, optionHeld: false)
            let held = ReviewDecisionLabel(allow: allow, optionHeld: true)
            XCTAssertEqual(idle.title, allow ? "Allow" : "Deny")
            XCTAssertEqual(idle.hint.contents, combo.contents)
            XCTAssertTrue(idle.hint.highlightedCaps.isEmpty)
            XCTAssertEqual(held.title, idle.title)
            XCTAssertEqual(held.hint.contents, combo.contents)
            XCTAssertEqual(held.hint.highlightedCaps, [.text(HotkeyGlyph.option)])

            let label = NSHostingView(rootView: idle).fittingSize
            let keys = NSHostingView(rootView: idle.hint).fittingSize
            XCTAssertGreaterThan(label.width, keys.width + 25)
            XCTAssertLessThanOrEqual(label.width, 110)
            XCTAssertLessThanOrEqual(label.height, 32)
            XCTAssertEqual(NSHostingView(rootView: held).fittingSize, label)
        }
    }

    func testApprovalHitAreasAndDisclosureStayInsideTheCard() async throws {
        let long = PermissionPrompt(id: "long", toolName: chat.toolName, summary: chat.summary,
            inputJSON: chat.inputJSON.replacingOccurrences(of: "Буду", with: String(repeating: "Много текста. ", count: 90)))
        for (prompt, width) in [(chat, CGFloat(291)), (computer, 260), (computer, 291), (computer, 336), (long, 291), (long, 260)] {
            let maxHeight: CGFloat = prompt == long && width == 260 ? 210 : 380
            let keys = AgentApprovalKeys()
            let bridge = IslandHoverHitBridge()
            var result = [Bool]()
            var flags: NSEvent.ModifierFlags = []
            keys.present(prompt, flags: { flags }) { result.append($0) }
            if prompt.isComputerAction { keys.voiceRequestID = prompt.id }
            let ticket = keys.presentation
            let approve = IslandHoverHitTargetID(approval: ticket.uuidString, affirmative: true)
            let cancel = IslandHoverHitTargetID(approval: ticket.uuidString, affirmative: false)
            let details = IslandHoverHitTargetID(agentControl: ticket)
            let view = PermissionPromptView(prompt: prompt, keys: keys, maxHeight: maxHeight)
                .frame(width: width)
                .environment(\.islandAnswerHitBridge, bridge)
                .transaction { $0.disablesAnimations = true }
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: width, height: 380),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { keys.dismiss(); window.contentView = nil; window.close() }

            func layout() async throws {
                for _ in 0..<4 {
                    host.layoutSubtreeIfNeeded()
                    window.setContentSize(host.fittingSize)
                    try await Task.sleep(for: .milliseconds(18))
                }
                XCTAssertEqual(host.fittingSize.width, width, accuracy: 1)
                XCTAssertLessThanOrEqual(host.fittingSize.height, maxHeight)
                XCTAssertFalse(window.isVisible || window.isKeyWindow)
            }
            func capture(_ state: String) throws {
                guard let path = ProcessInfo.processInfo.environment["WHYTAP_APPROVAL_RENDER_DIR"] else { return }
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let name = "\(prompt.id)-\(Int(width))-\(state).png"
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: path).appendingPathComponent(name))
            }
            func click(_ target: IslandHoverHitTargetID, insetFromRight: CGFloat? = nil) throws {
                let frame = try XCTUnwrap(bridge.targetFrame(target, in: window))
                XCTAssertGreaterThanOrEqual(frame.height, 23)
                XCTAssertTrue(host.bounds.insetBy(dx: -1, dy: -1).contains(frame))
                let point = CGPoint(x: insetFromRight.map { frame.maxX - $0 } ?? frame.midX, y: frame.midY)
                XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: false, allowsAnswer: true))
                bridge.mouseUp(at: point, in: window, allowed: false, allowsAnswer: true)
            }
            try await layout()
            XCTAssertNil(bridge.targetFrame(approve, in: window))
            XCTAssertNotNil(bridge.targetFrame(cancel, in: window))
            try capture("unarmed")
            try await Task.sleep(for: .milliseconds(550))
            try await layout()
            let size = host.fittingSize
            XCTAssertEqual(size.height, 90, accuracy: 1)
            let allowFrame = try XCTUnwrap(bridge.targetFrame(approve, in: window))
            let denyFrame = try XCTUnwrap(bridge.targetFrame(cancel, in: window))
            XCTAssertGreaterThan(allowFrame.minX, denyFrame.maxX)
            XCTAssertEqual(allowFrame.midY, denyFrame.midY, accuracy: 1)
            let header = try XCTUnwrap(bridge.targetFrame(details, in: window))
            XCTAssertGreaterThan(header.minY, allowFrame.maxY)
            XCTAssertEqual(header.minX, denyFrame.minX, accuracy: 1)
            XCTAssertEqual(header.maxX, allowFrame.maxX, accuracy: 1)
            XCTAssertEqual(allowFrame.width, denyFrame.width, accuracy: 1)
            XCTAssertGreaterThanOrEqual(denyFrame.width, 110)
            try capture("collapsed")
            flags = .option
            try await layout()
            XCTAssertTrue(keys.optionHeld)
            XCTAssertEqual(host.fittingSize, size)
            XCTAssertEqual(bridge.targetFrame(approve, in: window), allowFrame)
            XCTAssertEqual(bridge.targetFrame(cancel, in: window), denyFrame)
            try capture("shortcuts")
            flags = [.command, .option]
            try await layout()
            XCTAssertFalse(keys.optionHeld)
            XCTAssertFalse(keys.handle(keyCode: HotkeyConfiguration.agentAccept.keyCode, flags: flags, repeating: false))
            flags = []
            try await layout()
            XCTAssertFalse(keys.optionHeld)
            XCTAssertEqual(host.fittingSize, size)
            XCTAssertEqual(bridge.targetFrame(approve, in: window), allowFrame)
            XCTAssertEqual(bridge.targetFrame(cancel, in: window), denyFrame)
            XCTAssertTrue(result.isEmpty)
            try click(details, insetFromRight: 14) // chevron
            try await layout()
            let growth = host.fittingSize.height - size.height
            for (target, frame) in [(details, header), (approve, allowFrame), (cancel, denyFrame)] {
                XCTAssertEqual(bridge.targetFrame(target, in: window), frame.offsetBy(dx: 0, dy: growth))
            }
            if prompt == long {
                XCTAssertEqual(host.fittingSize.height, maxHeight, accuracy: 1)
                func scrollView(_ view: NSView) -> NSScrollView? {
                    if let scroll = view as? NSScrollView { return scroll }
                    return view.subviews.compactMap(scrollView).first
                }
                let scroll = try XCTUnwrap(scrollView(host))
                XCTAssertGreaterThan(scroll.documentView?.frame.height ?? 0, scroll.documentVisibleRect.height)
            } else {
                XCTAssertGreaterThan(host.fittingSize.height, size.height + 10)
            }
            try capture("expanded")
            flags = .option
            try await layout()
            XCTAssertTrue(keys.optionHeld)
            XCTAssertEqual(host.fittingSize.height, size.height + growth, accuracy: 1)
            XCTAssertEqual(bridge.targetFrame(approve, in: window), allowFrame.offsetBy(dx: 0, dy: growth))
            XCTAssertTrue(result.isEmpty)
            flags = []
            try click(details)
            try await layout()
            XCTAssertEqual(host.fittingSize.height, size.height, accuracy: 1)
            XCTAssertEqual(result, [])
            // A click on the visible letter key chooses the same action as the title.
            try click(prompt.isComputerAction ? approve : cancel, insetFromRight: allowFrame.width / 2 - 35)
            keys.choose(false, for: ticket)
            XCTAssertEqual(result, [prompt.isComputerAction])
        }
    }
}
