import Carbon.HIToolbox
import Combine
import SwiftUI
import CoreGraphics
import XCTest
import WhytapCaseKit
@testable import Sidekey

// Requests carry obviously fake names; no real secrets or commands.

private func allowlistRequest(long: Bool = false) -> CaseApprovalRequest {
    let agents = CaseKnownClient.connectableClients.map {
        CaseAppRegistration(id: UUID(), displayName: $0.displayName, identity: $0.identity,
                            defaultMode: .approve, projectModes: [:], createdAt: .distantPast,
                            allowedProjectIDs: [])
    }
    let requester = agents.first { $0.identity == CaseKnownClient.codex.identity }!
    var keys = [CaseAllowlistKey(project: "Reports", name: "DEMO_URL"),
                CaseAllowlistKey(project: "Studio / dev", name: "DEMO_KEY"),
                CaseAllowlistKey(project: "Reports", name: "DEMO_TOKEN")]
    if long {
        keys += (1...(CaseAllowlistKey.maxKeys - keys.count)).map { CaseAllowlistKey(project: "Длинное название проекта",
                                               name: "DEMO_REPORT_SERVICE_ACCESS_KEY_\($0)") }
    }
    var request = CaseApprovalRequest(appName: requester.displayName, projectName: "",
                                      keyNames: [], command: "", timedMinutes: 0)
    request.allowlist = CaseAllowlistReview(keys: keys, agents: agents, requesterID: requester.id)
    return request
}

/// AppKit dispatches SwiftUI mouse events only to ordered windows. Order
/// the isolated non-key panel for the event alone, before its layout changes.
@MainActor
private func casePress(_ window: NSWindow, at point: NSPoint) throws {
    let origin = window.frame.origin
    guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else { return XCTFail("No isolated window") }
    defer {
        window.orderOut(nil)
        window.setFrameOrigin(origin)
    }
    try caseClick(window, at: point)
}

/// Mouse input stays in the test window. No system events are posted.
@MainActor
private func caseClick(_ window: NSWindow, at location: NSPoint) throws {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    }
}

@MainActor
private final class FakeApprovalKeyTap: CaseApprovalKeyIntercepting {
    var failsToStart = false
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var armedHistory: [Bool] = []
    private var onKey: (@MainActor (CaseApprovalKey) -> Void)?
    private var onUnarmedKeyDown: (@MainActor () -> Void)?

    var isRunning: Bool { onKey != nil }
    var isArmed: Bool { armedHistory.last ?? false }

    func start(onKey: @escaping @MainActor (CaseApprovalKey) -> Void,
               onUnarmedKeyDown: @escaping @MainActor () -> Void) throws {
        startCount += 1
        if failsToStart { throw CaseApprovalKeyTapError.unavailable }
        self.onKey = onKey
        self.onUnarmedKeyDown = onUnarmedKeyDown
    }

    func stop() {
        stopCount += 1
        onKey = nil
        onUnarmedKeyDown = nil
    }

    var optionHeld = false
    private(set) var mode: CaseApprovalKeyMode?
    func setArmed(_ armed: Bool, mode: CaseApprovalKeyMode) { self.mode = mode; armedHistory.append(armed) }

    /// A physical answer-key press as the real tap delivers it (only while running):
    /// armed, it answers; unarmed, it passes through and only reports typing.
    func press(_ key: CaseApprovalKey) {
        if isArmed { onKey?(key) } else { onUnarmedKeyDown?() }
    }

    /// Any other key going down (a letter typed in the user's editor).
    func type() {
        if !isArmed { onUnarmedKeyDown?() }
    }
}

/// Manual clock: scheduled work fires only when the test advances time.
@MainActor
final class FakeApprovalClock {
    private let origin = ContinuousClock.now
    var instant: ContinuousClock.Instant { origin.advanced(by: .seconds(now.timeIntervalSinceReferenceDate)) }
    private(set) var now = Date(timeIntervalSinceReferenceDate: 1_000)
    private var nextID = 0
    private var items: [(id: Int, at: Date, work: @MainActor () -> Void)] = []

    func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void {
        nextID += 1
        let id = nextID
        items.append((id, now.addingTimeInterval(delay), work))
        return { [weak self] in self?.items.removeAll { $0.id == id } }
    }

    /// Simulate a sleeping Mac or a suspended main queue, without delivering callbacks.
    func elapseWithoutDelivery(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }

    func advance(by seconds: TimeInterval) {
        let target = now.addingTimeInterval(seconds)
        while let next = items.filter({ $0.at <= target }).min(by: { $0.at < $1.at }) {
            items.removeAll { $0.id == next.id }
            now = max(now, next.at)
            next.work()
        }
        now = target
    }
}

@MainActor
final class CaseApprovalControllerTests: XCTestCase {
    private var tap: FakeApprovalKeyTap!
    private var clock: FakeApprovalClock!
    private var controller: CaseApprovalController!

    override func setUp() async throws {
        tap = FakeApprovalKeyTap()
        clock = FakeApprovalClock()
        let clock = clock!
        controller = CaseApprovalController(
            keyTap: tap,
            now: { clock.now },
            instant: { clock.instant },
            schedule: { delay, work in clock.schedule(after: delay, work) })
    }

    private func request(_ app: String = "Claude Code", project: String = "alpha",
                         keys: [String] = ["API_TOKEN"], command: String = "npm run deploy",
                         minutes: Int = 15) -> CaseApprovalRequest {
        CaseApprovalRequest(appName: app, projectName: project, keyNames: keys,
                            command: command, timedMinutes: minutes)
    }

    /// Starts an approval the way the broker does and waits until it is queued.
    private func ask(_ r: CaseApprovalRequest) async -> Task<CaseApprovalOutcome, Never> {
        let before = controller.queuedCount
        let task = Task { await self.controller.requestApproval(r) }
        for _ in 0..<200 where controller.queuedCount == before { await Task.yield() }
        XCTAssertEqual(controller.queuedCount, before + 1, "request was not queued")
        return task
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    // MARK: - Brief tests

    func test_keys_ignored_during_first_300ms() async {
        let task = await ask(request())
        XCTAssertEqual(controller.current, request())
        XCTAssertFalse(controller.isArmed)
        XCTAssertFalse(tap.isArmed, "the tap must let every key through while unarmed")

        // A person typing in their editor as the prompt appears.
        tap.press(.yes)
        clock.advance(by: 0.1)
        tap.press(.timed)
        controller.choose(.allow)          // a stray click is ignored too
        clock.advance(by: 0.199)
        tap.press(.no)
        XCTAssertEqual(controller.current, request(), "nothing answered while typing")

        // Every press restarted the quiet period: armed 300 ms after the last one.
        clock.advance(by: 0.299)
        XCTAssertFalse(controller.isArmed)
        clock.advance(by: 0.001)
        XCTAssertTrue(controller.isArmed)
        XCTAssertTrue(tap.isArmed)
        tap.press(.yes)
        let outcome = await task.value
        XCTAssertEqual(outcome, .allow)
        XCTAssertNil(controller.current)
    }

    func test_ongoing_typing_never_arms_until_300ms_quiet() async {
        let task = await ask(request())
        // Keys every 100 ms for 3 s, as when someone keeps typing in another app.
        for _ in 0..<30 {
            tap.type()
            clock.advance(by: 0.1)
            XCTAssertFalse(controller.isArmed, "a typist can never answer the prompt")
        }
        tap.press(.yes)                    // the Y of a typed word
        clock.advance(by: 0.29)
        XCTAssertFalse(controller.isArmed)
        XCTAssertNotNil(controller.current)

        clock.advance(by: 0.01)            // 300 ms without a key
        XCTAssertTrue(controller.isArmed)
        tap.type()                         // typing after arming does not disarm
        XCTAssertTrue(controller.isArmed)
        tap.press(.no)
        let outcome = await task.value
        XCTAssertEqual(outcome, .deny)
    }

    func test_typing_does_not_postpone_the_60s_timeout() async {
        let task = await ask(request())
        for _ in 0..<590 {
            tap.type()
            clock.advance(by: 0.1)
        }
        XCTAssertNotNil(controller.current, "still waiting at 59 s")
        clock.advance(by: 1.1)
        let outcome = await task.value
        XCTAssertEqual(outcome, .timedOut)
    }

    // MARK: - Abandoned and covered prompts

    func test_disconnected_client_withdraws_its_queued_and_visible_prompts() async {
        let first = await ask(request("Claude Code"))
        let second = await ask(request("Codex"))
        let third = await ask(request("Cursor"))
        XCTAssertEqual(controller.pendingCount, 2)

        // The client of a waiting prompt hangs up: it is removed, never shown.
        second.cancel()
        let secondOutcome = await second.value
        XCTAssertEqual(secondOutcome, .deny)
        XCTAssertEqual(controller.pendingCount, 1)
        XCTAssertEqual(controller.current?.appName, "Claude Code")

        // The client of the visible prompt hangs up: the next one is shown, unarmed.
        first.cancel()
        let firstOutcome = await first.value
        XCTAssertEqual(firstOutcome, .deny)
        XCTAssertEqual(controller.current?.appName, "Cursor")
        XCTAssertFalse(controller.isArmed)

        clock.advance(by: 0.3)
        tap.press(.yes)
        let thirdOutcome = await third.value
        XCTAssertEqual(thirdOutcome, .allow)
        XCTAssertNil(controller.current)
        XCTAssertFalse(tap.isRunning)
    }

    func test_cancelled_before_queueing_is_denied_without_a_prompt() async {
        let task = Task { () -> CaseApprovalOutcome in
            withUnsafeCurrentTask { $0?.cancel() }
            return await self.controller.requestApproval(self.request())
        }
        let outcome = await task.value
        XCTAssertEqual(outcome, .deny)
        await settle()
        XCTAssertNil(controller.current)
        XCTAssertEqual(tap.startCount, 0)
    }

    func test_queue_expiry_repeated_requests_end_at_five_minutes_without_clicks() async {
        var tasks: [Task<CaseApprovalOutcome, Never>] = []
        for _ in 0..<8 { tasks.append(await ask(request("Codex"))) }
        clock.advance(by: 299)
        XCTAssertEqual(controller.pendingCount, 3)
        XCTAssertEqual(controller.promptSerial, 5)
        clock.advance(by: 1)
        XCTAssertEqual(controller.queuedCount, 0)
        XCTAssertEqual(controller.promptSerial, 5, "Expired entries must not flash on screen")
        XCTAssertFalse(tap.isRunning)
        XCTAssertNil(controller.keyDecision)
        controller.cancelAll()
        for task in tasks {
            let result = await task.value
            XCTAssertEqual(result, .timedOut)
        }
    }

    func test_queue_expiry_caps_the_last_card_and_preserves_a_new_request() async {
        let start = clock.now
        var waiting: [Task<CaseApprovalOutcome, Never>] = []
        for _ in 0..<6 { waiting.append(await ask(request("Codex"))) }
        for task in waiting.prefix(5) {
            clock.advance(by: 59)
            tap.press(.no)
            let result = await task.value
            XCTAssertEqual(result, .deny)
        }
        clock.advance(by: 4)
        XCTAssertTrue(tap.isArmed)
        XCTAssertEqual(controller.deadline, start.addingTimeInterval(300))
        let fresh = await ask(request("Codex", keys: ["NEW_KEY"]))
        clock.advance(by: 1)
        XCTAssertEqual(controller.current?.keyNames, ["NEW_KEY"])
        XCTAssertEqual(controller.deadline, start.addingTimeInterval(360))
        XCTAssertFalse(tap.isArmed)
        tap.press(.yes)
        clock.advance(by: 0.3)
        tap.press(.yes)
        controller.cancelAll()
        let oldResult = await waiting[5].value
        let freshResult = await fresh.value
        XCTAssertEqual(oldResult, .timedOut)
        XCTAssertEqual(freshResult, .allow)
    }

    func test_queue_expiry_beats_late_bypass_after_sleep_before_timer_delivery() async {
        var use = request("Codex")
        use.appID = UUID()
        use.projectID = UUID()
        let first = await ask(use)
        let same = await ask(use)
        let other = await ask(request("Other", project: "Other"))
        clock.advance(by: 1)
        clock.elapseWithoutDelivery(299)
        tap.press(.timed)
        XCTAssertNil(controller.current)
        XCTAssertNil(controller.keyDecision)
        XCTAssertFalse(tap.isRunning)
        controller.cancelAll()
        for task in [first, same, other] {
            let result = await task.value
            XCTAssertEqual(result, .timedOut)
        }
    }

    func test_queue_expiry_late_click_at_sixty_seconds_does_not_answer_the_next_card() async {
        let visible = await ask(request())
        let pending = await ask(request("Next"))
        clock.advance(by: 1)
        clock.elapseWithoutDelivery(59)
        controller.choose(.allow)
        XCTAssertEqual(controller.current?.appName, "Next")
        XCTAssertFalse(controller.isArmed)
        let timedOut = await visible.value
        XCTAssertEqual(timedOut, .timedOut)
        controller.cancelAll()
        _ = await pending.value
    }

    func test_queue_expiry_permits_an_answer_at_four_minutes_fifty_nine() async {
        var use = request("Codex")
        use.appID = UUID()
        use.projectID = UUID()
        let first = await ask(use)
        let waiting = await ask(use)
        clock.elapseWithoutDelivery(298)
        clock.advance(by: 1)
        XCTAssertEqual(controller.promptSerial, 2)
        XCTAssertTrue(tap.isArmed)
        tap.press(.yes)
        controller.cancelAll()
        let results = await [first.value, waiting.value]
        XCTAssertEqual(results, [.timedOut, .allow])
    }

    func test_queue_expiry_cleans_waiters_during_an_unrelated_long_review() async {
        var tasks: [Task<CaseApprovalOutcome, Never>] = []
        for _ in 0..<4 { tasks.append(await ask(request())) }
        let review = await ask(allowlistRequest())
        let old = await ask(request())
        clock.advance(by: 299)
        XCTAssertNotNil(controller.current?.allowlist)
        XCTAssertEqual(controller.pendingCount, 1)
        clock.advance(by: 1)
        XCTAssertEqual(controller.pendingCount, 0)
        XCTAssertNotNil(controller.current?.allowlist)
        XCTAssertTrue(tap.isArmed)
        controller.cancelAll()
        let oldResult = await old.value
        let reviewResult = await review.value
        XCTAssertEqual(oldResult, .timedOut)
        XCTAssertEqual(reviewResult, .deny)
        for task in tasks { _ = await task.value }
    }

    func test_queue_expiry_new_arrival_after_wake_removes_stale_prompts_before_showing() async {
        let active = await ask(request())
        let waiting = await ask(request())
        clock.elapseWithoutDelivery(301)
        let fresh = Task { await self.controller.requestApproval(self.request("New")) }
        await settle()
        XCTAssertEqual(controller.current?.appName, "New")
        XCTAssertEqual(controller.promptSerial, 2)
        XCTAssertEqual(controller.pendingCount, 0)
        clock.advance(by: 0)
        XCTAssertEqual(controller.current?.appName, "New")
        XCTAssertFalse(tap.isArmed)
        controller.cancelAll()
        let result = await active.value
        let next = await waiting.value
        let new = await fresh.value
        XCTAssertEqual([result, next, new], [.timedOut, .timedOut, .deny])
    }

    func test_timed_answer_allows_waiting_prompts_of_same_app_and_project() async {
        let appID = UUID(), otherAppID = UUID(), alpha = UUID(), beta = UUID()
        func r(_ app: String, _ appID: UUID, _ projectID: UUID, _ project: String) -> CaseApprovalRequest {
            CaseApprovalRequest(appName: app, projectName: project, keyNames: ["API_TOKEN"],
                                command: "npm test", timedMinutes: 15, appID: appID, projectID: projectID)
        }
        let first = await ask(r("Claude Code", appID, alpha, "alpha"))
        let sameAgain = await ask(r("Claude Code", appID, alpha, "alpha"))
        let otherProject = await ask(r("Claude Code", appID, beta, "beta"))
        let otherApp = await ask(r("Codex", otherAppID, alpha, "alpha"))
        let sameLater = await ask(r("Claude Code", appID, alpha, "alpha"))

        clock.advance(by: 0.3)
        tap.press(.timed)
        let a = await first.value
        let b = await sameAgain.value
        let e = await sameLater.value
        XCTAssertEqual(a, .allowTimed(minutes: 15))
        XCTAssertEqual([b, e], [.allow, .allow], "covered by the grant just given")

        XCTAssertEqual(controller.current?.projectName, "beta", "another project still asks")
        XCTAssertEqual(controller.pendingCount, 1)
        clock.advance(by: 0.3)
        tap.press(.yes)
        let c = await otherProject.value
        XCTAssertEqual(c, .allow)
        XCTAssertEqual(controller.current?.appName, "Codex", "another app still asks")
        controller.resolve(.deny)
        let d = await otherApp.value
        XCTAssertEqual(d, .deny)
    }

    func test_deletion_is_never_approved_by_timed_grants_and_has_a_bounded_review_period() async {
        var use = request()
        use.appID = UUID()
        use.projectID = UUID()
        var deletion = use
        deletion.projectsToDelete = [.init(name: "alpha", keyCount: 1)]
        let grant = await ask(use)
        let next = await ask(deletion)
        clock.advance(by: 0.3)
        tap.press(.timed)
        let grantOutcome = await grant.value
        XCTAssertEqual(grantOutcome, .allowTimed(minutes: 15))
        clock.advance(by: 0.3)
        XCTAssertFalse(controller.offersTimed)
        tap.press(.timed)
        clock.advance(by: 98)
        XCTAssertEqual(controller.current, deletion)
        clock.advance(by: 2)
        let result = await next.value
        XCTAssertEqual(result, .timedOut)
        XCTAssertNil(controller.current)
    }

    func test_allowlist_requires_requester_and_resets_recipients_even_for_identical_prompts() async throws {
        let prompt = allowlistRequest()
        let review = try XCTUnwrap(prompt.allowlist)
        let other = try XCTUnwrap(review.agents.first { $0.id != review.requesterID }).id
        let first = await ask(prompt)
        let serial = controller.promptSerial
        let second = await ask(prompt)
        controller.toggleAllowlistAgent(other, serial: serial)
        XCTAssertEqual(controller.selectedAgentIDs, [review.requesterID], "The card is not armed yet")
        clock.advance(by: 0.3)
        controller.toggleAllowlistAgent(review.requesterID, serial: serial)
        controller.toggleAllowlistAgent(UUID(), serial: serial)
        XCTAssertEqual(controller.selectedAgentIDs, [review.requesterID])
        controller.toggleAllowlistAgent(other, serial: serial)
        let both: Set<UUID> = [review.requesterID, other]
        XCTAssertEqual(controller.selectedAgentIDs, both)
        controller.toggleAllowlistAgent(other, serial: serial)
        XCTAssertEqual(controller.selectedAgentIDs, [review.requesterID])
        controller.toggleAllowlistAgent(other, serial: serial)
        controller.choose(.allowlist([other]))
        controller.choose(.allowlist([review.requesterID]))
        controller.choose(.allow)
        XCTAssertEqual(controller.queuedCount, 2)
        tap.press(.yes)
        let accepted = await first.value
        XCTAssertEqual(accepted, .allowlist(both))
        clock.advance(by: 0.3)
        controller.toggleAllowlistAgent(other, serial: serial)
        XCTAssertEqual(controller.selectedAgentIDs, [review.requesterID])
        controller.choose(.allowlist([review.requesterID]))
        let result = await second.value
        XCTAssertEqual(result, .allowlist([review.requesterID]))
        XCTAssertTrue(controller.selectedAgentIDs.isEmpty)
    }

    func test_allowlist_rejects_timed_access_and_clears_selection_on_cancel_and_timeout() async throws {
        var use = request()
        use.appID = UUID()
        use.projectID = UUID()
        var prompt = use
        prompt.allowlist = allowlistRequest().allowlist
        let first = await ask(use)
        let second = await ask(prompt)
        clock.advance(by: 0.3)
        controller.choose(.allowlist([UUID()]))
        XCTAssertEqual(controller.current, use)
        tap.press(.timed)
        let once = await first.value
        XCTAssertEqual(once, .allowTimed(minutes: 15))
        XCTAssertEqual(controller.current, prompt)
        clock.advance(by: 0.3)
        XCTAssertEqual(tap.mode, .confirmation)
        XCTAssertFalse(controller.offersTimed)
        tap.press(.timed)
        controller.resolve(.allowTimed(minutes: 15))
        XCTAssertEqual(controller.current, prompt)
        tap.press(.escape)
        let cancelled = await second.value
        XCTAssertEqual(cancelled, .deny)
        XCTAssertTrue(controller.selectedAgentIDs.isEmpty)
        let withdrawn = await ask(prompt)
        withdrawn.cancel()
        let disconnected = await withdrawn.value
        XCTAssertEqual(disconnected, .deny)
        XCTAssertTrue(controller.selectedAgentIDs.isEmpty)
        let timed = await ask(prompt)
        clock.advance(by: 100)
        let expired = await timed.value
        XCTAssertEqual(expired, .timedOut)
        XCTAssertTrue(controller.selectedAgentIDs.isEmpty)
    }

    func test_plain_allow_does_not_cover_waiting_prompts() async {
        let appID = UUID(), alpha = UUID()
        let r = CaseApprovalRequest(appName: "Claude Code", projectName: "alpha", keyNames: ["K"],
                                    command: "true", timedMinutes: 15, appID: appID, projectID: alpha)
        let first = await ask(r)
        let second = await ask(r)
        clock.advance(by: 0.3)
        tap.press(.yes)
        _ = await first.value
        XCTAssertEqual(controller.current, r, "a one-time allow still asks again")
        controller.resolve(.deny)
        _ = await second.value
    }

    func test_escape_does_not_decline_or_advance_an_ordinary_request() async {
        let first = await ask(request())
        let second = await ask(request("Demo"))
        clock.advance(by: 0.3)
        let serial = controller.promptSerial
        tap.press(.escape)
        XCTAssertEqual(controller.promptSerial, serial)
        XCTAssertEqual(controller.queuedCount, 2)
        XCTAssertNil(controller.keyDecision)
        tap.press(.no)
        let firstAnswer = await first.value
        XCTAssertEqual(firstAnswer, .deny)
        XCTAssertEqual(controller.current?.appName, "Demo")
        controller.cancelAll()
        _ = await second.value
    }

    func test_answer_keys_allow_deny_and_grant_timed_access() async {
        let cases: [(CaseApprovalKey, CaseApprovalOutcome)] = [
            (.yes, .allow), (.no, .deny), (.timed, .allowTimed(minutes: 15)),
        ]
        for (key, expected) in cases {
            let task = await ask(request())
            clock.advance(by: 0.3)
            tap.press(key)
            let outcome = await task.value
            XCTAssertEqual(outcome, expected, "\(key)")
            XCTAssertEqual(controller.keyDecision?.allow, key == .yes || key == .timed)
            XCTAssertFalse(tap.isRunning)
            XCTAssertNil(controller.current)
        }
    }

    func test_allowlist_only_reports_success_after_the_vault_save() async throws {
        let prompt = allowlistRequest()
        for saved in [true, false] {
            let pending = await ask(prompt)
            clock.advance(by: 0.3)
            tap.press(.yes)
            let result = await pending.value
            XCTAssertEqual(result, .allowlist([try XCTUnwrap(prompt.allowlist?.requesterID)]))
            XCTAssertNil(controller.keyDecision)
            controller.allowlistFinished(saved: saved)
            XCTAssertEqual(controller.keyDecision?.allow, saved)
        }
    }

    func test_only_explicit_key_use_decisions_show_a_mark() async {
        var shown: [Bool] = []
        let token = controller.$keyDecision.compactMap { $0?.allow }.sink { shown.append($0) }
        defer { token.cancel() }
        let pending = await ask(request())
        controller.choose(.allow)
        clock.advance(by: 0.3)
        controller.choose(.allowTimed(minutes: 241))
        XCTAssertTrue(shown.isEmpty)
        pending.cancel()
        _ = await pending.value
        let timeout = await ask(request())
        clock.advance(by: CaseApprovalController.timeout)
        _ = await timeout.value
        let closed = await ask(request())
        controller.resolve(.deny)
        _ = await closed.value
        let quit = await ask(request())
        controller.cancelAll()
        _ = await quit.value
        XCTAssertTrue(shown.isEmpty)

        let first = await ask(request())
        let second = await ask(request("Viewer"))
        clock.advance(by: 0.3)
        tap.press(.yes)
        XCTAssertEqual(controller.current?.appName, "Viewer")
        XCTAssertTrue(shown.isEmpty)
        XCTAssertFalse(controller.isArmed)
        _ = await first.value
        clock.advance(by: 0.3)
        controller.choose(.deny)
        controller.choose(.allow)
        XCTAssertEqual(shown, [false])
        _ = await second.value
        controller.cancelAll()
        XCTAssertNil(controller.keyDecision)
    }

    func test_timed_grant_has_one_mark_and_replacement_has_its_own_clock() async throws {
        let r = CaseApprovalRequest(appName: "Demo", projectName: "Sample", keyNames: ["FAKE"],
                                    command: "demo", timedMinutes: 15, appID: UUID(), projectID: UUID())
        let first = await ask(r)
        let covered = await ask(r)
        clock.advance(by: 0.3)
        controller.choose(.allowTimed(minutes: 37))
        let firstResult = await first.value
        let coveredResult = await covered.value
        XCTAssertEqual(firstResult, .allowTimed(minutes: 37))
        XCTAssertEqual(coveredResult, .allow)
        let green = try XCTUnwrap(controller.keyDecision)
        XCTAssertTrue(green.allow)
        XCTAssertEqual(controller.queuedCount, 0)
        try await Task.sleep(for: .milliseconds(500))
        let next = await ask(request("Viewer"))
        XCTAssertNil(controller.keyDecision)
        clock.advance(by: 0.3)
        tap.press(.no)
        _ = await next.value
        let red = try XCTUnwrap(controller.keyDecision)
        XCTAssertNotEqual(green.id, red.id)
        XCTAssertFalse(red.allow)
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertEqual(controller.keyDecision?.id, red.id)
        XCTAssertEqual(controller.keyDecision?.phase, .drawing, "old hold timer cannot advance the new mark")
    }

    func test_timeout_after_60s_denies() async {
        let task = await ask(request())
        clock.advance(by: 59.9)
        XCTAssertNotNil(controller.current, "still waiting before 60 s")
        XCTAssertEqual(controller.deadline, Date(timeIntervalSinceReferenceDate: 1_060))
        clock.advance(by: 0.1)
        let outcome = await task.value
        XCTAssertEqual(outcome, .timedOut)
        XCTAssertNil(controller.current)
        XCTAssertFalse(tap.isRunning)

        // A key arriving after the timeout answers nothing.
        tap.press(.yes)
        XCTAssertNil(controller.current)
    }

    func test_queue_shows_one_at_a_time() async {
        let first = await ask(request("Claude Code", project: "alpha"))
        let second = await ask(request("Codex", project: "beta", keys: ["DB_URL", "DB_PASSWORD"]))
        let third = await ask(request("Cursor", project: "gamma"))

        XCTAssertEqual(controller.current?.appName, "Claude Code")
        XCTAssertEqual(controller.pendingCount, 2, "two more wait behind the visible one")

        clock.advance(by: 30)
        tap.press(.yes)
        let firstOutcome = await first.value
        XCTAssertEqual(firstOutcome, .allow)
        XCTAssertEqual(controller.current?.appName, "Codex", "FIFO")
        XCTAssertEqual(controller.pendingCount, 1)

        // The next prompt is armed afresh: a double Y does not answer it.
        XCTAssertFalse(controller.isArmed)
        tap.press(.yes)
        XCTAssertEqual(controller.current?.appName, "Codex")

        // Its 60 s start when it appears, not when it was queued.
        clock.advance(by: 59)
        XCTAssertEqual(controller.current?.appName, "Codex")
        tap.press(.no)
        let secondOutcome = await second.value
        XCTAssertEqual(secondOutcome, .deny)

        XCTAssertEqual(controller.current?.appName, "Cursor")
        XCTAssertEqual(controller.pendingCount, 0)
        clock.advance(by: 60)
        let thirdOutcome = await third.value
        XCTAssertEqual(thirdOutcome, .timedOut)
        XCTAssertNil(controller.current)
    }

    func test_tap_stopped_when_queue_empty() async {
        XCTAssertEqual(tap.startCount, 0, "no tap while nothing is asked")

        let first = await ask(request())
        let second = await ask(request("Codex"))
        XCTAssertEqual(tap.startCount, 1)
        XCTAssertTrue(tap.isRunning)

        clock.advance(by: 0.3)
        tap.press(.no)
        _ = await first.value
        XCTAssertTrue(tap.isRunning, "the queue still has a prompt")
        XCTAssertEqual(tap.stopCount, 0)

        clock.advance(by: 0.3)
        tap.press(.yes)
        _ = await second.value
        XCTAssertFalse(tap.isRunning, "stopped once the queue is empty")
        XCTAssertEqual(tap.stopCount, 1)
        XCTAssertFalse(tap.isArmed)

        // A later request installs the tap again.
        let third = await ask(request())
        XCTAssertEqual(tap.startCount, 2)
        controller.resolve(.deny)
        _ = await third.value
        XCTAssertFalse(tap.isRunning)
    }

    // MARK: - Edge cases

    func test_prompt_works_by_click_when_tap_cannot_start() async {
        tap.failsToStart = true
        let task = await ask(request())
        XCTAssertNotNil(controller.current, "the prompt shows without Accessibility")
        XCTAssertFalse(controller.keysAvailable)
        clock.advance(by: 0.3)
        controller.choose(.allowTimed(minutes: 15))
        let outcome = await task.value
        XCTAssertEqual(outcome, .allowTimed(minutes: 15))
    }

    func test_editing_minutes_changes_the_keyboard_bypass_and_resets_for_next_request() async {
        let task = await ask(request())
        controller.setTimedMinutes(37)
        controller.setTimedMinutes(241)
        XCTAssertEqual(controller.selectedTimedMinutes, 37)
        clock.advance(by: 0.3)
        tap.press(.timed)
        let outcome = await task.value
        XCTAssertEqual(outcome, .allowTimed(minutes: 37))
        let next = await ask(request())
        XCTAssertEqual(controller.selectedTimedMinutes, 15)
        controller.resolve(.deny)
        _ = await next.value
    }

    func test_minutes_editing_suspends_answer_keys_even_when_arming_timer_fires() async {
        let task = await ask(request())
        controller.setEditingMinutes(true)
        clock.advance(by: 0.3)
        XCTAssertTrue(controller.isArmed, "click answers remain available")
        XCTAssertFalse(tap.isArmed, "typing in the field must not answer the prompt")
        for key in [CaseApprovalKey.yes, .no, .timed, .escape] { tap.press(key) }
        XCTAssertNotNil(controller.current)
        controller.setTimedMinutes(37)
        controller.setEditingMinutes(false)
        XCTAssertTrue(tap.isArmed)
        tap.press(.timed)
        let outcome = await task.value
        XCTAssertEqual(outcome, .allowTimed(minutes: 37))
        XCTAssertFalse(controller.isEditingMinutes)
    }

    func test_timeout_during_minutes_editing_clears_editor_and_stops_tap() async {
        let task = await ask(request())
        controller.setEditingMinutes(true)
        clock.advance(by: 60)
        let outcome = await task.value
        XCTAssertEqual(outcome, .timedOut)
        XCTAssertFalse(controller.isEditingMinutes)
        XCTAssertFalse(tap.isRunning)
    }

    func test_native_minutes_field_acquires_keyboard_editing_without_a_mouse_click() async throws {
        let task = await ask(request())
        clock.advance(by: 0.3)
        let editor = CaseApprovalMinutesField(value: 15, onChange: { self.controller.setTimedMinutes($0) },
                                             onEditingChange: { self.controller.setEditingMinutes($0) },
                                             onValidityChange: { _ in })
        let coordinator = editor.makeCoordinator()
        let field = CaseApprovalMinutesTextField(frame: NSRect(x: 0, y: 0, width: 50, height: 26))
        field.stringValue = "15"
        field.delegate = coordinator
        field.onEditingChange = { self.controller.setEditingMinutes($0) }
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 100, height: 60),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = field
        defer { window.contentView = nil; window.close() }
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertTrue(controller.isEditingMinutes)
        XCTAssertFalse(tap.isArmed, "first response must suspend keys before the first typed character")
        XCTAssertFalse(window.isVisible || window.isKeyWindow)
        tap.press(.no)
        XCTAssertNotNil(controller.current)
        controller.choose(.deny)
        _ = await task.value
    }

    func test_presenting_prompt_does_not_focus_minutes_or_suspend_answer_keys() async throws {
        let panel = CaseApprovalPanel(controller: controller, present: { _ in })
        defer { panel.close() }
        let pending = await ask(request())
        try await Task.sleep(for: .milliseconds(60))
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(controller.isEditingMinutes, "Showing a request must not begin editing its duration")
        XCTAssertFalse(panel.firstResponder is NSTextView, "The duration must not be selected automatically")
        XCTAssertTrue(panel.initialFirstResponder === panel.contentView, "Default focus belongs to the neutral card, not minutes")
        clock.advance(by: 0.3)
        XCTAssertTrue(tap.isArmed, "Answer shortcuts must work without clicking out of the minutes field")
        tap.press(.yes)
        let outcome = await pending.value
        XCTAssertEqual(outcome, .allow, "The answer key must work without a field click")
        XCTAssertFalse(panel.isVisible || panel.isKeyWindow)
    }

    func test_queued_prompt_releases_previous_native_field_editor_without_presenting_a_panel() async throws {
        let panel = CaseApprovalPanel(controller: controller, present: { _ in })
        defer { panel.close() }
        let first = await ask(request())
        let second = await ask(request("Codex"))
        clock.advance(by: 0.3)
        let field = CaseApprovalMinutesTextField(frame: NSRect(x: 0, y: 0, width: 50, height: 26))
        field.stringValue = "15"
        field.onEditingChange = { self.controller.setEditingMinutes($0) }
        panel.contentView?.addSubview(field)
        XCTAssertTrue(panel.makeFirstResponder(field))
        XCTAssertTrue(controller.isEditingMinutes)
        XCTAssertNotNil(field.currentEditor())
        controller.choose(.allow)
        let firstOutcome = await first.value
        XCTAssertEqual(firstOutcome, .allow)
        XCTAssertFalse(panel.firstResponder is NSTextView, "old field editor must not capture typing for the next prompt")
        XCTAssertFalse(controller.isEditingMinutes)
        XCTAssertEqual(controller.current?.appName, "Codex")
        XCTAssertFalse(panel.isVisible || panel.isKeyWindow)
        controller.resolve(.deny)
        _ = await second.value
    }

    func test_actual_minutes_editor_rejects_letters_then_return_rearms_answer_keys() async throws {
        let panel = CaseApprovalPanel(controller: controller, present: { _ in })
        defer { panel.close() }
        let pending = await ask(request())
        try await Task.sleep(for: .milliseconds(60))
        panel.contentView?.layoutSubtreeIfNeeded()
        clock.advance(by: 0.3)
        func fields(_ view: NSView) -> [CaseApprovalMinutesTextField] {
            (view as? CaseApprovalMinutesTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        XCTAssertEqual(fields(try XCTUnwrap(panel.contentView)).count, 1)
        XCTAssertFalse(controller.isEditingMinutes, "The visible duration field never auto-focuses")
        let field = try XCTUnwrap(panel.contentView.flatMap { fields($0).first })
        XCTAssertTrue(panel.makeFirstResponder(field))
        XCTAssertTrue(controller.isEditingMinutes)
        XCTAssertFalse(tap.isArmed)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        editor.insertText("37", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        editor.insertText("A", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, "37")
        XCTAssertEqual(controller.selectedTimedMinutes, 37)
        tap.press(.timed)
        XCTAssertNotNil(controller.current, "Rejected letters while editing must not approve the command")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertFalse(controller.isEditingMinutes)
        XCTAssertTrue(tap.isArmed, "Return must restore the answer keys")
        tap.press(.yes)
        let outcome = await pending.value
        XCTAssertEqual(outcome, .allow)
        XCTAssertFalse(panel.isVisible || panel.isKeyWindow)
    }

    func test_offscreen_panel_fits_a_queued_multiline_command() async throws {
        let panel = CaseApprovalPanel(controller: controller, present: { _ in })
        defer { controller.cancelAll(); panel.close() }
        let first = await ask(request("Demo", command: "true"))
        let script = String(repeating: "demo --preview\n", count: 40) + "last-line"
        let second = await ask(request("Demo", command: script))
        let host = try XCTUnwrap(panel.contentView)
        let screen = IslandScreenResolver.currentDescriptor()
        func settle() async throws {
            for _ in 0..<4 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertFalse(panel.isVisible || panel.isKeyWindow)
            XCTAssertEqual(panel.frame.height, ceil(host.fittingSize.height), accuracy: 1)
            XCTAssertTrue(screen.visibleFrame.contains(panel.frame))
            if let edge = screen.edge {
                // Edge centers each size on the indicator, clamping at the screen corners.
                let slot = EdgePopupLayout(anchor: edge).place(panel.frame.size, in: screen.visibleFrame, kind: .request)
                XCTAssertEqual(panel.frame.midX, slot.midX, accuracy: 0.5)
                XCTAssertEqual(panel.frame.midY, slot.midY, accuracy: 0.5)
            }
        }
        try await settle()
        let short = panel.frame
        XCTAssertLessThan(short.height, 200)
        clock.advance(by: 0.3)
        controller.choose(.deny)
        _ = await first.value
        try await settle()
        XCTAssertEqual(panel.frame.height, short.height, accuracy: 1, "The script starts collapsed")
        try casePress(panel, at: NSPoint(x: panel.frame.width - 32, y: panel.frame.height - 30))
        try await settle()
        XCTAssertGreaterThan(panel.frame.height, short.height + 100)
        if screen.edge == nil { XCTAssertEqual(panel.frame.maxY, short.maxY, accuracy: 1) }

        // The text scrolls inside the panel. Verify that the final line can actually be read.
        func command(in view: NSView) -> CaseCommandTextView? {
            if let code = view as? CaseCommandTextView { return code }
            return view.subviews.lazy.compactMap { command(in: $0) }.first
        }
        let code = try XCTUnwrap(command(in: host))
        XCTAssertEqual(code.string, script)
        let scroll = try XCTUnwrap(code.enclosingScrollView)
        XCTAssertTrue(host.bounds.contains(scroll.convert(scroll.bounds, to: host)))
        let layout = try XCTUnwrap(code.layoutManager)
        let last = (script as NSString).range(of: "last-line")
        let glyphs = layout.glyphRange(forCharacterRange: last, actualCharacterRange: nil)
        let line = layout.boundingRect(forGlyphRange: glyphs, in: try XCTUnwrap(code.textContainer))
        XCTAssertFalse(line.isEmpty)
        XCTAssertFalse(scroll.documentVisibleRect.intersects(line))
        code.scrollRangeToVisible(last)
        XCTAssertTrue(scroll.documentVisibleRect.insetBy(dx: -1, dy: -1).contains(line))
        XCTAssertNil(controller.keyDecision)
        clock.advance(by: 0.3)
        tap.press(.no)
        _ = await second.value
    }

    func test_large_deletion_scrolls_in_the_bounded_approval_panel_without_timed_controls() async throws {
        let panel = CaseApprovalPanel(controller: controller, present: { _ in })
        defer { controller.cancelAll(); panel.close() }
        var deletion = request("Example", project: "", keys: [], command: "", minutes: 0)
        deletion.projectsToDelete = (0..<93).map { .init(name: "Project \($0) / dev", keyCount: $0 < 21 ? 10 : 9) }
        let reply = await ask(deletion)
        let host = try XCTUnwrap(panel.contentView)
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(panel.isVisible || panel.isKeyWindow || controller.offersTimed)
        XCTAssertEqual(panel.frame.height, ceil(host.fittingSize.height), accuracy: 1)
        XCTAssertLessThan(panel.frame.height, 470)
        let projects = try XCTUnwrap(controller.current?.projectsToDelete)
        XCTAssertEqual(CaseApprovalView.deletionTitle(projects), "Delete 93 projects and 858 keys?")
        XCTAssertTrue(CaseApprovalView.deletionList(projects).hasSuffix("Project 92 / dev  ·  9 keys"))
        clock.advance(by: 0.3)
        tap.press(.no)
        let decision = await reply.value
        XCTAssertEqual(decision, .deny)
    }

    func test_click_answers_after_arming() async {
        let task = await ask(request())
        clock.advance(by: 0.3)
        controller.choose(.deny)
        let outcome = await task.value
        XCTAssertEqual(outcome, .deny)
    }

    func test_only_the_key_request_owns_the_chord_and_modifiers_reset() async {
        let first = await ask(request())
        let second = await ask(request(minutes: 241))
        tap.optionHeld = true
        XCTAssertFalse(controller.optionHeld)
        clock.advance(by: 0.3)
        XCTAssertEqual(tap.mode, .keys(timed: true))
        XCTAssertTrue(controller.optionHeld)
        controller.setRecordingShortcut(true)
        XCTAssertFalse(tap.isArmed)
        XCTAssertFalse(controller.optionHeld)
        tap.press(.yes)
        XCTAssertEqual(controller.queuedCount, 2)
        controller.setRecordingShortcut(false)
        XCTAssertTrue(controller.optionHeld)
        controller.setEditingMinutes(true)
        XCTAssertFalse(controller.optionHeld)
        controller.setEditingMinutes(false)
        tap.optionHeld = false
        XCTAssertFalse(controller.optionHeld)

        let agent = AgentApprovalKeys()
        var choices: [Bool] = []
        agent.present(PermissionPrompt(id: "sample", toolName: "Bash", summary: "", inputJSON: "{}"),
                      flags: { [] }) { choices.append($0) }
        defer { agent.dismiss() }
        var filter = CaseApprovalKeyFilter()
        for code in [kVK_ANSI_Y, kVK_ANSI_N, kVK_Escape] {
            XCTAssertFalse(agent.handle(keyCode: UInt32(code), flags: code == kVK_Escape ? [] : .option,
                                        repeating: false, caseKeyActive: true))
        }
        let decision = down(kVK_ANSI_Y, flags: .maskAlternate, &filter)
        XCTAssertTrue(decision.swallow)
        if let key = decision.key { tap.press(key) }
        XCTAssertEqual(controller.queuedCount, 1)
        XCTAssertEqual(tap.mode, .keys(timed: false))
        clock.advance(by: 0.31)
        XCTAssertNil(down(kVK_ANSI_Y, flags: .maskAlternate, isRepeat: true, &filter).key)
        tap.press(.timed)
        controller.choose(.allowTimed(minutes: 15))
        XCTAssertFalse(controller.offersTimed)
        XCTAssertNotNil(controller.current)
        tap.press(.escape)
        XCTAssertNotNil(controller.current, "Even a key request without a timer ignores Escape")
        tap.press(.no)
        let a = await first.value, b = await second.value
        XCTAssertEqual(a, .allow)
        XCTAssertEqual(b, .deny)
        XCTAssertTrue(choices.isEmpty)
        XCTAssertTrue(agent.handle(keyCode: UInt32(kVK_ANSI_N), flags: .option, repeating: false))
        XCTAssertEqual(choices, [false])
    }

    func test_right_option_cannot_trigger_search_when_the_case_tap_takes_the_letter() {
        let gestures = RightCmdGestureStateMachine(captureSnapshot: { nil }, configuration: .defaults)
        let rightOption: UInt64 = 0x40 | 0x080000 | 0x100
        _ = gestures.handle(.flagsChanged(rawFlags: rightOption), caseKeyActive: true)
        XCTAssertEqual(gestures.state, .idle)
        _ = gestures.handle(.flagsChanged(rawFlags: 0))
        _ = gestures.handle(.flagsChanged(rawFlags: rightOption))
        XCTAssertEqual(gestures.state, .pending)
    }

    func test_timed_key_ignored_when_minutes_not_positive() async {
        let task = await ask(request(minutes: 0))
        clock.advance(by: 0.3)
        XCTAssertFalse(controller.offersTimed)
        tap.press(.timed)
        controller.choose(.allowTimed(minutes: 15))
        XCTAssertNotNil(controller.current, "no timed grant to offer")
        tap.press(.yes)
        let outcome = await task.value
        XCTAssertEqual(outcome, .allow)
    }

    func test_cancel_all_denies_every_waiting_request() async {
        let first = await ask(request())
        let second = await ask(request("Codex"))
        controller.cancelAll()
        let a = await first.value
        let b = await second.value
        XCTAssertEqual(a, .deny)
        XCTAssertEqual(b, .deny)
        XCTAssertNil(controller.current)
        XCTAssertFalse(tap.isRunning)
        clock.advance(by: 120)   // stale timers fire nothing
        await settle()
    }

    func test_resolve_without_prompt_is_ignored() {
        controller.resolve(.allow)
        XCTAssertNil(controller.current)
        XCTAssertEqual(tap.startCount, 0)
    }

    func test_active_flag_follows_queue() async {
        var changes: [Bool] = []
        let cancellable = controller.$current.map { $0 != nil }.removeDuplicates().sink { changes.append($0) }
        let task = await ask(request())
        controller.resolve(.deny)
        _ = await task.value
        XCTAssertEqual(changes, [false, true, false])
        cancellable.cancel()
    }

    // MARK: - Key filter (what the real tap swallows)

    private func down(_ code: Int, armed: Bool = true, flags: CGEventFlags = [], isRepeat: Bool = false,
                      mode: CaseApprovalKeyMode = .keys(timed: true), _ filter: inout CaseApprovalKeyFilter) -> CaseApprovalKeyFilter.Decision {
        filter.decide(type: .keyDown, keyCode: Int64(code), flags: flags, isRepeat: isRepeat, armed: armed, mode: mode)
    }

    private func up(_ code: Int, armed: Bool = true, _ filter: inout CaseApprovalKeyFilter) -> CaseApprovalKeyFilter.Decision {
        filter.decide(type: .keyUp, keyCode: Int64(code), flags: [], isRepeat: false, armed: armed, mode: .keys(timed: true))
    }

    func test_filter_maps_physical_keys_on_any_layout() {
        for (code, answer) in [(kVK_ANSI_N, CaseApprovalKey.no), (kVK_ANSI_Y, .yes),
                               (kVK_ANSI_A, .timed), (kVK_Escape, .escape)] {
            XCTAssertEqual(CaseApprovalKeyFilter.key(forKeyCode: Int64(code)), answer)
        }
    }

    func test_filter_passes_all_other_keys_including_digits_and_navigation() {
        let answers = Set([kVK_ANSI_N, kVK_ANSI_Y, kVK_ANSI_A, kVK_Escape])
        var filter = CaseApprovalKeyFilter()
        for code in 0...127 where !answers.contains(code) {
            XCTAssertNil(CaseApprovalKeyFilter.key(forKeyCode: Int64(code)))
            XCTAssertEqual(down(code, &filter), .init(swallow: false, key: nil), "key \(code)")
            XCTAssertEqual(down(code, isRepeat: true, &filter), .init(swallow: false, key: nil))
            XCTAssertEqual(up(code, &filter), .init(swallow: false, key: nil))
        }
    }

    func test_filter_swallows_only_answer_presses_and_their_releases_when_armed() {
        var filter = CaseApprovalKeyFilter()
        for (code, answer) in [(kVK_ANSI_N, CaseApprovalKey.no), (kVK_ANSI_Y, .yes),
                               (kVK_ANSI_A, .timed)] {
            XCTAssertEqual(down(code, flags: .maskAlternate, &filter), .init(swallow: true, key: answer))
            XCTAssertEqual(up(code, &filter), .init(swallow: true, key: nil), "its key-up goes with it")
        }
    }

    func test_filter_passes_everything_while_unarmed() {
        var filter = CaseApprovalKeyFilter()
        for code in 0...127 {
            XCTAssertEqual(down(code, armed: false, &filter), .init(swallow: false, key: nil))
        }
        // The key-up of a press that went through is not swallowed after arming either.
        XCTAssertEqual(up(kVK_ANSI_Y, armed: true, &filter), .init(swallow: false, key: nil))
    }

    func test_keys_require_only_option_and_never_consume_escape() {
        var filter = CaseApprovalKeyFilter()
        let modifiers: [CGEventFlags] = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
        for code in [kVK_ANSI_N, kVK_ANSI_Y, kVK_ANSI_A, kVK_Escape] {
            for bits in 0..<32 {
                var flags: CGEventFlags = []
                for i in modifiers.indices where bits & (1 << i) != 0 { flags.insert(modifiers[i]) }
                let shouldAnswer = code != kVK_Escape && flags == .maskAlternate
                XCTAssertEqual(down(code, armed: false, flags: flags, &filter).swallow, false)
                XCTAssertEqual(down(code, flags: flags, &filter).swallow, shouldAnswer)
                XCTAssertEqual(up(code, &filter).swallow, shouldAnswer)
            }
        }
        XCTAssertFalse(down(kVK_Escape, mode: .keys(timed: false), &filter).swallow)
        XCTAssertEqual(down(kVK_Escape, mode: .confirmation, &filter), .init(swallow: true, key: .escape))
        XCTAssertTrue(up(kVK_Escape, &filter).swallow)
        XCTAssertFalse(down(kVK_ANSI_A, flags: .maskAlternate, mode: .confirmation, &filter).swallow)
        XCTAssertEqual(down(kVK_ANSI_N, flags: .maskAlternate, mode: .confirmation, &filter).key, .no)
        XCTAssertTrue(up(kVK_ANSI_N, &filter).swallow)
        XCTAssertFalse(down(kVK_ANSI_A, flags: .maskAlternate, mode: .keys(timed: false), &filter).swallow)
        XCTAssertFalse(filter.decide(type: .keyDown, keyCode: Int64(kVK_ANSI_A), flags: .maskAlternate,
                                     isRepeat: false, armed: true, mode: .keys(timed: true),
                                     sourceTag: SpaceHoldMonitor.syntheticEventTag).swallow)
        XCTAssertEqual(down(kVK_ANSI_Y, flags: [.maskAlternate, .maskAlphaShift], &filter).key, .yes)
    }

    func test_connection_keeps_plain_keys_and_cannot_reuse_a_held_case_key() {
        var filter = CaseApprovalKeyFilter()
        XCTAssertEqual(down(kVK_ANSI_Y, flags: .maskAlternate, &filter).key, .yes)
        XCTAssertNil(down(kVK_ANSI_Y, mode: .connection, &filter).key)
        XCTAssertTrue(up(kVK_ANSI_Y, &filter).swallow)
        for code in [kVK_ANSI_N, kVK_ANSI_Y, kVK_Escape] {
            XCTAssertFalse(down(code, flags: .maskAlternate, mode: .connection, &filter).swallow)
            for flags in [CGEventFlags(), .maskShift] {
                XCTAssertTrue(down(code, flags: flags, mode: .connection, &filter).swallow)
                XCTAssertTrue(up(code, &filter).swallow)
            }
        }
        XCTAssertFalse(down(kVK_ANSI_A, mode: .connection, &filter).swallow)
    }

    func test_filter_autorepeat_of_a_key_held_before_the_prompt_passes() {
        var filter = CaseApprovalKeyFilter()
        XCTAssertEqual(down(kVK_ANSI_Y, flags: .maskAlternate, isRepeat: true, &filter), .init(swallow: false, key: nil))
        // A repeat of a press we took is swallowed without answering again.
        XCTAssertEqual(down(kVK_ANSI_N, flags: .maskAlternate, &filter), .init(swallow: true, key: .no))
        XCTAssertEqual(down(kVK_ANSI_N, isRepeat: true, &filter), .init(swallow: true, key: nil))
        XCTAssertEqual(up(kVK_ANSI_N, &filter), .init(swallow: true, key: nil))
        XCTAssertEqual(up(kVK_ANSI_N, &filter), .init(swallow: false, key: nil))
    }

    // MARK: - Island integration

    /// The actual compact island in an unshown host, with no Agent session.
    func test_case_decision_in_idle_wing() async throws {
        let suite = "CaseWing." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let output = ProcessInfo.processInfo.environment["WHYTAP_CASE_WING_FRAMES"]
        let state = AppState()
        controller.$keyDecision.assign(to: &state.$caseDecision)
        let store = AskResponseStore()
        let flow = IslandAgentFlowStore(responseStore: store, agentProviderBrand: { nil })
        for allow in [true, false] {
            let notch: CGFloat = allow ? IslandFrameLayout.syntheticNotchWidth : 204
            let height: CGFloat = allow ? IslandFrameLayout.minCompactHeight : 36
            let width = notch + IslandFrameLayout.leftSideWidth + IslandFrameLayout.rightSideWidth
            let left = IslandHoverPanelHitZone.leftHostReservation(compactWidth: width)
            let size = CGSize(width: 400, height: 52)
            let view = IslandView(compactHeight: height, compactWidth: width, notchWidth: notch,
                                  appState: state, hoverHitBridge: IslandHoverHitBridge(), agentFlow: flow,
                                  displayPreferences: DisplayPreferences(defaults: defaults),
                                  hoverLayout: HoverLayoutStore(defaults: defaults))
                .frame(width: left + width + IslandFrameLayout.rightAgentZoneWidth,
                       height: height + IslandDropModeControl.hoverPanelHeight
                        + IslandFrameLayout.agentWingGap + IslandFrameLayout.agentAnswerZoneHeight)
                .offset(x: (size.width - width) / 2 - left)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .clipped()
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }
            let task = await ask(request("Demo", command: "demo"))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            clock.advance(by: 0.3)
            tap.press(allow ? .yes : .no)
            let start = SuspendingClock.now
            let result = await task.value
            XCTAssertEqual(result, allow ? .allow : .deny)
            XCTAssertFalse(tap.isRunning || flow.isActive)
            XCTAssertEqual(state.agentPhase, .idle)
            XCTAssertNil(store.approvalFeedback)
            XCTAssertEqual(state.caseDecision?.allow, allow)
            func capture() throws -> NSBitmapImageRep {
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                return bitmap
            }
            func markBounds() throws -> CGRect {
                let bitmap = try capture()
                let scale = CGFloat(bitmap.pixelsWide) / size.width
                var bounds = CGRect.null
                for y in 0..<Int(height * scale) {
                    for x in Int((size.width + notch) / 2 * scale)..<bitmap.pixelsWide {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                              color.alphaComponent > 0.6 else { continue }
                        let delta = color.greenComponent - color.redComponent
                        if (allow ? delta : -delta) > 0.25 {
                            bounds = bounds.union(CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale,
                                                        width: 1 / scale, height: 1 / scale))
                        }
                    }
                }
                return bounds
            }
            for i in output == nil ? [36] : Array(0..<150) {
                try await Task.sleep(until: start + .seconds(Double(i) / 30), clock: .suspending)
                if i == 36 {
                    XCTAssertTrue(state.caseDecision?.holding == true)
                    let bitmap = try capture()
                    let scale = CGFloat(bitmap.pixelsWide) / size.width
                    let leftEnd = Int((size.width - notch) / 2 * scale)
                    let hasIdleOrb = (0..<Int(height * scale)).contains { y in
                        (0..<leftEnd).contains { x in
                            guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                            return c.alphaComponent > 0.6 && min(c.redComponent, c.blueComponent, c.greenComponent) > 0.7
                        }
                    }
                    XCTAssertFalse(hasIdleOrb)
                    let bounds = try markBounds()
                    XCTAssertEqual(bounds.midX, size.width / 2 + width / 2 - IslandFrameLayout.rightSideWidth / 2, accuracy: 1)
                    XCTAssertEqual(bounds.midY, height / 2, accuracy: 1)
                    let expectedWidth = height * (height < 30 ? 0.665 : 0.61) * (allow ? 0.57 : 0.928)
                    XCTAssertEqual(bounds.width, expectedWidth, accuracy: 1)
                }
                if let output {
                    let name = (allow ? "allow" : "deny") + String(format: "-%03d.png", i)
                    let data = try XCTUnwrap(capture().representation(using: .png, properties: [:]))
                    try data.write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
                }
            }
            if output == nil {
                state.justUpdatedVersion = "1.0"
                try await Task.sleep(for: .milliseconds(300))
                XCTAssertTrue(try markBounds().isNull)
                state.justUpdatedVersion = nil
                flow.agentPhaseChanged(.executing)
                try await Task.sleep(for: .milliseconds(300))
                XCTAssertTrue(flow.isActive)
                XCTAssertTrue(try markBounds().isNull)
                flow.agentPhaseChanged(.idle)
                controller.cancelAll()
            }
            XCTAssertNil(state.caseDecision)
        }
    }

    func test_case_approval_is_an_idle_blocker() {
        let clear = IslandIdleBlockers(
            dropFlowActive: false, agentPhaseActive: false, agentPanelVisible: false,
            meetingSuggestionActive: false, meetingRecordingActive: false, updateAvailable: false,
            justUpdatedVisible: false, rightModifierHeld: false,
            programmaticHoverExpansion: false)
        XCTAssertFalse(clear.isBusy)
        var asking = clear
        asking.caseApprovalActive = true
        XCTAssertTrue(asking.isBusy)
        var mark = clear
        mark.caseDecisionVisible = true
        XCTAssertTrue(mark.isBusy)
        XCTAssertFalse(mark.agentPanelVisible || mark.caseApprovalActive)
    }

    func test_hover_drawer_does_not_open_over_the_prompt() {
        XCTAssertTrue(IslandHoverPolicy.allowsExpansion(meetingSuggestionActive: false))
        XCTAssertFalse(IslandHoverPolicy.allowsExpansion(meetingSuggestionActive: false, caseApprovalActive: true))
    }

    func test_help_lists_the_approval_keys() {
        let rows = HelpWindowContent.hotkeyRows(for: .defaults)
        func caps(_ title: String) -> [KeycapContent]? { rows.first { $0.title == title }?.contents }
        XCTAssertEqual(caps("Case — allow"), [.text(HotkeyGlyph.option), .text("Y")])
        XCTAssertEqual(caps("Case — deny"), [.text(HotkeyGlyph.option), .text("N")])
        XCTAssertEqual(caps("Case — allow for minutes"), [.text(HotkeyGlyph.option), .text("A")])
    }

    func test_view_copy() {
        let r = request("Claude Code", project: "alpha", keys: ["KEY_A", "KEY_B"], minutes: 15)
        XCTAssertEqual(CaseApprovalView.titleText(r), "Claude Code wants to run a command")
        XCTAssertEqual(CaseApprovalView.keysText(r), "alpha: KEY_A, KEY_B")
        XCTAssertEqual(CaseApprovalView.timedTitle(minutes: 15), "Allow for 15 min")
    }
}

@MainActor
final class CaseApprovalMinutesFieldTests: XCTestCase {
    func test_native_formatter_blocks_letters_and_paste_but_allows_digit_drafts() throws {
        let field = CaseApprovalMinutesTextField()
        let formatter = try XCTUnwrap(field.formatter as? CaseApprovalMinutesFormatter)
        for text in ["", "0", "15", "240", "999"] {
            XCTAssertTrue(formatter.isPartialStringValid(text, newEditingString: nil, errorDescription: nil), text)
        }
        for text in ["Y", "N", "A", "abc", "15a", "3foo7", "-1", "1.5", " 15", "１５", "١٥"] {
            XCTAssertFalse(formatter.isPartialStringValid(text, newEditingString: nil, errorDescription: nil), text)
        }
    }

    func test_native_editor_rejects_non_digits_without_changing_the_duration() throws {
        _ = NSApplication.shared
        let field = CaseApprovalMinutesTextField(frame: NSRect(x: 0, y: 0, width: 60, height: 24))
        field.stringValue = "15"
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 100, height: 60),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = field
        defer { window.contentView = nil; window.close() }
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        editor.insertText("37", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, "37")
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        editor.insertText("A", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, "37", "Letters must never appear in the minutes field")
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        editor.insertText("12abc", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, "37", "A mixed paste must be rejected as a whole")
        XCTAssertFalse(window.isVisible || window.isKeyWindow)
    }

    func test_duration_validation_and_native_edit_commands() {
        for text in ["", "0", "241", "-1", "1.5", "1e2", " 15", "999999999999999999999999"] {
            XCTAssertNil(CaseApprovalMinutesField.minutes(from: text), text)
        }
        XCTAssertEqual(CaseApprovalMinutesField.minutes(from: "1"), 1)
        XCTAssertEqual(CaseApprovalMinutesField.minutes(from: "240"), 240)
        var values: [Int] = []
        var validity: [Bool] = []
        var editing: [Bool] = []
        let editor = CaseApprovalMinutesField(value: 15, onChange: { values.append($0) },
                                             onEditingChange: { editing.append($0) },
                                             onValidityChange: { validity.append($0) })
        let coordinator = editor.makeCoordinator()
        let field = NSTextField()
        coordinator.controlTextDidBeginEditing(Notification(name: NSControl.textDidBeginEditingNotification, object: field))
        field.stringValue = "37"
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        field.stringValue = "999"
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual(values, [37], "invalid drafts never change the duration")
        XCTAssertEqual(validity, [true, false])
        coordinator.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        XCTAssertEqual(field.stringValue, "37", "revert to the last valid number, even before SwiftUI's next update")
        XCTAssertEqual(editing, [true, false])
        XCTAssertTrue(coordinator.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(values.last, 15, "Escape cancels the duration edit, not the key request")
        XCTAssertEqual(field.stringValue, "15")
        XCTAssertTrue(coordinator.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
    }
}

/// Offscreen layout checks of the prompt card; never orders a window front.
/// Set EXODIA_CASE_PROOF_DIR to also write PNGs.
@MainActor
final class CaseApprovalViewRenderTests: XCTestCase {
    func test_shared_choice_highlights_hover_and_press_only_when_enabled() {
        let hover = DecisionStyle.fillOpacity(enabled: true, chosen: false, pressed: false, hovered: true)
        XCTAssertGreaterThan(hover, 0)
        XCTAssertGreaterThan(DecisionStyle.fillOpacity(enabled: true, chosen: false, pressed: true, hovered: true), hover)
        XCTAssertEqual(DecisionStyle.fillOpacity(enabled: false, chosen: false, pressed: true, hovered: true), 0)
        XCTAssertEqual(DecisionStyle.fillOpacity(enabled: true, chosen: false, pressed: false, hovered: false), 0)
    }

    func test_allowlist_groups_preserve_project_and_key_order() throws {
        let review = try XCTUnwrap(allowlistRequest().allowlist)
        XCTAssertEqual(CaseAllowlistView.groups(review.keys), [
            .init(project: "Reports", names: ["DEMO_URL", "DEMO_TOKEN"]),
            .init(project: "Studio / dev", names: ["DEMO_KEY"]),
        ])
    }

    func test_allowlist_review_layout_offscreen() throws {
        try withBrandAssets { try renderAllowlistReviews() }
    }

    private func renderAllowlistReviews() throws {
        _ = NSApplication.shared
        for (name, width) in [("allowlist", 312), ("allowlist-narrow", 260),
                              ("allowlist-many", 312), ("allowlist-multi", 312), ("allowlist-unarmed", 312)] {
            let narrow = width == 260
            let size = CGSize(width: width + 24, height: 456)
            let prompt = allowlistRequest(long: narrow || name == "allowlist-many")
            let review = try XCTUnwrap(prompt.allowlist)
            var selected: Set<UUID> = [review.requesterID]
            if name == "allowlist-multi" {
                selected.insert(try XCTUnwrap(review.agents.first { $0.identity == CaseKnownClient.claudeCode.identity }).id)
            }
            var cardSize = CGSize.zero
            let card = CaseApprovalView(request: prompt, width: CGFloat(width),
                                        pendingCount: narrow ? 2 : 0, isArmed: name != "allowlist-unarmed",
                                        onChoose: { _ in XCTFail() }, reviewLimit: narrow ? 168 : 270,
                                        optionHeld: narrow, selectedAgentIDs: selected)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
                .padding(.top, 12)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(Color(white: 0.8))
            let host = NSHostingView(rootView: card)
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            host.layoutSubtreeIfNeeded()
            XCTAssertFalse(window.isVisible || window.isKeyWindow)
            XCTAssertEqual(cardSize.width, CGFloat(width))
            XCTAssertGreaterThan(cardSize.height, 220)
            XCTAssertLessThanOrEqual(cardSize.height, narrow ? 328 : 430)
            func containsMinutes(_ view: NSView) -> Bool {
                view is CaseApprovalMinutesTextField || view.subviews.contains(where: containsMinutes)
            }
            XCTAssertFalse(containsMinutes(host))
            if let output = ProcessInfo.processInfo.environment["EXODIA_CASE_PROOF_DIR"] {
                let directory = URL(fileURLWithPath: output, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let height = ceil(cardSize.height) + 24
                let rect = NSRect(x: 0, y: host.isFlipped ? 0 : host.bounds.height - height,
                                  width: size.width, height: height)
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
                host.cacheDisplay(in: rect, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: directory.appendingPathComponent(name + ".png"))
            }
        }
    }

    func test_case_action_rows_show_feedback_only_when_enabled() {
        func appearance(enabled: Bool = true, focused: Bool = false,
                        hovered: Bool = false, pressed: Bool = false) -> CapsuleControlStyle.Appearance {
            CapsuleControlStyle.Appearance(kind: .row, enabled: enabled, focused: focused,
                                           hovered: hovered, pressed: pressed)
        }
        let rest = appearance()
        XCTAssertGreaterThan(appearance(hovered: true).labelOpacity, rest.labelOpacity)
        XCTAssertGreaterThan(appearance(focused: true).labelOpacity, rest.labelOpacity)
        XCTAssertLessThan(appearance(pressed: true).labelOpacity, rest.labelOpacity)
        let disabled = appearance(enabled: false)
        let attempted = appearance(enabled: false, focused: true, hovered: true, pressed: true)
        XCTAssertLessThan(disabled.labelOpacity, rest.labelOpacity)
        XCTAssertEqual(disabled.labelOpacity, attempted.labelOpacity)
    }

    func test_key_branches_grow_with_wrapped_names_and_scroll_without_moving_decisions() throws {
        func size(project: String, keys: [String], width: CGFloat = 260) -> CGSize {
            let request = CaseApprovalRequest(appName: "Demo", projectName: project, keyNames: keys,
                                              command: "true", timedMinutes: 15)
            let view = CaseApprovalView(request: request, width: width, pendingCount: 0, isArmed: true,
                                        onChoose: { _ in XCTFail() })
            return NSHostingView(rootView: view).fittingSize
        }
        let compact = size(project: "demo", keys: ["LABEL"])
        let four = size(project: "demo", keys: ["LABEL", "LOGGING", "DEMO_URL", "DEMO_ID"])
        XCTAssertEqual(four.height - compact.height, 51, accuracy: 1)
        let project = String(repeating: "W", count: CaseProjectInfo.maxNameCharacters)
        let key = String(repeating: "M", count: CaseNameNormalizer.maxNormalizedLength)
        XCTAssertEqual(CaseProjectInfo.normalizedName(project), project)
        XCTAssertEqual(try CaseNameNormalizer.normalizedName(key), key)
        let extreme = size(project: project, keys: [key])
        XCTAssertEqual(extreme.width, 260)
        XCTAssertGreaterThan(extreme.height, compact.height + 52)
        XCTAssertLessThan(extreme.height, 320)
        let many = size(project: "demo", keys: (0..<50).map { "DEMO_KEY_\($0)" })
        XCTAssertLessThan(many.height, 360)
        XCTAssertEqual(many.height, size(project: "demo", keys: (0..<90).map { "DEMO_KEY_\($0)" }).height)
    }

    private struct EditableCard: View {
        @State private var minutes = 15
        let choose: (CaseApprovalOutcome) -> Void
        let editing: (Bool) -> Void
        var body: some View {
            let request = CaseApprovalRequest(appName: "Demo", projectName: "Sample", keyNames: ["LOGGING"],
                                              command: "true", timedMinutes: 15)
            CaseApprovalView(request: request, width: 312, pendingCount: 0, isArmed: true,
                             onChoose: choose, timedMinutes: minutes, onTimedMinutesChange: { minutes = $0 },
                             onMinutesEditingChange: editing)
        }
    }

    func test_case_clicks_in_isolated_card() throws {
        var outcomes: [CaseApprovalOutcome] = []
        var editing = false
        let host = NSHostingView(rootView: EditableCard(choose: { outcomes.append($0) }, editing: { editing = $0 }))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 312, height: 300),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else { return XCTFail("No isolated window") }
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertEqual(window.alphaValue, 0)
        var top: CGFloat { host.bounds.midY + host.fittingSize.height / 2 }
        func click(_ x: CGFloat, _ y: CGFloat) throws {
            try caseClick(window, at: NSPoint(x: x, y: y))
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            host.layoutSubtreeIfNeeded()
        }
        let closed = host.fittingSize.height
        try click(275, top - 26)
        XCTAssertGreaterThan(host.fittingSize.height, closed)
        try click(32, top - 26)
        XCTAssertEqual(host.fittingSize.height, closed, accuracy: 1)
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertTrue(outcomes.isEmpty, "Reviewing the command must never decide")
        func findEditor(in view: NSView) -> CaseApprovalMinutesField.Editor? {
            if let editor = view as? CaseApprovalMinutesField.Editor { return editor }
            return view.subviews.compactMap(findEditor).first
        }
        let native = try XCTUnwrap(findEditor(in: host))
        let rect = native.convert(native.bounds, to: nil)
        let row = rect.midY
        for offset in [-14, -11, 0, 11, 14] {
            let editPoint = NSPoint(x: rect.midX, y: row + CGFloat(offset))
            let hit = host.hitTest(editPoint)
            XCTAssertTrue(hit is CaseApprovalMinutesTextField || hit is CaseApprovalMinutesField.Editor,
                          "Editor must own the number and border at \(offset), got \(String(describing: hit?.frame))")
        }
        XCTAssertEqual(native.field.stringValue, "15")
        XCTAssertFalse(editing)
        for x: CGFloat in [rect.minX - 4, rect.maxX + 8, 300] {
            try click(x, row)
            XCTAssertTrue(outcomes.isEmpty, "A label, gap or empty space approved at x = \(x)")
        }
        for (x, y): (CGFloat, CGFloat) in [(rect.minX + 3, -11), (rect.maxX - 3, 11), (rect.midX, 0)] {
            let point = NSPoint(x: x, y: row + y)
            guard host.hitTest(point) is CaseApprovalMinutesField.Editor else {
                return XCTFail("First click at \(point) must enter the whole-value editor")
            }
            try click(x, row + y)
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
            XCTAssertTrue(editing)
            XCTAssertEqual(host.fittingSize.height, closed, accuracy: 1, "The field edits in place")
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 2))
            if y == 0 {
                editor.insertText("37", replacementRange: editor.selectedRange())
                XCTAssertEqual(editor.string, "37")
            }
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            XCTAssertTrue(outcomes.isEmpty, "Editing and Return must never approve")
        }
        // An invalid draft must disable the button, even if the click
        // changes focus and AppKit restores the last valid value.
        try click(rect.midX, row - 11)
        let draft = try XCTUnwrap(window.firstResponder as? NSTextView)
        draft.insertText("241", replacementRange: draft.selectedRange())
        XCTAssertEqual(draft.string, "241")
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        try click(50, row)
        XCTAssertTrue(outcomes.isEmpty)
        if window.firstResponder === draft {
            draft.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        XCTAssertEqual(native.field.stringValue, "37")
        try click(rect.midX, row)
        let current = try XCTUnwrap(window.firstResponder as? NSTextView)
        current.insertText("240", replacementRange: current.selectedRange())
        XCTAssertTrue(editing)
        current.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        XCTAssertFalse(editing)
        XCTAssertEqual(native.field.stringValue, "37", "Escape restores the value from before editing")
        try click(275, top - 26)
        try click(275, top - 26)
        XCTAssertTrue(outcomes.isEmpty, "Neither field editing nor disclosure can decide")
        try click(50, row)
        XCTAssertEqual(outcomes, [.allowTimed(minutes: 37)])
        try click(70, row + 29)
        try click(240, row - 29)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertEqual(outcomes, [.allowTimed(minutes: 37), .allow, .deny])
    }

    func test_agent_and_case_use_the_same_island_geometry() async throws {
        let suite = "CaseCard." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let long = (1...24).map { "demo --step \($0) --mode preview" }.joined(separator: "\n")
        for (name, width) in [("agent", 312), ("case", 312), ("narrow", 260),
                              ("held", 312), ("focus", 312), ("time", 312), ("queue", 312),
                              ("long", 312), ("limited", 312), ("disabled", 312), ("untimed", 312)] {
            let w = CGFloat(width), h: CGFloat = 32
            let size = CGSize(width: 360, height: 510)
            let store = AskResponseStore()
            let flow = IslandAgentFlowStore(responseStore: store, agentProviderBrand: { nil })
            let state = AppState()
            let agent = name == "agent"
            if agent {
                await store.consume(AsyncStream {
                    $0.yield(.permissionRequest(id: "sample", toolName: "Bash", summary: "", inputJSON: #"{"command":"true"}"#))
                    $0.finish()
                })
                store.approvalKeys.present(try XCTUnwrap(store.actionablePermission), flags: { [] }) { _ in XCTFail() }
                state.agentPhase = .executing
                flow.agentPhaseChanged(.executing)
                flow.refreshFromResponseStore()
            } else {
                state.caseApprovalActive = true
            }
            defer { store.reset() }
            let request = CaseApprovalRequest(
                appName: name == "narrow" ? "Visual Studio Code Insiders" : "Codex",
                projectName: "example-project / dev", keyNames: name == "narrow" ? ["LOGGING", "DEMO_URL"] : ["LOGGING"],
                command: ["long", "limited"].contains(name) ? long : "true", timedMinutes: name == "untimed" ? 0 : 15)
            let left = IslandHoverPanelHitZone.leftHostReservation(compactWidth: w)
            let island = NSRect(x: 0, y: 0, width: w, height: h)
            let gap = -CaseApprovalPanel.frame(islandFrame: island, cardHeight: 1, meetingNudgeVisible: false, attached: false).maxY
            var cardSize = CGSize.zero
            let view = IslandView(compactHeight: h, compactWidth: w,
                                  notchWidth: w - IslandFrameLayout.leftSideWidth - IslandFrameLayout.rightSideWidth,
                                  appState: state, hoverHitBridge: IslandHoverHitBridge(), agentFlow: flow,
                                  displayPreferences: DisplayPreferences(defaults: defaults),
                                  hoverLayout: HoverLayoutStore(defaults: defaults))
                .frame(width: left + w + IslandFrameLayout.rightAgentZoneWidth,
                       height: h + IslandDropModeControl.hoverPanelHeight
                        + IslandFrameLayout.agentWingGap + IslandFrameLayout.agentAnswerZoneHeight)
                .offset(x: (size.width - w) / 2 - left)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .overlay(alignment: .top) {
                    if !agent {
                        CaseApprovalView(request: request, width: w, pendingCount: ["narrow", "queue"].contains(name) ? 2 : 0,
                                         isArmed: name != "disabled", onChoose: { _ in XCTFail() },
                                         reviewLimit: name == "limited" ? 88 : 270,
                                         optionHeld: name == "held", timedMinutes: ["time", "narrow"].contains(name) ? 240 : nil)
                            .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
                            .padding(.top, h + gap)
                    }
                }
                .clipped()
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(agent ? 700 : 250))
            host.layoutSubtreeIfNeeded()
            if ["long", "limited"].contains(name) {
                let top = size.height - h - gap
                try casePress(window, at: NSPoint(x: size.width / 2 + w / 2 - 35,
                                                  y: top - 30))
                try await Task.sleep(for: .milliseconds(150))
                host.layoutSubtreeIfNeeded()
            }
            if name == "focus" {
                func minutes(in view: NSView) -> CaseApprovalMinutesTextField? {
                    if let field = view as? CaseApprovalMinutesTextField { return field }
                    return view.subviews.compactMap(minutes).first
                }
                let field = try XCTUnwrap(minutes(in: host))
                XCTAssertFalse(window.canBecomeKey)
                field.beginReplacingMinutes()
                try await Task.sleep(for: .milliseconds(90))
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(field.currentEditor()?.selectedRange, NSRange(location: 0, length: 2))
            }
            XCTAssertFalse(window.isVisible || window.isKeyWindow)
            if !agent {
                XCTAssertEqual(cardSize.width, w)
                XCTAssertGreaterThan(cardSize.height, name == "untimed" ? 90 : 100)
                XCTAssertLessThan(cardSize.height, size.height - h - gap)
                if name == "long" { XCTAssertGreaterThan(cardSize.height, 350) }
                if name == "case" { XCTAssertLessThan(cardSize.height, 195) }
                if name == "limited" { XCTAssertLessThan(cardSize.height, 251) }
            }
            if let output = ProcessInfo.processInfo.environment["EXODIA_CASE_PROOF_DIR"] {
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
            }
        }
    }

    func test_prompt_sits_below_the_agent_answer_card_offscreen() throws {
        _ = NSApplication.shared
        // Built-in OpenCode ran `whytap case run`: its answer card and the prompt are both up.
        let island = NSRect(x: 600, y: 1_000, width: 312, height: 32)
        let request = CaseApprovalRequest(appName: "Whytap agent", projectName: "whytap",
                                          keyNames: ["OPENROUTER_API_KEY"],
                                          command: "swift test --filter CaseBrokerTests", timedMinutes: 15)
        let promptHeight = NSHostingView(rootView: CaseApprovalView(
            request: request, width: island.width, pendingCount: 0, isArmed: true, onChoose: { _ in })).fittingSize.height

        let attached = CaseApprovalPanel.frame(islandFrame: island, cardHeight: promptHeight,
                                               meetingNudgeVisible: false)
        XCTAssertEqual(attached.maxY, island.minY + CaseApprovalView.islandSeam, "Switch retains the seam")
        for answerHeight: CGFloat in [0, 96, 240, 480] {
            // The answer card hangs agentWingGap under the island, right-aligned to it.
            let card = NSRect(x: island.maxX - IslandFrameLayout.agentAnswerPanelWidth,
                              y: island.minY - IslandFrameLayout.agentWingGap - answerHeight,
                              width: IslandFrameLayout.agentAnswerPanelWidth, height: answerHeight)
            let prompt = CaseApprovalPanel.frame(islandFrame: island, cardHeight: promptHeight,
                                                 meetingNudgeVisible: false, agentAnswerHeight: answerHeight, attached: false)
            XCTAssertEqual(prompt.width, island.width)
            XCTAssertLessThanOrEqual(prompt.maxY, island.minY + CaseApprovalView.islandSeam)
            if answerHeight > 0 {
                XCTAssertFalse(prompt.intersects(card), "answer \(answerHeight): prompt covers the agent card")
                XCTAssertLessThanOrEqual(prompt.maxY, card.minY - CaseApprovalPanel.agentCardGap + 0.5)
            } else {
                XCTAssertEqual(prompt.maxY, island.minY - IslandAgentAnswerPanelView.approvalGap)
            }
            // A meeting nudge and a card: the prompt goes under the lower of the two.
            let both = CaseApprovalPanel.frame(islandFrame: island, cardHeight: promptHeight,
                                               meetingNudgeVisible: true, agentAnswerHeight: answerHeight, attached: false)
            // A key-use prompt remains detached below a nudge.
            XCTAssertLessThanOrEqual(both.maxY, min(prompt.maxY, island.minY - MeetingPillPanel.suggestionNudgeHeight
                + (answerHeight > 0 ? 0 : CaseApprovalView.islandSeam)))
        }

        // Offscreen picture of the 240 pt case (screen y-up mapped to view y-down).
        let answerHeight: CGFloat = 240
        let card = NSRect(x: island.maxX - IslandFrameLayout.agentAnswerPanelWidth,
                          y: island.minY - IslandFrameLayout.agentWingGap - answerHeight,
                          width: IslandFrameLayout.agentAnswerPanelWidth, height: answerHeight)
        let prompt = CaseApprovalPanel.frame(islandFrame: island, cardHeight: promptHeight,
                                             meetingNudgeVisible: false, agentAnswerHeight: answerHeight, attached: false)
        let originX = card.minX - 24, top = island.maxY + 24
        func place(_ r: NSRect) -> CGPoint { CGPoint(x: r.midX - originX, y: top - r.midY) }
        let size = CGSize(width: card.width + 48, height: top - prompt.minY + 24)
        let scene = ZStack(alignment: .topLeading) {
            Color(white: 0.8)
            RoundedRectangle(cornerRadius: 10).fill(Color.black)
                .frame(width: island.width, height: island.height).position(place(island))
            RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.12))
                .overlay(Text("Agent answer card").foregroundColor(.white))
                .frame(width: card.width, height: card.height).position(place(card))
            CaseApprovalView(request: request, width: island.width, pendingCount: 0, isArmed: true,
                             onChoose: { _ in })
                .frame(width: prompt.width, height: prompt.height).position(place(prompt))
        }
        .frame(width: size.width, height: size.height)
        let host = NSHostingView(rootView: scene)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertFalse(window.isVisible || window.isKeyWindow, "renders stay offscreen")
        if let output = ProcessInfo.processInfo.environment["EXODIA_CASE_PROOF_DIR"] {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: directory.appendingPathComponent("case-approval-under-agent-card.png"))
        }
        window.contentView = nil
        window.close()
    }
}
