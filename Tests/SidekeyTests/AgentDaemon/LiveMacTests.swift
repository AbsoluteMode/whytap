import AppKit
import XCTest
import WhytapCaseKit
@testable import Sidekey

/// A real Use Mac turn, with just the external app, display and voice
/// substituted. Stable test ids let provider scripts name the controls.
@MainActor
final class LiveMacPage {
    let display = LocalLiveDisplay()
    let amount = "003\u{00a0}710,45 ₽"
    var front = AgentMacAccess.App(pid: 421, bundle: "fixture.browser", name: "Browser")
    var bounds = CGRect(x: -1440, y: 320, width: 1440, height: 900)
    var holds = Set<Int>()
    var reads = 0
    var destination = false
    var truncated = false
    var field = ""
    var submissions = [String]()
    var events = [String]()
    var pointers = [LiveMacPointer]()
    var beforePointer: (() async throws -> Void)?
    var afterInput: (() async throws -> Void)?
    var submittedTextLocation: (@Sendable (String) async -> CGPoint?)?
    var activeField = "amount"
    var fieldName = "Amount"
    var pointerBlocked = false
    var activationPoint: CGPoint?
    var pointerReview: (@Sendable (LiveMacPointer) async throws -> LiveMacIntent.Target)?
    var feedback: (@Sendable () async -> LiveMacFeedback?)?
    var prepareEdit: (@Sendable () async throws -> Void)?
    var permission = true
    var legacyReads = 0
    var loadingReads = Set<Int>()
    /// A starting app is in front, but has no window for this many looks.
    var emptyLooks = 0
    var looks = 0

    init() {
        display.route = .init(model: "vendor/agent-model")
    }

    func open(_ live: AgentLiveSession) async throws {
        for _ in 0..<300 where display.sink == nil { try await Task.sleep(for: .milliseconds(3)) }
        await display.send(try display.frame(0.2))
        for _ in 0..<300 where live.screen.state != .sharing { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(live.screen.state, .sharing)
        XCTAssertTrue(live.usingMac)
        XCTAssertNotNil(live.screen.computer)
    }

    func workspace() -> AgentWorkspace {
        var access = AgentMacAccess()
        access.available = { self.permission }
        access.front = { self.front }
        access.displayBounds = { id in
            XCTAssertEqual(id, self.display.display)
            return self.bounds
        }
        access.bindPointer = { [self] app, bounds in try await binding(app, bounds) }
        access.inspect = { [self] app, _, _ in await legacy(app) }
        access.inspectLive = { [self] app, _, text, bounds in try await read(app, text, bounds) }
        return AgentWorkspace(ports: .init(mac: access))
    }

    func legacy(_ app: AgentMacAccess.App) -> AgentMacAccess.Window {
        legacyReads += 1
        return .init(app: app, title: "Regular", controls: [])
    }

    private func read(_ app: AgentMacAccess.App, _ text: Bool, _ rect: CGRect) async throws -> AgentMacAccess.Window {
        reads += 1
        let index = reads
        while holds.contains(index) { try await Task.sleep(for: .milliseconds(3)) }
        let view = LiveMacView(bounds: rect, id: "view-\(index)") { [self] event in await pointer(event) }
        let controls: [AgentMacAccess.Control]
        if loadingReads.contains(index) {
            return .init(app: app, title: "Loading", controls: [], truncated: false, view: view)
        }
        if !destination {
            controls = [
                .init(id: "sum", role: "AXStaticText", label: "Due", text: text ? amount : nil, actions: [],
                      truncated: truncated, perform: { _, _ in XCTFail("Static text must not be activated") }),
                .init(id: "tab", role: pointerBlocked ? "AXButton" : "AXLink", label: "Form", text: nil, actions: [.press],
                      activationPoint: activationPoint,
                      perform: { [self] _, _ in await navigate() })
            ]
        } else {
            controls = [
                .init(id: "field", role: "AXTextField", label: fieldName, text: text ? field : nil,
                      actions: [.setText, .insert, .enter], prepareEdit: prepareEdit,
                      perform: { [self] op, value in await write(op, value) }),
                .init(id: "send", role: "AXButton", label: "Send", text: nil, actions: [.press],
                      perform: { [self] _, _ in await send() }),
                .init(id: "status", role: "AXStaticText", label: "Status", text: text && !submissions.isEmpty ? "Sent" : nil,
                      actions: [], perform: { _, _ in XCTFail("Read only") })
            ]
        }
        return .init(app: app, title: destination ? "Form" : "Source", controls: controls, view: view)
    }

    @MainActor private final class BoundField {
        var id: String
        init(_ id: String) { self.id = id }
    }

    private func focusEmpty(_ point: LiveMacPointer, in bound: BoundField) async throws -> LiveMacIntent.Target {
        guard destination, field.isEmpty, point.point == CGPoint(x: bounds.midX, y: bounds.midY) else {
            throw AgentWorkError.issue("no_focus", "No empty field.")
        }
        events.append("focus")
        activeField = "empty"
        bound.id = activeField
        try await prepareEdit?()
        guard field.isEmpty else { throw AgentMacAccess.changed }
        return .init(role: "AXTextArea", label: fieldName, draft: field)
    }

    private func binding(_ app: AgentMacAccess.App, _ rect: CGRect) throws -> AgentMacAccess.Window {
        looks += 1
        if emptyLooks > 0 {
            emptyLooks -= 1
            throw AgentWorkError.issue("no_window", "No focused window.")
        }
        let focus = BoundField(activeField)
        let caret = activeField.isEmpty ? nil : LiveMacIntent.Target(role: "AXTextField", label: fieldName, draft: field)
        let view = LiveMacView(bounds: rect, id: "first", target: pointerReview, caret: caret, focusField: { [self] point in
            try await focusEmpty(point, in: focus)
        }, insert: { [self] text, beforeReturn in
            try await type(text, focus: focus.id)
            guard let beforeReturn else { return }
            do { try await beforeReturn() } catch AgentWorkError.issue { throw LiveMacTyping.notSent }
            await send()
        }, submittedTextLocation: submittedTextLocation, controlsAfterMiss: { [self] in
            try await read(app, false, rect)
        }, feedback: feedback) { [self] event in
            if await pointerBlocked { throw AgentMacAccess.missedTarget }
            try await beforePointer?()
            let issued = await pointer(event)
            try await afterInput?()
            return issued
        }
        return .init(app: app, title: "Bound window", controls: [], view: view)
    }

    private func type(_ text: String, focus: String) async throws {
        guard focus == activeField else { throw AgentMacAccess.changed }
        guard !focus.isEmpty else { throw AgentWorkError.issue("no_focus", "No text entered.") }
        field += text
        try await afterInput?()
    }

    private func pointer(_ value: LiveMacPointer) -> ContinuousClock.Instant {
        pointers.append(value)
        return .now
    }
    private func navigate() { destination = true; events.append("navigate") }
    private func write(_ op: AgentMacAccess.Operation, _ new: String?) {
        if op == .enter { send(); return }
        events.append(op.rawValue)
        field = (op == .insert ? field : "") + (new ?? "")
    }
    private func send() { events.append("send"); submissions.append(field) }
}

@MainActor
final class LiveMacTests: XCTestCase {
    private func wait(_ ready: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<800 {
            if ready() { return }
            try? await Task.sleep(for: .milliseconds(3))
        }
        XCTFail("Expected Live transition", file: file, line: line)
    }

    private func open(_ page: LiveMacPage, mic: LiveFixtures? = nil) async throws -> (AgentLiveSession, AgentWorkTurn) {
        let mic = mic ?? LiveFixtures()
        let live = mic.session(screen: page.display.screen())
        live.start(usingMac: true)
        await wait { live.phase == .listening }
        try await page.open(live)
        mic.begin()
        mic.end()
        await wait { live.job != nil }
        var options = page.display.route
        let token = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        options.liveTurn = token
        token.computer?.present(try token.latestFrame())
        let work = try AgentFixture.begin(page.workspace(), options: options)
        return (live, work)
    }

    @discardableResult
    private func inspect(_ page: LiveMacPage, _ work: AgentWorkTurn, read: Bool = true) async throws -> String {
        work.pendingMac = page.front
        let result = await work.execute(.macInspect, ["text": .bool(read)])
        return try XCTUnwrap(AgentFixture.decode(result).data.object?["view_id"]?.string, result.text)
    }

    private func act(_ page: LiveMacPage, _ work: AgentWorkTurn, _ args: AgentFields) async -> NativeAgentToolResult {
        work.pendingMac = page.front
        return await work.execute(.macAction, args)
    }

    private func click(_ id: String) -> AgentFields {
        ["id": .string(id), "action": .string("click"), "x": .int(500), "y": .int(250)]
    }

    func testMissingControlOrDisabledActionsDoesNotStartMacInputAndGrantCanRecover() async throws {
        let feed = LocalLiveDisplay(), mic = LiveFixtures()
        let live = mic.session(screen: feed.screen())
        defer { live.stop() }
        feed.route = .init(model: "fixture", allowActions: false)
        live.start(usingMac: true)
        XCTAssertEqual(live.phase, .problem(LiveFailure.actionsOff.message))
        XCTAssertFalse(live.active)
        feed.route = .init(model: "fixture")
        feed.controlGranted = false
        live.retry()
        XCTAssertEqual(live.phase, .problem(LiveFailure.accessibility.message))
        XCTAssertEqual(mic.micOpens, 0)
        XCTAssertEqual(feed.starts, 0)
        XCTAssertEqual(feed.controlSettings, 0)
        live.retry()
        XCTAssertEqual(feed.controlSettings, 1)
        feed.controlGranted = true
        live.retry()
        await wait { feed.sink != nil }
        await feed.send(try feed.frame(0))
        await wait { live.screen.state == .sharing }
        XCTAssertNotNil(live.screen.computer)
        mic.begin()
        mic.end()
        await wait { live.job != nil }
        let job = try XCTUnwrap(live.job)
        feed.controlGranted = false
        live.screen.recheck()
        XCTAssertEqual(live.screen.state, .accessibility)
        XCTAssertEqual(mic.cancelled, [job])
        XCTAssertNil(live.screen.computer)
        XCTAssertEqual(feed.stops, 1)
        live.toggleScreen()
        XCTAssertEqual(feed.controlSettings, 2)
        XCTAssertEqual(feed.starts, 1)
    }

    func testRightClickUsesRightButtonDownAndUpOnTheRequestedDisplayPoint() throws {
        let bounds = CGRect(x: -1440, y: 320, width: 1440, height: 900)
        let input = try LiveMacPointer(kind: .rightClick,
                                       args: ["action": .string("right_click"), "x": .int(500), "y": .int(250)], bounds: bounds)
        let events = try input.events(in: .init(number: 4_242, frame: CGRect(x: -900, y: 500, width: 600, height: 400)))
        XCTAssertEqual(events.map(\.type), [.rightMouseDown, .rightMouseUp])
        for event in events {
            // Without a window the receiving app drops the event, and the
            // point has to be measured from that window's top left corner.
            XCTAssertEqual(event.location, CGPoint(x: 180, y: 45))
            XCTAssertEqual(NSEvent(cgEvent: event)?.windowNumber, 4_242)
            XCTAssertEqual(event.getIntegerValueField(.mouseEventButtonNumber), 1)
            XCTAssertEqual(event.getIntegerValueField(.mouseEventClickState), 1)
            XCTAssertTrue(event.flags.isEmpty)
        }
    }

    // WHY: .project-docs/decisions/2026-12-27-live-computer-use-reliability.md
    func testClickIgnoresABlinkingCaretButNotAMovedTarget() throws {
        let bounds = CGRect(x: 0, y: 0, width: 160, height: 94)
        let pointer = try LiveMacPointer(kind: .click, args: ["action": .string("click"), "x": .int(500), "y": .int(500)],
                                         bounds: bounds)
        func view(_ mark: CGRect?) throws -> LiveScreenFrame {
            let bitmap = try XCTUnwrap(AgentShotRenderer.bitmap(160, 94))
            bitmap.setFillColor(gray: 0.9, alpha: 1)
            bitmap.fill(bounds)
            bitmap.setFillColor(gray: 0, alpha: 1)
            if let mark { bitmap.fill(mark) }
            return .init(source: .init(image: try XCTUnwrap(bitmap.makeImage()), display: 1, scale: 1))
        }
        let blank = try view(nil)
        for (mark, same) in [(CGRect(x: 84, y: 40, width: 2, height: 16), true), (CGRect(x: 84, y: 40, width: 6, height: 3), false),
                             (CGRect(x: 10, y: 40, width: 20, height: 16), true)] {
            XCTAssertEqual(pointer.matches(shown: blank, latest: try view(mark), bounds: bounds), same, "\(mark)")
            XCTAssertEqual(pointer.matches(shown: try view(mark), latest: blank, bounds: bounds), same, "\(mark)")
        }
        // Two thin changes apart from each other are a shift, not a caret.
        XCTAssertFalse(pointer.matches(shown: try view(CGRect(x: 70, y: 40, width: 1, height: 10)),
                                       latest: try view(CGRect(x: 90, y: 40, width: 1, height: 10)), bounds: bounds))
    }

    func testComputerClicksAndReturnHaveNoCommandFlagAndDoNotCancelThePhysicalHold() throws {
        let rect = CGRect(x: 0, y: 0, width: 800, height: 600)
        for kind in [LiveMacPointer.Kind.click, .rightClick] {
            let pointer = try LiveMacPointer(kind: kind, args: ["action": .string(kind.rawValue),
                "x": .int(100), "y": .int(200)], bounds: rect)
            for event in try pointer.events(in: .init(number: 7, frame: rect)) {
                XCTAssertTrue(RightCmdGestureMonitor.isSyntheticInput(event))
                XCTAssertTrue(event.flags.isEmpty)
            }
        }
        let key = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true))
        key.flags = .maskCommand
        XCTAssertFalse(RightCmdGestureMonitor.isSyntheticInput(key))
        LiveMacPointer.prepare(key)
        XCTAssertTrue(RightCmdGestureMonitor.isSyntheticInput(key))
        XCTAssertTrue(key.flags.isEmpty)
        let user = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                        mouseCursorPosition: .zero, mouseButton: .left))
        XCTAssertFalse(RightCmdGestureMonitor.isSyntheticInput(user))
        XCTAssertFalse(RightCmdGestureMonitor.isSyntheticInput(nil))
    }

    func testTypingPreservesWhitespaceAndReplacesTheUTF16SelectionOnly() throws {
        let value = "A🐳Б"
        let selected = NSRange(location: 1, length: 2)
        XCTAssertEqual(try AgentMacWindow.inserting("  мир  ", into: value, selection: selected), "A  мир  Б")
        XCTAssertEqual(try AgentMacWindow.inserting("Z", into: value, selection: .init(location: 3, length: 0)), "A🐳ZБ")
        XCTAssertEqual(try AgentMacWindow.inserting("Я", into: "", selection: nil), "Я")
        XCTAssertThrowsError(try AgentMacWindow.inserting("Z", into: value, selection: nil))
        XCTAssertThrowsError(try AgentMacWindow.inserting("Z", into: value, selection: .init(location: 2, length: 0)))
        XCTAssertThrowsError(try AgentMacWindow.inserting("Z", into: value, selection: .init(location: .max, length: 2)))
        XCTAssertThrowsError(try AgentMacWindow.inserting("Z", into: "а\u{0301}б", selection: .init(location: 0, length: 1)))
    }

    func testEditableControlsGetACaretAndEmptyComboReceivesOneVerifiedValueWrite() {
        for role in ["AXTextField", "AXComboBox", "AXTextArea"] {
            XCTAssertFalse(AgentMacWindow.prefersPress(role: role))
        }
        XCTAssertTrue(AgentMacWindow.prefersPress(role: "AXButton"))
        XCTAssertTrue(AgentMacWindow.useValueWrite(role: "AXComboBox", value: "", actions: [.insert, .setText]))
        XCTAssertTrue(AgentMacWindow.useValueWrite(role: "AXTextArea", value: "", actions: [.insert, .setText]))
        XCTAssertFalse(AgentMacWindow.useValueWrite(role: "AXTextArea", value: "", actions: [.insert]))
        XCTAssertFalse(AgentMacWindow.useValueWrite(role: "AXTextArea", value: " ", actions: [.insert, .setText]))
        XCTAssertFalse(AgentMacWindow.useValueWrite(role: "AXComboBox", value: "keep", actions: [.insert, .setText]))
        XCTAssertFalse(AgentMacWindow.useValueWrite(role: "AXTextArea", value: "keep", actions: [.insert, .setText]))
        XCTAssertFalse(AgentMacWindow.useValueWrite(role: "AXComboBox", value: "", actions: [.insert]))
    }

    func testFillFieldNeverFollowsANewCaretOrAnInterruptionDuringFocus() async throws {
        for change in ["permission", "app", "display", "focus", "draft", "stop"] {
            let page = LiveMacPage()
            page.destination = true
            let (live, work) = try await open(page)
            defer { live.stop() }
            page.prepareEdit = { @MainActor [weak page, weak live] in
                guard let page else { return }
                switch change {
                case "permission": page.permission = false
                case "app": page.front = .init(pid: 1011, bundle: "test.other", name: "Other")
                case "display": page.bounds.origin.x = 1
                case "focus": page.activeField = "other"
                case "draft": page.field = "user draft"
                default: live?.stop()
                }
            }
            work.liveTurn?.computer?.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
            let action: AgentFields = ["action": .string("fill_field"), "x": .int(500), "y": .int(500), "text": .string("SECRET")]
            let result = await act(page, work, action)
            XCTAssertFalse(result.actionSucceeded, change)
            XCTAssertEqual(page.events, ["focus"], change)
            XCTAssertEqual(page.field, change == "draft" ? "user draft" : "", change)
            XCTAssertTrue(page.pointers.isEmpty)
            XCTAssertTrue(page.submissions.isEmpty)
            XCTAssertFalse(result.text.contains("SECRET"))
        }
    }

    func testFillFieldIgnoresOtherEditorsAndRejectsSubmissionOrStaleInput() async throws {
        for change in ["draft", "point", "enter", "id", "moved"] {
            let page = LiveMacPage()
            page.destination = true
            if change == "draft" { page.field = "PRIVATE" }
            let (live, work) = try await open(page)
            defer { live.stop() }
            work.liveTurn?.computer?.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
            var action: AgentFields = ["action": .string("fill_field"), "x": .int(500), "y": .int(500), "text": .string("SECRET")]
            switch change {
            case "point": action["y"] = .int(200)
            case "enter": action["enter"] = .bool(true)
            case "id": action["id"] = .string("field")
            case "moved": await page.display.send(try page.display.frame(0.85))
            default: break
            }
            let result = await act(page, work, action)
            XCTAssertFalse(result.actionSucceeded, change)
            XCTAssertFalse(result.text.contains("SECRET"))
            XCTAssertFalse(result.text.contains("PRIVATE"))
            XCTAssertEqual(page.field, change == "draft" ? "PRIVATE" : "")
            XCTAssertTrue(page.events.isEmpty && page.pointers.isEmpty && page.submissions.isEmpty)
        }
    }

    func testNoFocusReturnsOnlyChoicesWithoutTypingOrReplayingTheFailedText() async throws {
        let page = LiveMacPage()
        page.destination = true
        page.activeField = ""
        page.field = "PRIVATE EXISTING VALUE"
        let (live, work) = try await open(page)
        defer { live.stop() }
        let share = try XCTUnwrap(work.liveTurn?.computer)
        share.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
        let result = await act(page, work, ["action": .string("text_pc"), "text": .string("PRIVATE PROPOSED VALUE")])
        XCTAssertFalse(result.actionSucceeded)
        XCTAssertEqual(result.workspaceSucceeded, false)
        let failure = try AgentFixture.decode(result)
        XCTAssertFalse(failure.ok)
        XCTAssertEqual(failure.data.object?["code"]?.string, "no_focus")
        XCTAssertEqual(failure.data.object?["details"]?.object?["controls"]?.array?.first?.object?["id"]?.string, "field")
        XCTAssertFalse(result.text.contains("PRIVATE"))
        XCTAssertEqual(page.reads, 1)
        XCTAssertEqual(page.field, "PRIVATE EXISTING VALUE")
        XCTAssertTrue(page.events.isEmpty)
        XCTAssertTrue(work.followsDisplay)
        XCTAssertNil(work.pointerBinding)
        let edit: AgentFields = ["id": .string("field"), "action": .string("set_text"), "text": .string("Correction")]
        let corrected = await act(page, work, edit)
        XCTAssertTrue(corrected.actionSucceeded)
        let stale = await act(page, work, edit)
        XCTAssertFalse(stale.actionSucceeded)
        XCTAssertEqual(page.events, ["set_text"])
        XCTAssertEqual(page.field, "Correction")
        XCTAssertTrue(page.submissions.isEmpty)
    }

    func testMissingFocusRechecksShareAppAndPermissionBeforeReturningControls() async throws {
        for change in ["stop", "permission", "app", "display"] {
            let page = LiveMacPage()
            page.activeField = ""
            page.destination = true
            page.holds = [1]
            let (live, work) = try await open(page)
            defer { live.stop() }
            let share = try XCTUnwrap(work.liveTurn?.computer)
            share.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
            let operation = Task {
                await self.act(page, work, ["action": .string("text_pc"), "text": .string("SECRET")])
            }
            await wait { page.reads == 1 }
            switch change {
            case "stop": live.stop()
            case "permission": page.permission = false
            case "app": page.front = MacEffectRecorder.notes
            default: page.bounds.origin.x += 30
            }
            page.holds.removeAll()
            let result = await operation.value
            XCTAssertFalse(result.actionSucceeded, change)
            XCTAssertFalse(result.text.contains("Amount"), change)
            XCTAssertNil(work.window, change)
            XCTAssertTrue(page.field.isEmpty)
        }
    }

    func testObscuredClickReturnsFreshControlsAndNeverClicksThrough() async throws {
        let page = LiveMacPage()
        page.pointerBlocked = true
        let (live, work) = try await open(page)
        defer { live.stop() }
        let share = try XCTUnwrap(work.liveTurn?.computer)
        share.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
        let args: AgentFields = ["action": .string("click"), "x": .int(500), "y": .int(250)]
        let result = await act(page, work, args)
        XCTAssertFalse(result.actionSucceeded)
        XCTAssertTrue(result.text.contains("target_unavailable"))
        XCTAssertTrue(result.text.contains("Form"))
        XCTAssertTrue(page.pointers.isEmpty)
        XCTAssertTrue(page.events.isEmpty)
        XCTAssertNil(work.pointerBinding)
    }

    func testSameBlockedPointIsSkippedUntilTheTargetChangesOrTheUserRedirects() async throws {
        for redirect in [false, true] {
            let page = LiveMacPage()
            page.pointerBlocked = true
            let (live, work) = try await open(page)
            defer { live.stop() }
            let share = try XCTUnwrap(work.liveTurn?.computer)
            let first = try XCTUnwrap(work.liveTurn?.latestFrame())
            share.present(first)
            let args: AgentFields = ["action": .string("click"), "x": .int(500), "y": .int(250)]
            let missed = await act(page, work, args)
            XCTAssertTrue(missed.text.contains("Form"))
            XCTAssertNil(share.cursor(for: first, continuation: false))
            page.pointerBlocked = false
            share.present(try page.display.frame(0.2))
            let again = await act(page, work, args)
            XCTAssertTrue(again.text.contains("route_stalled"), again.text)
            XCTAssertTrue(page.pointers.isEmpty)
            XCTAssertEqual(page.reads, 1, "No new tree scan on the same point")
            if redirect { work.followUser() }
            else { await page.display.send(try page.display.frame(0.9)) }
            share.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
            let now = await act(page, work, args)
            XCTAssertTrue(now.actionSucceeded, now.text)
            XCTAssertEqual(page.pointers.count, 1)
        }
    }

    func testMacReviewMessageNeedsANewFrameAtTheTextAfterReturnAndCannotBeReplayed() async throws {
        for state in ["typingOnly", "oldText", "missing", "changedApp", "changedDisplay", "permission", "visible"] {
            let page = LiveMacPage()
            page.destination = true
            let (live, work) = try await open(page)
            defer { live.stop() }
            let share = try XCTUnwrap(work.liveTurn?.computer)
            let app = page.front
            if state == "typingOnly" {
                page.afterInput = { [display = page.display] in await display.send(try display.frame(0.9)) }
            }
            page.submittedTextLocation = { @MainActor [weak page] value in
                guard let page else { return nil }
                XCTAssertEqual(value, "Hello")
                XCTAssertNotEqual(state, "typingOnly")
                let point = CGPoint(x: page.bounds.midX, y: page.bounds.midY)
                switch state {
                case "missing": return nil
                case "changedApp": page.front = .init(pid: 123, bundle: "fixture.other", name: "Other")
                case "changedDisplay": page.bounds.origin.x = 0
                case "permission": page.permission = false
                default: break
                }
                return point
            }
            share.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
            work.macReview = ["Confirmation": "Send"]
            let send = Task { await self.act(page, work, ["action": .string("text_pc"), "enter": .bool(true), "text": .string("Hello")]) }
            await wait { !page.submissions.isEmpty }
            if state != "typingOnly" {
                await page.display.send(try page.display.frame(state == "oldText" ? 0.2 : 0.9))
            }
            let result = await send.value
            let data = try AgentFixture.decode(result).data.object
            XCTAssertTrue(result.actionSucceeded, state)
            XCTAssertEqual(data?["deliveryVerified"]?.bool, false, state)
            XCTAssertEqual(data?["messageVisible"]?.bool == true, state == "visible", state)
            XCTAssertEqual(work.macNeedsObservation, state != "visible", state)
            XCTAssertEqual(work.pendingEffect, app, state)
            XCTAssertEqual(page.submissions, ["Hello"])
            XCTAssertEqual(page.reads, 0)
        }
    }

    func testFrameQueuedDuringTargetChecksDoesNotConfirmTheClickOrPermitARepeat() async throws {
        let page = LiveMacPage()
        let (live, work) = try await open(page)
        defer { live.stop() }
        let share = try XCTUnwrap(work.liveTurn?.computer)
        share.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
        page.beforePointer = { [display = page.display] in await display.send(try display.frame(0.9)) }
        let args: AgentFields = ["action": .string("click"), "x": .int(500), "y": .int(250)]
        let first = await act(page, work, args)
        XCTAssertTrue(first.actionSucceeded)
        share.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
        XCTAssertTrue(work.macNeedsObservation)
        let repeated = await act(page, work, args)
        XCTAssertTrue(repeated.text.contains("unconfirmed"), repeated.text)
        XCTAssertEqual(page.pointers.count, 1)
    }

    func testUnobservedClickIsNotReplayedEvenWithANewFrameAndASlightlyDifferentPoint() async throws {
        let page = LiveMacPage()
        let (live, work) = try await open(page)
        defer { live.stop() }
        let share = try XCTUnwrap(work.liveTurn?.computer)
        share.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
        var args: AgentFields = ["action": .string("click"), "x": .int(500), "y": .int(250)]
        let initial = await act(page, work, args)
        XCTAssertTrue(initial.actionSucceeded)
        share.present(try page.display.frame(0.2))
        args["x"] = .int(501)
        let duplicate = await act(page, work, args)
        XCTAssertFalse(duplicate.actionSucceeded)
        XCTAssertTrue(duplicate.text.contains("unconfirmed"), duplicate.text)
        XCTAssertTrue(work.macNeedsObservation)
        XCTAssertEqual(page.pointers.count, 1)
        XCTAssertEqual(page.reads, 0, "No alternative action after an uncertain effect")
        XCTAssertNil(work.routeRecovery.nextRoute())
    }

    func testStaticPaneBlocksDuplicateScrollButAllowsTheOtherDirection() async throws {
        let page = LiveMacPage()
        let (live, work) = try await open(page)
        defer { live.stop() }
        let share = try XCTUnwrap(work.liveTurn?.computer)
        var args: AgentFields = ["action": .string("scroll"), "x": .int(500), "y": .int(250), "dy": .int(150)]
        for distance in [150, 300, -200] {
            share.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
            args["dy"] = .int(distance)
            let result = await act(page, work, args)
            XCTAssertEqual(result.text.contains("route_stalled"), distance == 300, result.text)
        }
        XCTAssertEqual(page.pointers.map(\.delta), [-150, 200])
    }

    func testReviewDoesNotAskForAButtonThatAlreadyMovedDuringInference() async throws {
        let page = LiveMacPage()
        page.pointerReview = { _ in .init(role: "AXButton", label: "Send", draft: "Hello") }
        let (live, work) = try await open(page)
        defer { live.stop() }
        let share = try XCTUnwrap(work.liveTurn?.computer)
        share.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
        await page.display.send(try page.display.frame(0.9))
        let send = LiveMacCommand.normalize(.init(id: "send", name: "left_click",
            arguments: ["x": 500, "y": 250, "intent": "send", "question": "Send this?"]))
        work.pendingMac = page.front
        let stale = try await work.prepareMacReview(send)
        XCTAssertFalse(stale)
        XCTAssertNil(work.macReview)
        XCTAssertTrue(work.reviewedSubmissions.isEmpty)
        let result = await act(page, work, ["action": .string("click"), "x": .int(500), "y": .int(250)])
        XCTAssertFalse(result.actionSucceeded)
        XCTAssertTrue(page.pointers.isEmpty)
        share.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
        work.pendingMac = page.front
        let moved = LiveMacCommand.normalize(.init(id: "moved", name: "left_click",
            arguments: ["x": 580, "y": 250, "intent": "send", "question": "Send this?"]))
        let ready = try await work.prepareMacReview(moved)
        XCTAssertTrue(ready)
        XCTAssertEqual(work.macReview?["Draft"], "Hello")
        XCTAssertEqual(work.reviewedSubmissions.count, 1)
    }

    func testReviewMissStillReturnsControlsWithoutSendingAnyPointerEvent() async throws {
        let page = LiveMacPage()
        page.pointerReview = { _ in throw AgentMacAccess.missedTarget }
        let (live, work) = try await open(page)
        defer { live.stop() }
        let share = try XCTUnwrap(work.liveTurn?.computer)
        share.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
        work.pendingMac = page.front
        let call = NativeAgentToolCall(id: "test", name: "left_click", arguments: ["x": 500, "y": 250, "intent": "send"])
        let requiresReview = try await work.prepareMacReview(LiveMacCommand.normalize(call))
        XCTAssertFalse(requiresReview)
        let result = await act(page, work, ["action": .string("click"), "x": .int(500), "y": .int(250)])
        XCTAssertFalse(result.actionSucceeded)
        XCTAssertTrue(result.text.contains("target_unavailable"))
        XCTAssertTrue(result.text.contains("Form"))
        XCTAssertTrue(page.pointers.isEmpty)
        XCTAssertNil(work.macClickFailure)
    }

    func testUnconfirmedEditNeverFallsBackOrRepeats() async throws {
        let page = LiveMacPage()
        page.afterInput = { throw AgentMacAccess.unknown }
        let (live, work) = try await open(page)
        defer { live.stop() }
        let share = try XCTUnwrap(work.liveTurn?.computer)
        share.present(try XCTUnwrap(work.liveTurn?.latestFrame()))
        let result = await act(page, work, ["action": .string("text_pc"), "text": .string("once")])
        XCTAssertFalse(result.actionSucceeded)
        XCTAssertTrue(result.text.contains("unconfirmed"))
        XCTAssertEqual(page.field, "once")
        XCTAssertNil(work.window)
        XCTAssertEqual(page.reads, 0)
    }

    func testScreenTextRequiresTheSameFocusAndRevokesItsBindingAfterOneWrite() async throws {
        let page = LiveMacPage()
        let (live, work) = try await open(page)
        defer { live.stop() }
        let view = try XCTUnwrap(work.liveTurn?.computer)
        let frame = try XCTUnwrap(work.liveTurn?.latestFrame())
        let command: AgentFields = ["action": .string("text_pc"), "text": .string("  003 ₽  ")]
        view.present(frame)
        _ = try await work.pointerBinding?.value
        page.activeField = "note"
        let stale = await act(page, work, command)
        XCTAssertFalse(stale.actionSucceeded)
        XCTAssertTrue(page.field.isEmpty)
        view.present(frame)
        let success = await act(page, work, command)
        XCTAssertTrue(success.actionSucceeded, success.text)
        XCTAssertEqual(page.field, "  003 ₽  ")
        let repeatWrite = await act(page, work, command)
        XCTAssertFalse(repeatWrite.actionSucceeded)
        XCTAssertEqual(page.field, "  003 ₽  ")
        XCTAssertTrue(page.pointers.isEmpty)
        XCTAssertTrue(page.submissions.isEmpty)
    }

    func testCursorUsesOnlyTheLastRealClickOnThisDisplayAndDoesNotChangeTheRawFrame() async throws {
        let page = LiveMacPage()
        let (live, work) = try await open(page)
        defer { live.stop() }
        let frame = try XCTUnwrap(work.liveTurn?.latestFrame())
        let share = try XCTUnwrap(live.screen.computer)
        let jpeg = try await AgentShotOutput.jpeg(frame.source.image)
        share.present(frame)
        XCTAssertNil(share.cursor(for: frame, continuation: false))
        let sent = await act(page, work, ["action": .string("click"), "x": .int(500), "y": .int(250)])
        XCTAssertTrue(sent.actionSucceeded)
        let cursor = try XCTUnwrap(share.cursor(for: frame, continuation: false))
        XCTAssertEqual(cursor.point, CGPoint(x: -720, y: 545))
        XCTAssertEqual(cursor.center(in: CGSize(width: 160, height: 94)), CGPoint(x: 80, y: 70.5))
        let preview = try await AgentShotOutput.jpeg(cursor.marked(frame.source.image))
        XCTAssertNotEqual(jpeg, preview)
        let original = try await AgentShotOutput.jpeg(try XCTUnwrap(share.shown).source.image)
        XCTAssertEqual(jpeg, original)
        share.present(frame)
        XCTAssertTrue(work.macNeedsObservation, "A painted cursor isn't evidence of success")
        XCTAssertNil(share.cursor(for: frame, continuation: false))
        XCTAssertNotNil(share.cursor(for: frame, continuation: true))
        page.front = .init(pid: 1011, bundle: "test.other", name: "Other")
        XCTAssertNil(share.cursor(for: frame, continuation: true))
        live.stop()
        XCTAssertNil(share.cursor(for: frame, continuation: true))
    }

    func testNamedPressShowsItsActualCenterAndNeverPostsAMouseEvent() async throws {
        let page = LiveMacPage()
        let (live, work) = try await open(page)
        defer { live.stop() }
        page.activationPoint = CGPoint(x: page.bounds.midX, y: page.bounds.midY)
        let share = try XCTUnwrap(work.liveTurn?.computer)
        let frame = try XCTUnwrap(work.liveTurn?.latestFrame())
        share.present(frame)
        try await inspect(page, work)
        let result = await act(page, work, ["action": .string("press"), "id": .string("tab")])
        XCTAssertTrue(result.actionSucceeded)
        XCTAssertEqual(page.events, ["navigate"])
        XCTAssertTrue(page.pointers.isEmpty)
        XCTAssertEqual(share.cursor(for: frame, continuation: false)?.point, page.activationPoint)
    }

    func testLocalControlFeedbackAvoidsAnotherInspectionAndNeverConfirmsDelivery() async throws {
        for state in [LiveMacFeedback.checked, .unchecked, .focused, .menuOpened, .unchanged] {
            let page = LiveMacPage()
            page.feedback = { state }
            let (live, work) = try await open(page)
            defer { live.stop() }
            let share = try XCTUnwrap(live.screen.computer)
            let frame = try XCTUnwrap(work.liveTurn?.latestFrame())
            share.present(frame)
            let result = await act(page, work, ["action": .string("click"), "x": .int(500), "y": .int(250)])
            let data = try XCTUnwrap(AgentFixture.decode(result).data.object)
            XCTAssertEqual(data["controlState"]?.string, state.rawValue)
            XCTAssertEqual(data["deliveryVerified"]?.bool, false)
            XCTAssertEqual(work.macNeedsObservation, state == .unchanged)
            XCTAssertEqual(page.pointers.count, 1)
            XCTAssertEqual(page.reads, 0)
            share.present(try page.display.frame(0.8))
            XCTAssertEqual(work.macNeedsObservation, state == .unchanged)
        }
    }

    func testVisualClickCanUseTheFirstFrameOnceWithoutReadingThePage() async throws {
        let page = LiveMacPage()
        let (live, work) = try await open(page)
        defer { live.stop() }
        let frame = try XCTUnwrap(work.liveTurn?.latestFrame())
        let args: AgentFields = ["action": .string("click"), "x": .int(500), "y": .int(250)]
        let missing = await act(page, work, args)
        XCTAssertFalse(missing.actionSucceeded)
        let share = try XCTUnwrap(live.screen.computer)
        share.present(frame)
        let result = await act(page, work, args)
        XCTAssertTrue(result.actionSucceeded, result.text)
        XCTAssertTrue(work.macNeedsObservation)
        XCTAssertEqual(page.pointers.map(\.point), [CGPoint(x: -720, y: 545)])
        XCTAssertEqual(live.macStep, "Clicked · 720, 225 pt")
        XCTAssertEqual(page.reads, 0)
        XCTAssertNil(work.pointerBinding)
        let repeated = await act(page, work, args)
        XCTAssertFalse(repeated.actionSucceeded)
        XCTAssertEqual(page.pointers.count, 1)
        live.stop()
        XCTAssertNil(live.macStep)
        XCTAssertNil(share.work)
    }

    func testFirstFrameRefusesPixelChangeAppSwitchMalformedCoordinatesAndStaleAccess() async throws {
        for change in ["pixel", "app", "permission", "display", "argument", "other-action", "stop"] {
            let page = LiveMacPage()
            let (live, work) = try await open(page)
            defer { live.stop() }
            let frame = try XCTUnwrap(work.liveTurn?.latestFrame())
            let share = try XCTUnwrap(live.screen.computer)
            share.present(frame)
            var args: AgentFields = ["action": .string("click"), "x": .int(500), "y": .int(250)]
            switch change {
            case "pixel": await page.display.send(try page.display.frame(0.9))
            case "app": page.front = .init(pid: 1011, bundle: "test.other", name: "Other")
            case "permission": page.permission = false
            case "display": page.bounds.origin.x = 1
            case "argument": args["x"] = .int(1000)
            case "other-action": args["action"] = .string("press")
            default: live.stop()
            }
            let result = await act(page, work, args)
            XCTAssertFalse(result.actionSucceeded, change)
            XCTAssertTrue(page.pointers.isEmpty, change)
        }
    }

    func testClickOnSecondaryDisplayHasOneUseAndChecksPixelsAndGeometry() async throws {
        let page = LiveMacPage()
        let (live, work) = try await open(page)
        defer { live.stop() }
        let view = try await inspect(page, work)
        let click = click(view)
        let first = await act(page, work, click)
        XCTAssertTrue(first.actionSucceeded, first.text)
        XCTAssertTrue(work.macNeedsObservation)
        XCTAssertEqual(page.pointers.map(\.point), [CGPoint(x: -720, y: 545)])
        let again = await act(page, work, click)
        XCTAssertFalse(again.actionSucceeded)
        let second = try await inspect(page, work)
        XCTAssertFalse(work.macNeedsObservation)
        await page.display.send(try page.display.frame(0.75))
        let moved = await act(page, work, self.click(second))
        XCTAssertFalse(moved.actionSucceeded)
        XCTAssertTrue(moved.text.contains("window_changed"))
        let third = try await inspect(page, work)
        page.bounds.origin.x -= 2
        let stale = await act(page, work, self.click(third))
        XCTAssertFalse(stale.actionSucceeded)
        XCTAssertEqual(page.pointers.count, 1)
        XCTAssertEqual(page.legacyReads, 0)
    }

    func testClickRejectsOffDisplayAndScrollUsesTheIndicatedPointAndDirection() throws {
        let bounds = CGRect(x: -1920, y: -180, width: 1920, height: 1080)
        var args = click("view")
        let click = try LiveMacPointer(kind: .click, args: args, bounds: bounds)
        let target = LiveMacPointer.Target(number: 31, frame: CGRect(x: -1000, y: 40, width: 300, height: 200))
        let events = try click.events(in: target)
        XCTAssertEqual(events.map(\.type), [.leftMouseDown, .leftMouseUp])
        XCTAssertEqual(events.map(\.location), [CGPoint(x: 40, y: 50), CGPoint(x: 40, y: 50)])
        XCTAssertEqual(events.map { NSEvent(cgEvent: $0)?.windowNumber }, [31, 31])
        for key in ["x", "y"] {
            for bad: AppControlValue in [.int(-1), .int(1000), .string("1"), .bool(true)] {
                var copy = args
                copy[key] = bad
                XCTAssertThrowsError(try LiveMacPointer(kind: .click, args: copy, bounds: bounds))
            }
        }
        args["action"] = .string("scroll")
        for delta in [0, -901, 901] {
            args["dy"] = .int(delta)
            XCTAssertThrowsError(try LiveMacPointer(kind: .scroll, args: args, bounds: bounds))
        }
        args["dy"] = .int(450)
        XCTAssertThrowsError(try LiveMacPointer(kind: .click, args: args, bounds: bounds))
        let scroll = try LiveMacPointer(kind: .scroll, args: args, bounds: bounds)
        XCTAssertEqual(scroll.delta, -450)
        XCTAssertEqual(scroll.point, CGPoint(x: -960, y: 90))
        let wheel = try XCTUnwrap(scroll.events(in: target).first)
        XCTAssertEqual(wheel.location, CGPoint(x: 40, y: 50))
        XCTAssertEqual(NSEvent(cgEvent: wheel)?.windowNumber, 31)
        XCTAssertEqual(NSEvent(cgEvent: wheel)?.scrollingDeltaY, -450)
        XCTAssertEqual(wheel.type, .scrollWheel)
        XCTAssertEqual(wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -450)
        XCTAssertEqual(wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), 0)
        XCTAssertFalse(wheel.flags.contains(.maskCommand))
        XCTAssertEqual(wheel.getIntegerValueField(.eventSourceUserData), SpaceHoldMonitor.syntheticEventTag)
        args["dy"] = .int(-275)
        let up = try LiveMacPointer(kind: .scroll, args: args, bounds: bounds)
        let upward = try XCTUnwrap(up.events(in: target).first)
        XCTAssertEqual(upward.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 275)
        XCTAssertEqual(NSEvent(cgEvent: upward)?.scrollingDeltaY, 275)
    }

    func testScrollAtBoundaryReportsNoChangeAndCannotReuseTheView() async throws {
        let page = LiveMacPage()
        let (live, work) = try await open(page)
        defer { live.stop() }
        var args = click(try await inspect(page, work))
        args["action"] = .string("scroll")
        args["dy"] = .int(500)
        let result = await act(page, work, args)
        XCTAssertFalse(result.actionSucceeded)
        XCTAssertEqual(try AgentFixture.decode(result).data.object?["viewChanged"]?.bool, false)
        let repeated = await act(page, work, args)
        XCTAssertFalse(repeated.actionSucceeded)
        XCTAssertEqual(page.pointers.map(\.kind), [.scroll])
        XCTAssertEqual(page.pointers.first?.delta, -500)
        XCTAssertTrue(page.submissions.isEmpty)
    }

    func testChatShortcutRequiresExplicitNavigationInTheFrontChatApp() {
        let tg = AgentMacAccess.App(pid: 55, bundle: "ru.keepcoder.Telegram", name: "Telegram")
        let dc = AgentMacAccess.App(pid: 66, bundle: "com.hnc.Discord", name: "Discord")
        for words in ["Открой в Telegram чат R&D", "Можешь открыть чат RND в Телеграме?", "А открой мне в Telegram чат RND."] {
            XCTAssertTrue(LiveComputerUse.opensChat("User request:\n" + words, in: tg))
            XCTAssertFalse(LiveComputerUse.opensChat("User request:\n" + words, in: dc))
        }
        XCTAssertTrue(LiveComputerUse.opensChat("User request:\nДа, открой личный чат с ним.", in: dc))
        for words in ["Открой в Discord чат с Алексом и напиши ему, что буду через час.",
                      "Можешь открыть чат RND в Дискорде и написать привет?",
                      "Открой чат с Алексом в Discord и отправь ему сообщение «Привет»."] {
            XCTAssertTrue(LiveComputerUse.opensChat("User request:\n" + words, in: dc), words)
            XCTAssertFalse(LiveComputerUse.opensChat("User request:\n" + words, in: tg), words)
        }
        for words in ["Как открыть чат?", "Что у меня в Telegram?", "Не открывай в Telegram чат RND",
                      "Открой в Telegram чат RND и отправь файл", "Открой в Telegram чат RND.\nСтоп",
                      "Открой в Telegram чат RND и напиши привет, нет, стоп", "Открой чат с ним и напиши привет",
                      "Напиши в Telegram привет", "А что у меня в Telegram?", "Отправь в Telegram сообщение"] {
            XCTAssertFalse(LiveComputerUse.opensChat("User request:\n" + words, in: tg))
        }
    }

    func testMacReviewHandlesSpokenDecisionsWithoutExtractingCommandsFromSpeech() {
        for phrase in ["Да, подтверждаю.", "Да, я подтверждаю.", "Я подтверждаю!", "Да. Подтверждаю!", "ДА  подтверждаю", "Yes, I confirm.",
                       "Да, отправь.", "Да, давай отправляй!", "Конечно, отправляй", "Yes, send it."] {
            XCTAssertEqual(LiveReviewVoice.choice(phrase, intent: .send), true, phrase)
        }
        for phrase in ["Да, отправляй, но сначала исправь текст", "Да? Подтверждаю.", "Да, не подтверждаю",
                       "Да, «подтверждаю»", "Подтверждаю?", "А если я скажу подтверждаю?", "Да, подтверждаю, но позже.",
                       "Да, я подтверждаю?", "Я подтверждаю, если адрес верный", "Да, я не подтверждаю.",
                       "Yes, send it if it's ready", "Да, публикуй", "Да, удали", "Подтверждаю\nнет"] {
            XCTAssertNil(LiveReviewVoice.choice(phrase, intent: .send), phrase)
        }
        for phrase in ["Нет, не отправляй.", "Не надо отправлять!", "Don't send it.", "No, cancel."] {
            XCTAssertEqual(LiveReviewVoice.choice(phrase, intent: .send), false, phrase)
        }
        XCTAssertEqual(LiveReviewVoice.choice("Да, публикуй.", intent: .publish), true)
        XCTAssertNil(LiveReviewVoice.choice("Да, отправляй.", intent: .pay))
        XCTAssertNil(LiveReviewVoice.question("Уже отправил."))
        XCTAssertNil(LiveReviewVoice.question("Разрешить?\nОтправить?"))
        XCTAssertNil(LiveReviewVoice.question(String(repeating: "a", count: 140) + "?"))
    }

    func testMacReviewRecognizesLocalLabelsEvenIfModelSaysNavigation() {
        for label in ["Factory reset", "Merge pull request", "Подписать", "Отозвать доступ"] {
            let target = LiveMacIntent.Target(role: "AXButton", label: label)
            let intent: LiveMacIntent = label == "Подписать" ? .irreversible : .navigate
            XCTAssertEqual(LiveMacIntent.decision(action: "press", intent: intent, target: target), .irreversible)
        }
        XCTAssertNil(LiveMacIntent.decision(action: "enter", intent: nil, target: .init(role: "AXSearchField", label: "Search")))
        XCTAssertEqual(LiveMacIntent.decision(action: "enter", intent: .send, target: .init(role: "AXSearchField", label: "Search")), .send)
        for (phrase, intent) in [("Отправляй!", LiveMacIntent.send), ("Send it.", .send),
                                 ("Публикуй.", .publish), ("Удаляй", .delete), ("Оплачивай", .pay)] {
            XCTAssertEqual(LiveReviewVoice.choice(phrase, intent: intent), true)
            for different in LiveMacIntent.reviewed where different != intent {
                XCTAssertNil(LiveReviewVoice.choice(phrase, intent: different))
            }
            XCTAssertNil(LiveReviewVoice.choice(phrase))
        }
        for phrase in ["Да.", "Отправляй?", "Не сейчас, отправляй позже.", "Скажи отправляй", "«Отправляй»"] {
            XCTAssertNil(LiveReviewVoice.choice(phrase, intent: .send))
        }
        for name in ["Send", "Send message", "Отправить", "Отправить сообщение", "Submit", "send-button"] {
            let target = LiveMacIntent.Target(role: "AXButton", label: name)
            XCTAssertEqual(LiveMacIntent.decision(action: "click", intent: .navigate, target: target), .send)
        }
        XCTAssertEqual(LiveMacIntent.decision(action: "press", intent: nil, target: .init(role: "AXButton", label: "Опубликовать")), .publish)
        XCTAssertEqual(LiveMacIntent.decision(action: "click", intent: .publish, target: nil), .publish)
        let button = LiveMacIntent.Target(role: "AXButton", label: "", identifier: "chat.sendMessageButton")
        XCTAssertEqual(LiveMacIntent.decision(action: "click", intent: .navigate, target: button), .send)
        XCTAssertNil(LiveMacIntent.decision(action: "click", intent: .navigate, target: .init(role: "AXButton", label: "Reply")))
        XCTAssertEqual(LiveMacIntent.decision(action: "enter", intent: .navigate, target: nil), .send)
        XCTAssertNil(LiveMacIntent.decision(action: "click", intent: .navigate, target: .init(role: "AXTextArea", label: "Send a message")))
        XCTAssertNil(LiveMacIntent.decision(action: "set_text", intent: nil, target: .init(role: "AXTextField", label: "Send")))
        for phrase in ["Да", "Подтверждаю?", "Скажи подтверждаю", "Подтверждаю, но подожди", "«Подтверждаю»", "confirm it",
                       "Allow?", "Please allow", "Allow it", "Don't allow", "Deny?"] {
            XCTAssertNil(LiveReviewVoice.choice(phrase))
        }
        XCTAssertEqual(LiveReviewVoice.choice("Allow."), true)
        XCTAssertEqual(LiveReviewVoice.choice("Deny!"), false)
        XCTAssertEqual(LiveReviewVoice.choice("Подтверждаю!"), true)
        XCTAssertEqual(LiveReviewVoice.choice("Отмена."), false)
    }

    func testScrollRequestsUseTheDisplayOnlyForDirectCommands() {
        for text in ["Прокрути чат вниз", "Пролистай выше", "Скролль наверх", "Проскроль до цены", "Scroll down",
                     "Ага, так, прокрути вниз до README.", "Можешь прокрутить вверх?", "А можешь пролистать вниз?"] {
            XCTAssertTrue(LiveComputerUse.direct("User request:\n" + text), text)
        }
        for text in ["Как скроллить?", "Не прокручивай", "Там написано «пролистай ниже»", "What does scroll mean?",
                     "Так, прокрути вниз. Нет, подожди", "А можешь не прокручивать вниз?", "А если прокрутить вверх?",
                     "Ага, так, прокрути вниз и открой", "Прокрутить вниз?", "Ага, прокрути вниз\nОтмена"] {
            XCTAssertFalse(LiveComputerUse.direct("User request:\n" + text), text)
        }
    }

    func testTextIsExactScopedNotInSystemPromptAndTruncatedValuesAreRejected() async throws {
        let page = LiveMacPage()
        let (live, work) = try await open(page)
        defer { live.stop() }
        let grant = try XCTUnwrap(live.screen.computer)
        try await inspect(page, work, read: false)
        XCTAssertThrowsError(try grant.text("sum"))
        page.truncated = true
        try await inspect(page, work)
        XCTAssertThrowsError(try grant.text("sum"))
        page.truncated = false
        try await inspect(page, work)
        XCTAssertEqual(try grant.text("sum"), page.amount)
        XCTAssertFalse(work.prompt.contains(page.amount))
        XCTAssertFalse(work.prompt.contains("Due"))
        page.destination = true
        try await inspect(page, work)
        var args: AgentFields = ["id": .string("field"), "action": .string("insert"), "from_id": .string("sum")]
        args["text"] = .string("rewrite")
        let ambiguous = await act(page, work, args)
        XCTAssertFalse(ambiguous.actionSucceeded)
        XCTAssertEqual(page.field, "")
        try await inspect(page, work)
        args["text"] = nil
        let exact = await act(page, work, args)
        XCTAssertTrue(exact.actionSucceeded, exact.text)
        XCTAssertEqual(Array(page.field.utf8), Array(page.amount.utf8))
        live.toggleScreen()
        XCTAssertTrue(grant.closed)
        XCTAssertNil(grant.shown)
        XCTAssertThrowsError(try grant.text("sum"))
        XCTAssertTrue(grant.references.isEmpty)
        XCTAssertNil(live.job)
        let expired = await act(page, work, args)
        XCTAssertFalse(expired.actionSucceeded)
    }

    func testEmptyFilterResultSuggestsChangingTheQueryInsteadOfWaiting() async throws {
        let page = LiveMacPage()
        let (live, work) = try await open(page)
        defer { live.stop() }
        page.loadingReads.insert(1)
        work.pendingMac = page.front
        let answer = await work.execute(.macInspect, ["match": .string("Billing")])
        XCTAssertTrue(answer.text.contains("remove match"))
        XCTAssertFalse(answer.text.contains("still be loading"))
        XCTAssertEqual(page.reads, 1)
        XCTAssertTrue(page.events.isEmpty)
    }

    func testLoadingPageSuggestsANewInspectionAndKeepsPriorExactValue() async throws {
        let page = LiveMacPage()
        let (live, work) = try await open(page)
        defer { live.stop() }
        try await inspect(page, work)
        page.destination = true
        page.loadingReads.insert(2)
        work.pendingMac = page.front
        let loading = await work.execute(.macInspect, ["text": .bool(true)])
        XCTAssertTrue(loading.text.contains("inspect again"))
        let transfer: AgentFields = ["id": .string("field"), "action": .string("set_text"), "from_id": .string("sum")]
        let missing = await act(page, work, transfer)
        XCTAssertFalse(missing.actionSucceeded)
        XCTAssertTrue(page.events.isEmpty)
        try await inspect(page, work)
        let filled = await act(page, work, transfer)
        XCTAssertTrue(filled.actionSucceeded)
        XCTAssertEqual(page.field, page.amount)
        XCTAssertEqual(page.events, ["set_text"])
    }

    func testWebFieldUsesOneWriteAndOnlyAfterRecheckingFocusStep() async throws {
        let page = LiveMacPage()
        let (live, work) = try await open(page)
        defer { live.stop() }
        try await inspect(page, work)
        page.destination = true
        let transfer: AgentFields = ["id": .string("field"), "action": .string("set_text"), "from_id": .string("sum")]
        page.prepareEdit = { @MainActor [weak page] in page?.events.append("focus") }
        try await inspect(page, work)
        let invalid = await act(page, work, transfer.merging(["text": .string("wrong")]) { _, new in new })
        XCTAssertFalse(invalid.actionSucceeded)
        XCTAssertTrue(page.events.isEmpty)
        try await inspect(page, work)
        let applied = await act(page, work, transfer)
        XCTAssertTrue(applied.actionSucceeded, applied.text)
        XCTAssertEqual(Array(page.field.utf8), Array(page.amount.utf8))
        let reused = await act(page, work, transfer)
        XCTAssertFalse(reused.actionSucceeded)
        XCTAssertEqual(page.events, ["focus", "set_text"])
    }

    func testWebEditCannotContinueAfterStopPermissionLossOrAppSwitchDuringFocus() async throws {
        for failure in ["stop", "access", "window", "display", "unconfirmed"] {
            let page = LiveMacPage()
            page.destination = true
            let (live, work) = try await open(page)
            defer { live.stop() }
            page.prepareEdit = { @MainActor [weak page, weak live] in
                page?.events.append("focus")
                switch failure {
                case "stop": live?.stop()
                case "access": page?.permission = false
                case "window": page?.front = .init(pid: 888, bundle: "fixture.mail", name: "Mail")
                case "display": page?.bounds.origin.x = 0
                default: throw AgentMacAccess.unknown
                }
            }
            try await inspect(page, work)
            let result = await act(page, work, ["id": .string("field"), "action": .string("set_text"), "text": .string("do not enter")])
            XCTAssertFalse(result.actionSucceeded, failure)
            XCTAssertEqual(page.events, ["focus"], failure)
            XCTAssertEqual(page.field, "", failure)
        }
    }

    func testSpeechCorrectionDuringWebFocusCancelsOnlyTheProposedEdit() async throws {
        let page = LiveMacPage(), mic = LiveFixtures()
        page.destination = true
        let (live, work) = try await open(page, mic: mic)
        defer { live.stop() }
        page.holds.insert(0)
        page.prepareEdit = { @MainActor [weak page] in
            page?.events.append("focus")
            while page?.holds.contains(0) == true { try await Task.sleep(for: .milliseconds(3)) }
        }
        try await inspect(page, work)
        let attempt = Task {
            await self.act(page, work, ["id": .string("field"), "action": .string("set_text"), "text": .string("old value")])
        }
        await wait { page.events == ["focus"] }
        mic.next = "Используй второе поле"
        mic.begin()
        mic.end()
        await wait { work.liveTurn?.hasAddition == true }
        page.holds.remove(0)
        let result = await attempt.value
        XCTAssertFalse(result.actionSucceeded)
        XCTAssertTrue(result.text.contains("updated_instruction"))
        XCTAssertTrue(live.active)
        XCTAssertEqual(work.liveTurn?.takeAddition(), mic.next)
        XCTAssertEqual(page.events, ["focus"])
        XCTAssertEqual(page.field, "")
    }

    func testDropPausesMacActionsUntilItsTextIsPastedAndTheAppIsRechecked() async throws {
        let saved = AppState.shared.phase
        AppState.shared.phase = .idle
        defer { AppState.shared.phase = saved }
        for switched in [false, true] {
            let page = LiveMacPage()
            page.destination = true
            let (live, work) = try await open(page)
            defer { live.stop() }
            try await inspect(page, work)
            AppState.shared.phase = .recording
            let attempt = Task {
                await self.act(page, work, ["id": .string("field"), "action": .string("set_text"), "text": .string("700")])
            }
            for phase in [AppPhase.recording, .transcribing, .verifying, .inserting] {
                AppState.shared.phase = phase
                try await Task.sleep(for: .milliseconds(50))
                XCTAssertTrue(page.events.isEmpty, "\(phase) still owns the user's focus")
                XCTAssertEqual(work.liveTurn?.waitingForDictation, true)
            }
            if switched { page.front = .init(pid: 900, bundle: "fixture.editor", name: "Editor") }
            AppState.shared.phase = .idle
            let result = await attempt.value
            XCTAssertEqual(result.actionSucceeded, !switched, result.text)
            XCTAssertEqual(page.field, switched ? "" : "700")
            XCTAssertEqual(work.liveTurn?.waitingForDictation, false)
            XCTAssertTrue(live.active)
        }
    }

    func testSwitchWhileRecognitionIsFinishingCannotChangeTheSource() async throws {
        let page = LiveMacPage(), mic = LiveFixtures()
        let screen = page.display.screen()
        let spokenApp = page.front
        screen.foreground = { spokenApp }
        let live = mic.session(screen: screen)
        defer { live.stop() }
        live.start(usingMac: true)
        await wait { live.phase == .listening }
        try await page.open(live)
        mic.begin()
        mic.end()
        await wait { live.job != nil }
        let token = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        XCTAssertEqual(token.commandApp, spokenApp)
        page.front = .init(pid: 919, bundle: "fixture.other", name: "Other")
        var options = page.display.route
        options.liveTurn = token
        let work = try AgentFixture.begin(page.workspace(), options: options)
        work.pendingMac = page.front
        let attempt = await work.execute(.macInspect, ["text": .bool(true)])
        XCTAssertTrue(attempt.text.contains("app_changed"))
        XCTAssertEqual(page.reads, 0)
        screen.foreground = { page.front }
        mic.next = "Теперь прочитай эту страницу"
        mic.begin()
        mic.end()
        await wait { token.hasAddition }
        XCTAssertEqual(token.takeAddition(), mic.next)
        work.followUser()
        try await inspect(page, work)
        XCTAssertEqual(page.reads, 1)
    }

    func testAppSwitchAndPermissionLossDoNotRedirectASend() async throws {
        let page = LiveMacPage()
        page.destination = true
        let (live, work) = try await open(page)
        defer { live.stop() }
        let old = page.front
        page.front = .init(pid: 888, bundle: "fixture.mail", name: "Mail")
        work.pendingMac = page.front
        let switched = await work.execute(.macInspect, [:])
        XCTAssertTrue(switched.text.contains("app_changed"))
        XCTAssertEqual(page.reads, 0)
        page.front = old
        try await inspect(page, work)
        let send: AgentFields = ["id": .string("send"), "action": .string("press")]
        page.permission = false
        let blocked = await act(page, work, send)
        XCTAssertFalse(blocked.actionSucceeded)
        page.permission = true
        try await inspect(page, work)
        page.front = .init(pid: old.pid, bundle: old.bundle, name: old.name, launch: Date())
        let relaunched = await act(page, work, send)
        XCTAssertFalse(relaunched.actionSucceeded)
        XCTAssertTrue(page.submissions.isEmpty)
    }

    func testSpeechWhileSendIsPendingDoesNotApproveAnOldTarget() async throws {
        let page = LiveMacPage(), mic = LiveFixtures()
        page.destination = true
        let (live, work) = try await open(page, mic: mic)
        defer { live.stop() }
        try await inspect(page, work)
        mic.next = "Используй соседнюю вкладку"
        mic.begin()
        await wait { live.workingWhileListening }
        let task = Task { await self.act(page, work, ["id": .string("send"), "action": .string("press")]) }
        await wait { work.window == nil }
        XCTAssertTrue(page.events.isEmpty)
        mic.end()
        let result = await task.value
        XCTAssertFalse(result.actionSucceeded)
        XCTAssertTrue(result.text.contains("updated_instruction"))
        XCTAssertTrue(page.submissions.isEmpty)
        XCTAssertEqual(work.liveTurn?.takeAddition(), mic.next)
    }

    func testEmergencyStopWhileClickIsPendingRevokesItAndErasesTheDisplay() async throws {
        let page = LiveMacPage(), mic = LiveFixtures()
        let (live, work) = try await open(page, mic: mic)
        defer { live.stop() }
        let args = click(try await inspect(page, work))
        let grant = try XCTUnwrap(live.screen.computer)
        mic.next = "Стоп"
        mic.begin()
        await wait { live.workingWhileListening }
        let task = Task { await self.act(page, work, args) }
        await wait { work.window == nil }
        mic.end()
        let result = await task.value
        XCTAssertFalse(result.actionSucceeded)
        XCTAssertTrue(page.pointers.isEmpty)
        XCTAssertTrue(grant.closed)
        XCTAssertNil(live.screen.computer)
        XCTAssertNil(mic.output)
        XCTAssertEqual(live.phase, .off)
    }
}
