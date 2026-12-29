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
        inputJSON: ##"{"Application":"Discord (com.hnc.Discord)","Window":"#команда","Confirmation":"Publish","action":"click","Control":"Publish","Draft":"Новая сборка уже доступна.","Question":"Открыл канал. Опубликовать?"}"##)

    func testSpokenQuestionKeepsTheActualDestinationAndDraftSeparateFromTheAgent() {
        let message = AgentReviewSummary(chat)
        XCTAssertEqual(chat.reviewIntent, .send)
        XCTAssertEqual(message.spokenLabel(for: chat), "Send · Telegram · Анна Волкова")
        XCTAssertEqual(message.delivery?.preview, "Буду через пятнадцать минут.")
        XCTAssertEqual(message.delivery?.fallback(russian: true), "Отправить?")
        XCTAssertEqual(message.delivery?.fallback(russian: false), "Send this?")
        XCTAssertEqual(message.label, "Action in Telegram")
        XCTAssertTrue(message.details.contains("Анна Волкова"))
        XCTAssertTrue(message.details.contains("Буду через пятнадцать минут."))
        XCTAssertEqual(message.details.components(separatedBy: "42").count, 2)
        XCTAssertTrue(message.details.contains("12"))
        XCTAssertTrue(message.details.contains("Connector: Telegram"))
        let composer = PermissionPrompt(id: "chat", toolName: computer.toolName, summary: "",
            inputJSON: #"{"Application":"Chat (fixture.chat)","Window":"Chat","Confirmation":"Send","action":"click","Control":"Send","Editor":"Message @Alex","Draft":"Hello"}"#)
        XCTAssertEqual(AgentReviewSummary(composer).spokenLabel(for: composer), "Send · Chat · Message @Alex")
        let publish = AgentReviewSummary(computer)
        XCTAssertEqual(computer.reviewIntent, .publish)
        XCTAssertEqual(publish.spokenLabel(for: computer), "Publish · Discord · #команда")
        XCTAssertEqual(publish.delivery?.preview, "Новая сборка уже доступна.")
        XCTAssertEqual(publish.delivery?.question, "Открыл канал. Опубликовать?")
        XCTAssertFalse(publish.details.contains("Question"))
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

    func testActualEdgeWidthUsesSingleRowUntilTheKeysOrTitleNeedMoreRoom() {
        let keys = ConfirmationShortcuts.defaults.accept.contents
        let standard = ConfirmationKeyLabel.width(keys)
        let long = ConfirmationKeyLabel.width([.text(HotkeyGlyph.command), .text(HotkeyGlyph.control),
                                                .text(HotkeyGlyph.shift), .text(HotkeyGlyph.option), .text("Forward Delete")])
        let title = AgentReviewSummary(chat).label
        let remapped = ConfirmationKeyLabel.width([.text(HotkeyGlyph.control), .text("J")])
        XCTAssertTrue(AgentReviewCard.fitsInline(title: title, width: EdgeAnchor.answerWidth, choiceWidth: remapped))
        XCTAssertTrue(AgentReviewCard.fitsInline(title: title, width: EdgeAnchor.answerWidth, choiceWidth: standard))
        XCTAssertFalse(AgentReviewCard.fitsInline(title: title, width: EdgeAnchor.answerWidth, choiceWidth: long))
        XCTAssertFalse(AgentReviewCard.fitsInline(title: String(repeating: title, count: 4),
                                                  width: EdgeAnchor.answerWidth, choiceWidth: standard))
    }

    func testApprovalHitAreasAndDisclosureStayInsideTheCard() async throws {
        let long = PermissionPrompt(id: "long", toolName: chat.toolName, summary: chat.summary,
            inputJSON: chat.inputJSON.replacingOccurrences(of: "Буду", with: String(repeating: "Много текста. ", count: 90)))
        let wrap = PermissionPrompt(id: "wrap", toolName: computer.toolName, summary: "",
            inputJSON: computer.inputJSON.replacingOccurrences(of: "Открыл канал. Опубликовать?", with:
                "Нашёл канал команды. Опубликовать там сообщение о новой сборке?"))
        for (prompt, width) in [(chat, CGFloat(291)), (computer, 260), (computer, 291), (computer, 336), (wrap, 260), (long, 291), (long, 260)] {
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
            let inline = width >= 291
            XCTAssertEqual(size.height, inline ? 38 : 90, accuracy: 1)
            // Switching to a spoken card must remove both first-mouse targets,
            // including when the user releases the voice key to read it.
            keys.spokenRequestID = prompt.id
            keys.voiceRequestID = prompt.id
            keys.reviewInRussian = true
            try await layout()
            XCTAssertNil(bridge.targetFrame(approve, in: window))
            XCTAssertNil(bridge.targetFrame(cancel, in: window))
            XCTAssertNotNil(bridge.targetFrame(details, in: window))
            XCTAssertEqual(host.fittingSize.width, width, accuracy: 1)
            if prompt == wrap || (prompt == computer && width == 260) {
                XCTAssertGreaterThan(host.fittingSize.height, 80, "A wrapped question needs its full height")
            } else { XCTAssertEqual(host.fittingSize.height, 80, accuracy: 1) }
            XCTAssertLessThanOrEqual(host.fittingSize.height, maxHeight)
            try capture("spoken")
            keys.voiceRequestID = nil
            try await layout()
            XCTAssertNil(bridge.targetFrame(approve, in: window))
            try capture("paused")
            keys.spokenRequestID = nil
            try await layout()
            let allowFrame = try XCTUnwrap(bridge.targetFrame(approve, in: window))
            let denyFrame = try XCTUnwrap(bridge.targetFrame(cancel, in: window))
            XCTAssertEqual(allowFrame.midY, denyFrame.midY, accuracy: 1)
            let header = try XCTUnwrap(bridge.targetFrame(details, in: window))
            XCTAssertEqual(allowFrame.width, denyFrame.width, accuracy: 1)
            if inline {
                XCTAssertEqual(header.midY, allowFrame.midY, accuracy: 1)
                XCTAssertEqual(header.minX, 0, accuracy: 1)
                XCTAssertEqual(allowFrame.minX - header.maxX, 7, accuracy: 1)
                XCTAssertEqual(denyFrame.minX - allowFrame.maxX, 7, accuracy: 1)
                XCTAssertEqual(denyFrame.maxX, width, accuracy: 1)
                XCTAssertGreaterThanOrEqual(denyFrame.width, 56)
            } else {
                XCTAssertGreaterThan(allowFrame.minX, denyFrame.maxX)
                XCTAssertGreaterThan(header.minY, allowFrame.maxY)
                XCTAssertEqual(header.minX, denyFrame.minX, accuracy: 1)
                XCTAssertEqual(header.maxX, allowFrame.maxX, accuracy: 1)
                XCTAssertGreaterThanOrEqual(denyFrame.width, 110)
            }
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
            try click(prompt.isComputerAction ? approve : cancel)
            keys.choose(false, for: ticket)
            XCTAssertEqual(result, [prompt.isComputerAction])
        }
    }
}
