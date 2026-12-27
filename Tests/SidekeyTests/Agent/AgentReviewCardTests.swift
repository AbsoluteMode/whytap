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

    func testSummaryKeepsRecipientAndTextAboveTheDisclosure() {
        let message = AgentReviewSummary(chat, request: "Напиши Анне")
        XCTAssertEqual(message.title, "Анна Волкова")
        XCTAssertEqual(message.preview, "Буду через пятнадцать минут.")
        XCTAssertTrue(message.details.contains("42"))
        XCTAssertTrue(message.details.contains("Telegram"))
        XCTAssertTrue(message.details.contains("12"))
        XCTAssertFalse(message.details.contains(message.preview))
        let publish = AgentReviewSummary(computer, request: "Опубликуй")
        XCTAssertEqual(publish.service, "Discord")
        XCTAssertEqual(publish.title, "Опубликовать?")
        XCTAssertEqual(publish.preview, "#команда\nНовая сборка уже доступна.")
        XCTAssertTrue(publish.details.contains("click"))
        XCTAssertTrue(publish.details.contains("com.hnc.Discord"))
    }

    func testApprovalHitAreasAndDisclosureStayInsideTheCard() async throws {
        for (prompt, width) in [(chat, CGFloat(291)), (computer, 291), (computer, 336)] {
            let keys = AgentApprovalKeys()
            let bridge = IslandHoverHitBridge()
            var result = [Bool]()
            keys.present(prompt, flags: { [] }) { result.append($0) }
            if prompt.isComputerAction { keys.voiceRequestID = prompt.id }
            let ticket = keys.presentation
            let approve = IslandHoverHitTargetID(approval: ticket.uuidString, affirmative: true)
            let cancel = IslandHoverHitTargetID(approval: ticket.uuidString, affirmative: false)
            let details = IslandHoverHitTargetID(agentControl: ticket)
            let view = PermissionPromptView(prompt: prompt, keys: keys, request: "Проверка")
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
                XCTAssertLessThanOrEqual(host.fittingSize.height, 380)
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
            func click(_ target: IslandHoverHitTargetID) throws {
                let frame = try XCTUnwrap(bridge.targetFrame(target, in: window))
                XCTAssertGreaterThanOrEqual(frame.height, 23)
                XCTAssertTrue(host.bounds.insetBy(dx: -1, dy: -1).contains(frame))
                let point = CGPoint(x: frame.midX, y: frame.midY)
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
            try capture("collapsed")
            try click(details)
            try await layout()
            XCTAssertGreaterThan(host.fittingSize.height, size.height + 10)
            try capture("expanded")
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
