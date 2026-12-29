import AppKit
import WhytapCaseKit
import XCTest
@testable import Sidekey

@MainActor
final class LivePointerRecheckTests: XCTestCase {
    private let rect = CGRect(x: 10, y: 20, width: 80, height: 24)
    private let point = CGPoint(x: 42, y: 30)

    private func control(_ name: String, role: String = "AXButton", id: String = "", draft: String? = nil) -> LiveMacPointer.Control {
        .init(target: .init(role: role, label: name, identifier: id, draft: draft), rect: rect)
    }

    func testReviewCannotMoveToAChangedDraftOrReusedChatEditor() {
        let app = AgentMacAccess.App(pid: 313, bundle: "fixture.chat", name: "Chat")
        func button(_ recipient: String, draft: String = "Hello", id: String = "composer") -> LiveMacPointer.Control {
            let editor = LiveMacIntent.Editor(role: "AXTextArea", label: recipient, identifier: id)
            let target = LiveMacIntent.Target(role: "AXButton", label: "Send", draft: draft, editor: editor)
            return .init(target: target, rect: rect)
        }
        func proposed(_ button: LiveMacPointer.Control) -> LiveMacSubmission {
            .init(app: app, window: "Chat", editor: button.target.editor, draft: button.target.draft)
        }
        let original = button("Alex")
        XCTAssertTrue(original.matches(button("Alex"), sameElement: true, settling: false))
        XCTAssertTrue(proposed(original).repeats(proposed(button("Alex"))))
        for changed in [button("Alex", draft: "Updated"), button("Sam"), button("Alex", id: "replacement")] {
            XCTAssertFalse(original.matches(changed, sameElement: true, settling: false))
        }
        XCTAssertFalse(proposed(original).repeats(proposed(button("Sam"))))
        XCTAssertFalse(proposed(original).repeats(proposed(button("Alex", draft: "Updated"))))
        XCTAssertTrue(proposed(original).repeats(.init(app: app, window: "Chat", editor: nil, draft: nil)))
        let placeholder = LiveMacIntent.Editor(role: "AXTextArea", label: "Type here", identifier: "composer", placeholder: true)
        let filled = LiveMacIntent.Editor(role: "AXTextArea", label: "", identifier: "composer")
        XCTAssertTrue(placeholder.matchesAfterTyping(filled))
        XCTAssertFalse(placeholder.matchesAfterTyping(.init(role: "AXTextArea", label: "", identifier: "other")))
        XCTAssertFalse(placeholder.matchesAfterTyping(.init(role: "AXTextArea", label: "Sam", identifier: "composer")))
        XCTAssertFalse(original.target.editor?.matchesAfterTyping(filled) == true)
    }

    func testOnlyNamedNavigationAtTheSamePointCanSettle() {
        let settings = control("Settings")
        XCTAssertTrue(settings.canSettle(at: point))
        XCTAssertFalse(settings.canSettle(at: .zero))
        for excluded in [control(""), control("   "), control("Send"), control("Pay"), control("Delete"),
                         control("Publish"), control("Go", id: "editor.sendButton"), control("Go", draft: "draft"),
                         control("Find", role: "AXTextField"), control("Find", role: "AXComboBox"),
                         control("Body", role: "AXTextArea"), control("Menu", role: "AXMenuItem")] {
            XCTAssertFalse(excluded.canSettle(at: point), excluded.target.role)
        }
        let moved = LiveMacPointer.Control(target: settings.target, rect: rect.offsetBy(dx: 1, dy: 0))
        for other in [moved, control("Account"), control("Settings", role: "AXRow"), control("Settings", id: "other")] {
            XCTAssertFalse(settings.matches(other, sameElement: true, settling: true))
        }
        XCTAssertTrue(settings.matches(settings, sameElement: false, settling: false), "An ordinary redraw still works")
        XCTAssertFalse(settings.matches(settings, sameElement: false, settling: true), "A lookalike cannot replace a lost hit")
        XCTAssertTrue(settings.matches(settings, sameElement: true, settling: true))
    }

    func testOnlyTheSameNamedParentCanReplaceAChangedIconForNavigation() {
        let row = control("Alex", role: "AXRow", id: "chat.42", draft: "")
        XCTAssertTrue(row.canPressParent(row, sameElement: true, at: point))
        XCTAssertFalse(row.canPressParent(row, sameElement: false, at: point))
        XCTAssertFalse(row.canPressParent(control("Alex", role: "AXRow", id: "chat.43", draft: ""), sameElement: true, at: point))
        for item in [control("Alex", role: "AXRow", id: "chat.sendButton"),
                     control("Alex", role: "AXRow", id: "chat.42", draft: "not empty"),
                     control("Send", role: "AXRow", id: "chat.42")] {
            XCTAssertFalse(item.canPressParent(item, sameElement: true, at: point))
        }
        let link = control("Settings", role: "AXLink")
        XCTAssertTrue(link.canPressParent(link, sameElement: true, at: point))
        XCTAssertFalse(link.canPressParent(link, sameElement: false, at: point))
        XCTAssertFalse(link.canPressParent(link, sameElement: true, at: .zero))
        for item in [control("Send"), control("Publish"), control("Settings", role: "AXRow"),
                     control("Settings", draft: "draft"), control("Go", id: "chat.sendButton"),
                     control("Payment", role: "AXTextField"), control("Pay"), control("Delete"), control("")] {
            XCTAssertFalse(item.canPressParent(item, sameElement: true, at: point))
            XCTAssertFalse(link.canPressParent(item, sameElement: true, at: point))
        }
        let moved = LiveMacPointer.Control(target: link.target, rect: rect.offsetBy(dx: 2, dy: 0))
        XCTAssertFalse(link.canPressParent(moved, sameElement: true, at: point))
    }

    func testPassiveFocusMustStabilizeAndCannotRedirectAgain() throws {
        var expected: Int?
        XCTAssertTrue(try LiveMacPointer.stableFocus(nil, expected: &expected, delayed: false))
        XCTAssertFalse(try LiveMacPointer.stableFocus(12, expected: &expected, delayed: false))
        XCTAssertTrue(try LiveMacPointer.stableFocus(12, expected: &expected, delayed: true))
        XCTAssertThrowsError(try LiveMacPointer.stableFocus(13, expected: &expected, delayed: true))
    }

    func testReplacedHitWaitsOnlyForTheOriginalAndRevalidatesEachRead() async throws {
        var waits = [Int](), checks = 0, probes = 0
        let top = LiveMacPointer.Target(number: 12, frame: rect)
        let original = control("Settings")
        let result = try await LiveMacPointer.confirmed(recheck: { checks += 1 }, pause: { waits.append($0) },
            top: { top }) { _, delayed -> String? in
                probes += 1
                let hit = probes == 1 ? self.control("Loading") : original
                return original.matches(hit, sameElement: probes == 3, settling: delayed) ? hit.target.label : nil
            }
        XCTAssertEqual(result, "Settings")
        XCTAssertEqual(waits, [50, 100])
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(probes, 3)
    }

    func testNoGrantNoHitAndReadErrorsCannotTriggerAnotherAttempt() async throws {
        let top = LiveMacPointer.Target(number: 12, frame: rect)
        for failure in ["never", "no grant", "covered", "protected", "unconfirmed"] {
            var probes = 0
            do {
                let check: LiveMacView.Recheck = {}
                let recheck: LiveMacView.Recheck? = failure == "no grant" ? nil : check
                _ = try await LiveMacPointer.confirmed(recheck: recheck, pause: { _ in },
                    top: { failure == "covered" && probes == 1 ? nil : top }) { _, _ -> Int? in
                        probes += 1
                        if failure == "protected" { throw AgentMacAccess.protected }
                        if failure == "unconfirmed" { throw AgentMacAccess.unknown }
                        return nil
                    }
                XCTFail(failure)
            } catch {
                XCTAssertEqual(probes, failure == "never" ? LiveMacPointer.settling.count : 1, failure)
                let expected = failure == "protected" ? AgentMacAccess.protected : failure == "unconfirmed" ? AgentMacAccess.unknown
                    : failure == "covered" ? AgentMacAccess.missedTarget : AgentMacAccess.changed
                XCTAssertEqual(error as? AgentWorkError, expected, failure)
            }
        }
    }

    func testDelayedNavigationRechecksTheLiveGrantPixelsAndUserRequest() async throws {
        for change in ["none", "access", "app", "display", "pixels", "speech", "stop", "approved"] {
            let page = LiveMacPage(), mic = LiveFixtures()
            let live = mic.session(screen: page.display.screen())
            defer { live.stop() }
            live.start(usingMac: true)
            for _ in 0..<400 where live.phase != .listening { try await Task.sleep(for: .milliseconds(3)) }
            try await page.open(live)
            mic.begin()
            mic.end()
            for _ in 0..<400 where live.job == nil { try await Task.sleep(for: .milliseconds(3)) }
            let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
            var options = page.display.route
            options.liveTurn = turn
            turn.computer?.present(try turn.latestFrame())
            let work = try AgentFixture.begin(page.workspace(), options: options)
            let view = LiveMacView(bounds: page.bounds, id: "bound", navigate: { @MainActor _, validate in
                page.events.append("probe")
                switch change {
                case "access": page.permission = false
                case "app": page.front = MacEffectRecorder.notes
                case "display": page.bounds.origin.x += 1
                case "pixels": await page.display.send(try page.display.frame(0.9))
                case "stop": live.stop()
                case "speech":
                    mic.next = "Use the other tab"
                    mic.begin()
                    mic.end()
                    for _ in 0..<400 where !turn.hasAddition { try await Task.sleep(for: .milliseconds(3)) }
                default: break
                }
                try await validate()
                page.events.append("click")
                return .now
            }) { @MainActor _ in
                page.events.append("direct")
                return .now
            }
            work.window = .init(app: page.front, title: "Navigation", controls: [], view: view)
            work.pendingMac = page.front
            work.macNavigation = true
            if change == "approved" { work.macReview = ["Confirmation": "Send"] }
            let result = await work.execute(.macAction, ["id": .string(view.id), "action": .string("click"),
                                                         "x": .int(500), "y": .int(250)])
            XCTAssertEqual(result.actionSucceeded, change == "none" || change == "approved", change)
            let expected = change == "approved" ? ["direct"] : change == "none" ? ["probe", "click"] : ["probe"]
            XCTAssertEqual(page.events, expected, change)
            XCTAssertNil(work.window)
        }
    }
}
