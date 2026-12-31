import CoreGraphics
import Foundation
import XCTest
@testable import Sidekey

@MainActor
final class AutoPasteEngineTests: XCTestCase {
    private static let targetA = AutoPasteEngine.RememberedTarget(pid: 100, name: "TextEdit")
    private static let targetB = AutoPasteEngine.RememberedTarget(pid: 200, name: "FloatingPanel")
    private static let cmd: CGKeyCode = 0x37  // kVK_Command
    private static let v: CGKeyCode = 0x09    // kVK_ANSI_V

    // MARK: - First Drop to Edit

    @MainActor
    private final class Draft {
        var focus: Bool? = true
        var window = 1
        var element = 1
        var content = ""
        var caret: Int? = 0
        var hasRole = true
        var hasCount = true
        var probes = 0
        var reads = 0
        var checks = 0

        func field(missingCount: Bool = false) -> DropEditTarget.Field {
            .init(selection: { self.caret.map { NSRange(location: $0, length: 0) } },
                  count: { !missingCount && self.hasCount ? self.content.utf16.count : nil },
                  text: { range in
                      self.reads += 1
                      return (self.content as NSString).substring(with: range)
                  }, select: { _ in XCTFail("Preflight must never select"); return false },
                  bounds: { _ in nil }, focused: { self.focus == true }, readFocus: { self.focus })
        }

        var anchor: DropEditPreflight.Anchor {
            let originalWindow = window
            let originalElement = element
            return .init(focused: {
                self.checks += 1
                return self.focus == true && self.window == originalWindow && self.element == originalElement
            }, empty: { self.hasCount && self.content.isEmpty && (self.caret ?? 0) == 0 }, editor: {
                self.probes += 1
                return self.hasRole ? self.field() : nil
            })
        }

        func capture(_ recipient: AutoPasteEngine.RememberedTarget,
                     missingCount: Bool = false, missingFocus: Bool = false) -> DropEditPreflight {
            let attempt = DropEditPreflight(recipient: recipient, text: "test 💬", continuation: nil, trace: .init())
            if hasRole {
                var initial = field(missingCount: missingCount)
                if missingFocus { initial.readFocus = { nil } }
                initial.anchor = anchor
                attempt.capture(initial)
            } else {
                attempt.prepare(anchor)
                attempt.capture(nil)
            }
            return attempt
        }
    }

    func testEditRecoversAtSettleOnceAndChecksTheActualPaste() async throws {
        for miss in ["none", "role", "selection", "count", "focus"] {
            let env = makeRestoreEnv()
            env.published = true
            let engine = env.makeEngine()
            let draft = Draft()
            draft.hasRole = miss != "role"
            if miss == "selection" { draft.caret = nil }
            let attempt = draft.capture(Self.targetA, missingCount: miss == "count", missingFocus: miss == "focus")
            XCTAssertEqual(attempt.target == nil, miss != "none", miss)
            XCTAssertEqual(attempt.needsRecheck, miss != "none", miss)
            env.onAsyncSleep = { draft.hasRole = true; draft.caret = 0 }
            let result = await engine.pasteWithOutcome("test 💬", to: Self.targetA) { target in
                XCTAssertTrue(env.postedEvents.isEmpty)
                XCTAssertEqual(env.asyncSleepCalls, [40])
                attempt.beforePaste(to: target)
            }
            env.onAsyncSleep = nil
            XCTAssertTrue(result.pasted, miss)
            XCTAssertEqual(env.postedEvents.map(\.keyCode), [Self.cmd, Self.v, Self.v, Self.cmd])
            XCTAssertEqual(env.vDownAtMs, 52)
            XCTAssertEqual(draft.reads, 0)
            attempt.beforePaste(to: Self.targetA)
            XCTAssertEqual(draft.probes, miss == "none" ? 0 : 1)
            if miss == "none" { XCTAssertEqual(draft.checks, 0) }
            let target = try XCTUnwrap(attempt.target)
            XCTAssertFalse(target.matches())
            draft.content = "lost 💬"
            draft.caret = draft.content.utf16.count
            XCTAssertEqual(target.check(), .content)
            draft.content = try XCTUnwrap(env.pastedText)
            let session = DropEditSession(enabled: { true })
            defer { session.reset() }
            session.offer(target) {
                .init(route: DirectLLMRoute(endpoint: .openAI(apiKey: "test"), model: "test"))
            }
            for _ in 0..<100 where !session.offersEdit { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(session.offersEdit, miss)
            session.begin(recipient: Self.targetA, at: .now)
            let claimed = await session.claim()
            XCTAssertEqual(claimed?.target.text, draft.content)
            draft.focus = false
            XCTAssertFalse(target.matches())
            await engine.waitForPendingRestore()
        }
    }

    func testEditNeverRebindsOrRetriesAnUnprovedEmptyField() {
        let unbound = DropEditPreflight(recipient: Self.targetA, text: "test", continuation: nil, trace: .init())
        unbound.capture(nil)
        unbound.beforePaste(to: Self.targetA)
        XCTAssertNil(unbound.target)
        let unfocused = Draft()
        unfocused.focus = false
        let rejected = unfocused.capture(Self.targetA)
        unfocused.focus = true
        rejected.beforePaste(to: Self.targetA)
        XCTAssertNil(rejected.target)
        XCTAssertEqual(unfocused.checks, 0)
        for change in ["otherApp", "otherField", "otherWindow", "lostFocus", "typed", "moved",
                       "missing", "unknownCount", "stillMissingRole", "initialText", "initialUnknown"] {
            let draft = Draft()
            draft.hasRole = false
            if change == "initialText" { draft.content = "x" }
            if change == "initialUnknown" { draft.hasCount = false }
            let attempt = draft.capture(Self.targetA)
            draft.hasRole = true
            switch change {
            case "otherField": draft.element += 1
            case "otherWindow": draft.window += 1
            case "lostFocus": draft.focus = false
            case "typed": draft.content = "x"
            case "moved": draft.caret = 1
            case "missing": draft.caret = nil
            case "unknownCount": draft.hasCount = false
            case "stillMissingRole": draft.hasRole = false
            case "initialText": draft.content = ""
            case "initialUnknown": draft.hasCount = true
            default: break
            }
            attempt.beforePaste(to: change == "otherApp" ? Self.targetB : Self.targetA)
            XCTAssertNil(attempt.target, change)
            XCTAssertFalse(attempt.needsRecheck, change)
            XCTAssertEqual(draft.reads, 0)
        }
    }

    func testEditPreflightIsSkippedOnRefusalRestorationFlushOrCancellation() async {
        for event in ["writeFailed", "reactivated", "flushed", "cancelled", "edit"] {
            let env = makeRestoreEnv()
            let engine = env.makeEngine()
            if event == "writeFailed" { env.pasteboardWriteSucceeds = false }
            if event == "reactivated" { env.frontmost = Self.targetB; env.frontmostAfterActivate = Self.targetA }
            if event == "flushed" { env.onAsyncSleep = { [weak engine] in engine?.flushPendingRestore() } }
            if event == "cancelled" { env.onAsyncSleep = { withUnsafeCurrentTask { $0?.cancel() } } }
            let selection = AutoPasteEngine.EditSelection(prepare: { false }, isCurrent: { false })
            let task = Task { @MainActor in
                await engine.pasteWithOutcome("sample", to: Self.targetA, editSelection: event == "edit" ? selection : nil) { _ in
                    XCTFail("Unexpected preflight: \(event)")
                }
            }
            let outcome = await task.value
            env.onAsyncSleep = nil
            XCTAssertEqual(outcome.pasted, event == "reactivated", event)
            if event == "cancelled" { XCTAssertTrue(env.postedEvents.isEmpty) }
            await engine.waitForPendingRestore()
        }
    }

    func testEditPreflightCancellationStopsOnlyUntilVDown() async {
        for eventsBeforeCancellation in 0...2 {
            let env = makeRestoreEnv()
            let engine = env.makeEngine()
            env.onSleep = { [unowned env] _ in
                if env.postedEvents.count == eventsBeforeCancellation {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
            let outcome = await Task { @MainActor in
                await engine.pasteWithOutcome("sample", to: Self.targetA) { _ in
                    if eventsBeforeCancellation == 0 { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }.value
            XCTAssertEqual(outcome.pasted, eventsBeforeCancellation == 2)
            XCTAssertNil(outcome.refusal)
            let sequences = [[], [Self.cmd, Self.cmd], [Self.cmd, Self.v, Self.v, Self.cmd]]
            XCTAssertEqual(env.postedEvents.map(\.keyCode), sequences[eventsBeforeCancellation])
            await engine.waitForPendingRestore()
            XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
        }
    }

    func testEditPreflightCannotBypassPostingChecks() async {
        for focusChange in [true, false] {
            let env = makeRestoreEnv()
            let engine = env.makeEngine()
            let result = await engine.pasteWithOutcome("sample", to: Self.targetA) { _ in
                if focusChange { env.frontmost = Self.targetB } else { env.userCopies("new") }
            }
            XCTAssertFalse(result.pasted)
            XCTAssertEqual(result.refusal, focusChange ? .targetNotInFront : .clipboardChanged)
            XCTAssertTrue(env.postedEvents.isEmpty)
        }
    }

    // MARK: - Happy path

    func testPasteHappyPathReturnsTrueAndPostsCmdVSequence() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[]],
            permission: true
        )
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()

        let result = await engine.paste("hello")

        XCTAssertTrue(result)
        XCTAssertEqual(env.pastedText, "hello")
        XCTAssertEqual(env.postedEvents.count, 4)
        XCTAssertEqual(env.postedEvents[0].keyCode, Self.cmd)
        XCTAssertTrue(env.postedEvents[0].down)
        XCTAssertTrue(env.postedEvents[0].flags.isEmpty)
        XCTAssertEqual(env.postedEvents[1].keyCode, Self.v)
        XCTAssertTrue(env.postedEvents[1].down)
        XCTAssertTrue(env.postedEvents[1].flags.contains(.maskCommand))
        XCTAssertEqual(env.postedEvents[2].keyCode, Self.v)
        XCTAssertFalse(env.postedEvents[2].down)
        XCTAssertTrue(env.postedEvents[2].flags.contains(.maskCommand))
        XCTAssertEqual(env.postedEvents[3].keyCode, Self.cmd)
        XCTAssertFalse(env.postedEvents[3].down)
        XCTAssertTrue(env.postedEvents[3].flags.isEmpty)
    }

    func testPasteHappyPathEmitsExpectedLogLineSequence() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[]],
            permission: true
        )
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()

        _ = await engine.paste("hi")

        XCTAssertTrue(env.logs.contains(where: { $0.message.hasPrefix("autopaste_target_remembered name=TextEdit pid=100") }))
        XCTAssertTrue(env.logs.contains(where: { $0.message.hasPrefix("autopaste_clipboard_updated") && $0.message.contains("chars=2") }))
        XCTAssertTrue(env.logs.contains(where: { $0.message.hasPrefix("autopaste_modifiers_released wait_ms=") }))
        XCTAssertTrue(env.logs.contains(where: { $0.message.hasPrefix("autopaste_focus_restored from=TextEdit to=TextEdit") }))
        XCTAssertTrue(env.logs.contains(where: { $0.message == "autopaste_posted_cmdv settle_ms=80" }))
    }

    // MARK: - History multi-paste series (one target for the whole series)

    private static let mixedSeries: [HistoryPasteGroup] = [
        .text("first"),
        .attachments([.file(URL(fileURLWithPath: "/tmp/second.pdf"))]),
        .text("third"),
    ]

    func testHistorySeriesPastesEveryGroupIntoTheTarget() async throws {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        let target = try XCTUnwrap(engine.currentTarget())
        var writes: [HistoryPasteGroup] = []
        let paster = HistoryMultiPaster(
            targetIsCurrent: { engine.isSeriesTargetCurrent(target, requireFrontmost: !$0) },
            write: { writes.append($0); return .written(.init(changeCount: writes.count, readsBefore: nil)) },
            paste: { first, expected in
                env.changeCount = expected
                return await engine.pasteAlreadyOnPasteboard(into: target, restoringFocus: first,
                                                            expectedChangeCount: expected)
            },
            awaitConsumed: { _ in },
            changeCount: { writes.count },
            restore: {}
        )

        let posted = await paster.run(Self.mixedSeries)

        XCTAssertEqual(posted, 3)
        XCTAssertEqual(writes, Self.mixedSeries)
        XCTAssertEqual(env.postedEvents.count, 12, "Three Cmd+V sequences")
        XCTAssertTrue(env.postedEvents.allSatisfy { $0.pid == Self.targetA.pid },
                      "Every series key event is addressed to the target, never the global HID stream")
    }

    /// Universal Clipboard (or the user) replaces the pasteboard while the
    /// series waits for the focus to settle: no V-down may reach the target,
    /// which would otherwise paste content that is not the series', and the
    /// series stops without giving the clipboard "back" over the new copy.
    func testHistorySeriesSendsNoVDownWhenThePasteboardChangedBeforeIt() async throws {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        let target = try XCTUnwrap(engine.currentTarget())
        var copied = false
        env.onAsyncSleep = { [unowned env] in
            if !copied { copied = true; env.changeCount += 1 }   // a copy lands
        }
        var restored = false
        let paster = HistoryMultiPaster(
            targetIsCurrent: { engine.isSeriesTargetCurrent(target, requireFrontmost: !$0) },
            write: { [unowned env] _ in
                env.changeCount += 1
                return .written(.init(changeCount: env.changeCount, readsBefore: nil))
            },
            paste: { first, expected in
                await engine.pasteAlreadyOnPasteboard(into: target, restoringFocus: first, expectedChangeCount: expected)
            },
            awaitConsumed: { _ in },
            changeCount: { [unowned env] in env.changeCount },
            restore: { restored = true }
        )

        let posted = await paster.run(Self.mixedSeries)

        XCTAssertEqual(posted, 0)
        XCTAssertFalse(env.postedEvents.contains { $0.keyCode == Self.v && $0.down },
                       "No V-down once the pasteboard no longer holds the series' write")
        XCTAssertFalse(restored, "The new copy is not overwritten")
        XCTAssertTrue(env.logs.contains { $0.message.hasPrefix("autopaste_series_stopped reason=pasteboard_replaced") })
    }

    /// Index in `postedEvents` of the second group's Command-down.
    private static let secondGroupCommandDown = 4

    func testHistorySeriesNeverRoutesVDownToAnAppThatTookFocusInsideCmdV() async throws {
        // Focus moves to B in the 12 ms between the second group's
        // Command-down and V-down. Nothing may reach B, the target gets its
        // Command released, and the third group is never written.
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        let target = try XCTUnwrap(engine.currentTarget())
        env.onAsyncSleep = { [unowned env] in
            if env.asyncSleepCalls.last == UInt64(AutoPasteEngine.keyEventGapUs / 1000),
               env.postedEvents.count == Self.secondGroupCommandDown + 1 {
                env.frontmost = Self.targetB
            }
        }
        var writes: [HistoryPasteGroup] = []
        let paster = HistoryMultiPaster(
            targetIsCurrent: { engine.isSeriesTargetCurrent(target, requireFrontmost: !$0) },
            write: { writes.append($0); return .written(.init(changeCount: writes.count, readsBefore: nil)) },
            paste: { first, expected in
                env.changeCount = expected
                return await engine.pasteAlreadyOnPasteboard(into: target, restoringFocus: first,
                                                            expectedChangeCount: expected)
            },
            awaitConsumed: { _ in },
            changeCount: { writes.count },
            restore: {}
        )

        let posted = await paster.run(Self.mixedSeries)

        XCTAssertEqual(posted, 1, "The interrupted group does not count as sent")
        XCTAssertEqual(writes, Array(Self.mixedSeries.prefix(2)), "The third group is never written")
        XCTAssertTrue(env.postedEvents.allSatisfy { $0.pid == Self.targetA.pid }, "Nothing reaches B")
        XCTAssertEqual(Array(env.postedEvents.dropFirst(Self.secondGroupCommandDown)), [
            .init(keyCode: Self.cmd, down: true, flags: [], pid: Self.targetA.pid),
            .init(keyCode: Self.cmd, down: false, flags: [], pid: Self.targetA.pid),
        ], "Command is released in the target; no V-down")
        XCTAssertFalse(env.activatedPids.contains(Self.targetA.pid),
                       "A later paste never takes focus back")
    }

    func testHistorySeriesStopsWhenTheTargetQuitsInsideCmdV() async throws {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        let target = try XCTUnwrap(engine.currentTarget())
        env.onAsyncSleep = { [unowned env] in
            if env.asyncSleepCalls.last == UInt64(AutoPasteEngine.keyEventGapUs / 1000),
               env.postedEvents.count == Self.secondGroupCommandDown + 1 {
                env.terminatedPids.insert(Self.targetA.pid)
                env.frontmost = Self.targetB
            }
        }
        var writes: [HistoryPasteGroup] = []
        let paster = HistoryMultiPaster(
            targetIsCurrent: { engine.isSeriesTargetCurrent(target, requireFrontmost: !$0) },
            write: { writes.append($0); return .written(.init(changeCount: writes.count, readsBefore: nil)) },
            paste: { first, expected in
                env.changeCount = expected
                return await engine.pasteAlreadyOnPasteboard(into: target, restoringFocus: first,
                                                            expectedChangeCount: expected)
            },
            awaitConsumed: { _ in },
            changeCount: { writes.count },
            restore: {}
        )

        let posted = await paster.run(Self.mixedSeries)

        XCTAssertEqual(posted, 1)
        XCTAssertEqual(writes, Array(Self.mixedSeries.prefix(2)))
        XCTAssertTrue(env.postedEvents.allSatisfy { $0.pid == Self.targetA.pid }, "Nothing reaches B")
        XCTAssertFalse(env.postedEvents.dropFirst(Self.secondGroupCommandDown)
            .contains { $0.keyCode == Self.v && $0.down }, "No V-down after the target quit")
    }

    func testHistorySeriesStopsWhenTheUserMovesFocusBetweenPastes() async throws {
        // Focus alone moves to B in the pause between groups: the series
        // does not activate A again and writes nothing more.
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        let target = try XCTUnwrap(engine.currentTarget())
        var writes: [HistoryPasteGroup] = []
        let paster = HistoryMultiPaster(
            targetIsCurrent: { engine.isSeriesTargetCurrent(target, requireFrontmost: !$0) },
            write: { writes.append($0); return .written(.init(changeCount: writes.count, readsBefore: nil)) },
            paste: { first, expected in
                env.changeCount = expected
                return await engine.pasteAlreadyOnPasteboard(into: target, restoringFocus: first,
                                                            expectedChangeCount: expected)
            },
            awaitConsumed: { _ in env.frontmost = Self.targetB },
            changeCount: { writes.count },
            restore: {}
        )

        let posted = await paster.run(Self.mixedSeries)

        XCTAssertEqual(posted, 1)
        XCTAssertEqual(writes, [.text("first")])
        XCTAssertEqual(env.postedEvents.count, 4)
        XCTAssertTrue(env.activatedPids.isEmpty)
    }

    func testSingleRowHistoryPasteUsesOnlyTheBoundTarget() async {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()

        let posted = await engine.pasteAlreadyOnPasteboard(into: Self.targetA, restoringFocus: true, expectedChangeCount: env.changeCount)

        XCTAssertTrue(posted)
        XCTAssertEqual(env.postedEvents.count, 4)
        XCTAssertTrue(env.postedEvents.allSatisfy { $0.pid == Self.targetA.pid })
        XCTAssertTrue(env.sleepCalls.isEmpty)
        XCTAssertEqual(env.asyncSleepCalls, [80, 80, 12, 12, 12])
    }

    func testSingleHistoryPasteDuringHoldAndAtDeliveryRaces() async throws {
        for mode in ["ok", "held", "clipboard", "otherApp", "otherField", "otherPanel", "quit", "cancel"] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let suppression = ClipboardSuppression()
            let store = try SQLiteHistoryStore(path: ":memory:")
            let assets = FileManager.default.temporaryDirectory
            let watcher = ClipboardWatcher(store: store, assetsDirectory: assets, suppression: suppression, pasteboard: board)
            for i in 0..<50 { _ = try store.insertClipboardTextEntry(createdAt: Date(), text: "entry \(i)") }
            let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [mode == "held" ? .maskAlternate : []],
                              permission: true)
            let engine = env.makeEngine(pasteboard: board)
            engine.rememberTargetBeforeRecording()
            var sameField = true
            var target = Self.targetA
            target.returnedField = .init { sameField }
            env.onAsyncSleep = { [unowned env, weak engine] in
                guard env.postedEvents.count == 1 else { return }
                switch mode {
                case "clipboard":
                    board.clearContents()
                    board.setString("newer", forType: .string)
                case "otherApp": env.frontmost = Self.targetB
                case "otherField": sameField = false
                case "otherPanel": env.receivesKeys = { _ in false }
                case "quit": env.terminatedPids.insert(Self.targetA.pid)
                case "cancel": engine?.flushPendingRestore()
                default: break
                }
            }
            let card = HistoryStripCard.clipboard(.init(id: 43, createdAt: Date(), payload: .text("entry 42")))
            await HistoryMultiPaster.paste(
                [card], into: target, using: engine, pasteboard: board, assetsDirectory: assets,
                suppression: suppression, heldDropModifiers: mode == "held" ? .maskAlternate : []
            ) { XCTFail("Unexpected snapshot for a single selection") }
            let posted = env.postedEvents
            XCTAssertEqual(posted.filter { $0.keyCode == Self.v && $0.down }.count,
                           mode == "ok" || mode == "held" ? 1 : 0, mode)
            XCTAssertTrue(posted.allSatisfy { $0.pid == target.pid }, mode)
            XCTAssertEqual(posted.last, .init(keyCode: Self.cmd, down: false, flags: [], pid: target.pid), mode)
            XCTAssertEqual(board.string(forType: .string), mode == "clipboard" ? "newer" : "entry 42")
            watcher.handleChange(snapshot: ClipboardWatcher.readSnapshot(from: board), changeCount: board.changeCount)
            await watcher.waitForPendingWrites()
            let entries = try store.latestClipboardEntries(limit: 50)
            XCTAssertEqual(entries.filter { $0.payload == .text("entry 42") }.count, 1)
            XCTAssertEqual(entries.last?.payload, .text(mode == "clipboard" ? "entry 1" : "entry 0"))
            XCTAssertTrue(env.sleepCalls.isEmpty)
        }
    }

    func testHistoryRechecksTheBoardAfterTheFinalKeyboardCheck() async {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        env.receivesKeys = { [unowned env] _ in
            if env.postedEvents.count == 1 { env.userCopies("newer") }
            return true
        }
        let posted = await engine.pasteAlreadyOnPasteboard(
            into: Self.targetA, restoringFocus: true, expectedChangeCount: env.changeCount
        )
        XCTAssertFalse(posted)
        XCTAssertEqual(env.postedEvents.map(\.keyCode), [Self.cmd, Self.cmd])
        XCTAssertEqual(env.postedEvents.map(\.down), [true, false])
    }

    func testHistoryStopsAllFurtherWritesAfterFlush() async {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        var entered = false
        await engine.withHistoryPasteTurn(into: Self.targetA) { canWrite in
            entered = true
            XCTAssertTrue(canWrite())
            engine.flushPendingRestore()
            XCTAssertFalse(canWrite())
        }
        XCTAssertTrue(entered)
    }

    func testHistoryDoesNotPasteStaleContentWhenAnImageHasNoData() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("prior", forType: .string)
        let count = board.changeCount
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine(pasteboard: board)
        engine.rememberTargetBeforeRecording()
        let suppression = ClipboardSuppression()
        let image = ClipboardImagePayload(uuid: UUID(), fileExtension: "png", thumbnailData: Data())
        let card = HistoryStripCard.clipboard(.init(id: 1, createdAt: Date(), payload: .image(image)))
        await HistoryMultiPaster.paste(
            [card], into: Self.targetA, using: engine, pasteboard: board,
            assetsDirectory: FileManager.default.temporaryDirectory, suppression: suppression, heldDropModifiers: []
        ) { XCTFail("Unexpected snapshot") }
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertEqual(board.changeCount, count)
        XCTAssertEqual(board.string(forType: .string), "prior")
        XCTAssertLessThan(suppression.skipThroughChangeCount, count)
    }

    func testHistoryWaitsForPriorDropAndPreservesCopyMadeWhileWaiting() async {
        for replace in [false, true] {
            let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
            let engine = env.makeEngine()
            engine.rememberDropTarget()
            let pasted = await engine.paste("voice")
            XCTAssertTrue(pasted)
            env.onAsyncSleep = { [unowned env] in
                if replace && env.changeCount == 1 { env.userCopies("newer") }
            }
            var writes = 0
            await engine.withHistoryPasteTurn(into: Self.targetA) { canWrite in
                XCTAssertTrue(canWrite())
                XCTAssertFalse(engine.hasPendingRestore)
                XCTAssertEqual(env.restoreCalls.count, 1)
                writes += 1
            }
            XCTAssertEqual(writes, replace ? 0 : 1)
        }
    }

    func testHistorySeriesStopsWhenANewCaptureReplacesTheTargetDuringTheGap() async throws {
        // Between pastes the user starts Drop or reopens History in another
        // app: the engine's remembered target becomes B. The next Cmd+V must
        // not go to B.
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        let target = try XCTUnwrap(engine.currentTarget())
        var writes: [HistoryPasteGroup] = []
        let paster = HistoryMultiPaster(
            targetIsCurrent: { engine.isSeriesTargetCurrent(target, requireFrontmost: !$0) },
            write: { writes.append($0); return .written(.init(changeCount: writes.count, readsBefore: nil)) },
            paste: { first, expected in
                env.changeCount = expected
                return await engine.pasteAlreadyOnPasteboard(into: target, restoringFocus: first,
                                                            expectedChangeCount: expected)
            },
            awaitConsumed: { _ in
                env.frontmost = Self.targetB
                engine.rememberTargetBeforeRecording()
            },
            changeCount: { writes.count },
            restore: {}
        )

        let posted = await paster.run(Self.mixedSeries)

        XCTAssertEqual(posted, 1)
        XCTAssertEqual(writes, [.text("first")], "Nothing else is written once the target changed")
        XCTAssertEqual(env.postedEvents.count, 4, "Only the first Cmd+V, into A")
        XCTAssertFalse(env.activatedPids.contains(Self.targetB.pid))
    }

    func testHistorySeriesStopsWhenTheTargetAppQuitsDuringTheGap() async throws {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        let target = try XCTUnwrap(engine.currentTarget())
        var writes: [HistoryPasteGroup] = []
        let paster = HistoryMultiPaster(
            targetIsCurrent: { engine.isSeriesTargetCurrent(target, requireFrontmost: !$0) },
            write: { writes.append($0); return .written(.init(changeCount: writes.count, readsBefore: nil)) },
            paste: { first, expected in
                env.changeCount = expected
                return await engine.pasteAlreadyOnPasteboard(into: target, restoringFocus: first,
                                                            expectedChangeCount: expected)
            },
            awaitConsumed: { _ in
                env.terminatedPids.insert(Self.targetA.pid)
                env.frontmost = Self.targetB   // macOS hands focus to another app
            },
            changeCount: { writes.count },
            restore: {}
        )

        let posted = await paster.run(Self.mixedSeries)

        XCTAssertEqual(posted, 1)
        XCTAssertEqual(writes, [.text("first")])
        XCTAssertEqual(env.postedEvents.count, 4, "No Cmd+V into the app that took focus")
    }

    func testSeriesPasteRefusesATargetReplacedAfterTheSeriesCheck() async throws {
        // The engine checks again itself: even if the caller's check passed,
        // a replaced target gets no key events.
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        let target = try XCTUnwrap(engine.currentTarget())
        env.frontmost = Self.targetB
        engine.rememberTargetBeforeRecording()

        let posted = await engine.pasteAlreadyOnPasteboard(into: target, restoringFocus: true, expectedChangeCount: env.changeCount)

        XCTAssertFalse(posted)
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertTrue(env.logs.contains { $0.message == "autopaste_series_stopped reason=target_changed" })
    }

    func testSeriesPasteRefusesWhenFocusCannotReturnToTheTarget() async throws {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        let target = try XCTUnwrap(engine.currentTarget())
        env.frontmost = Self.targetB   // activation will not bring A back

        let posted = await engine.pasteAlreadyOnPasteboard(into: target, restoringFocus: true, expectedChangeCount: env.changeCount)

        XCTAssertFalse(posted)
        XCTAssertEqual(env.activatedPids, [Self.targetA.pid])
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertTrue(env.logs.contains { $0.message == "autopaste_series_stopped reason=focus_not_restored" })
    }

    // MARK: - Empty / pasteboard

    func testPasteEmptyStringReturnsFalseAndDoesNothing() async {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()

        let result = await engine.paste("")

        XCTAssertFalse(result)
        XCTAssertNil(env.pastedText)
        XCTAssertTrue(env.postedEvents.isEmpty)
    }

    func testPasteReturnsFalseWhenPasteboardWriteFailsAndDoesNotPost() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[]],
            permission: true,
            pasteboardWriteSucceeds: false
        )
        let engine = env.makeEngine()

        let result = await engine.paste("hello")

        XCTAssertFalse(result)
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertTrue(env.logs.contains(where: { $0.level == .error && $0.message == "autopaste_failed step=pasteboard reason=write_returned_nil" }))
    }

    // MARK: - Permission (advisory)

    /// On macOS Tahoe adhoc-signed builds, `CGPreflightPostEventAccess`
    /// returns `false` even when the post works in practice (Accessibility
    /// is the actual gate; no separate Post Event pane exists in System
    /// Settings). The engine must log the preflight result for diagnosis
    /// but proceed through modifier-wait → focus-restore → post anyway.
    func testPasteProceedsWhenPermissionPreflightFalseWithAdvisoryLog() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[]],
            permission: false
        )
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()

        let result = await engine.paste("hello")

        XCTAssertTrue(result, "preflight false is advisory; pipeline should complete")
        XCTAssertEqual(env.pastedText, "hello")
        XCTAssertEqual(env.postedEvents.count, 4, "Cmd+V sequence still posted")
        XCTAssertTrue(env.logs.contains(where: {
            $0.level == .info && $0.message == "autopaste_post_event_preflight_false advisory=true"
        }))
        XCTAssertFalse(env.logs.contains(where: {
            $0.message == "autopaste_failed step=permission reason=post_event_denied"
        }), "old hard-guard log line must not appear")
    }

    // MARK: - Modifier wait

    func testPasteTimesOutWhenModifiersNeverRelease() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[.maskCommand]],  // stuck — always returns Command
            permission: true
        )
        let engine = env.makeEngine()

        let result = await engine.paste("hello")

        XCTAssertFalse(result)
        XCTAssertEqual(env.pastedText, "hello")
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertTrue(env.logs.contains(where: { $0.level == .error && $0.message == "autopaste_failed step=modifiers reason=timeout" }))
    }

    func testPasteSucceedsAfterModifiersClearOnSecondPoll() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[.maskAlternate], []],
            permission: true
        )
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()

        let result = await engine.paste("hi")

        XCTAssertTrue(result)
        XCTAssertEqual(env.postedEvents.count, 4)
        // The first flagsState read sees Option held; we should have slept
        // once with the modifierPollInterval before re-polling.
        XCTAssertEqual(env.asyncSleepCalls.first, AutoPasteEngine.modifierPollIntervalMs)
    }

    // MARK: - Focus restore

    func testDropAlreadyFrontmostSkipsOnlyTheFocusDelay() async {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberDropTarget()

        let result = await engine.paste("hello")

        XCTAssertTrue(result)
        XCTAssertTrue(env.activatedPids.isEmpty)
        XCTAssertEqual(env.sleepCalls, Array(repeating: AutoPasteEngine.keyEventGapUs, count: 3))
        XCTAssertEqual(env.asyncSleepCalls.first, UInt64(AutoPasteEngine.postWriteSettleMs))
        XCTAssertEqual(env.vDownAtMs, UInt64(AutoPasteEngine.postWriteSettleMs + AutoPasteEngine.keyEventGapUs / 1000))
    }

    func testDropEditKeepsBothDelaysEvenWhenAlreadyFrontmost() async {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        let edit = AutoPasteEngine.EditSelection(prepare: { true }, isCurrent: { true })

        let outcome = await engine.pasteWithOutcome("edit", to: Self.targetA, editSelection: edit)

        XCTAssertTrue(outcome.pasted)
        XCTAssertEqual(env.asyncSleepCalls.prefix(2), [UInt64(AutoPasteEngine.postFocusSettleMs),
                                                       UInt64(AutoPasteEngine.postWriteSettleMs)])
        XCTAssertEqual(env.postedEvents.count, 4)
        XCTAssertTrue(env.postedEvents.allSatisfy { $0.pid == Self.targetA.pid })
    }

    func testDropKeepsFocusDelayIfTheSecondForegroundSampleChanged() async {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberDropTarget()
        env.onLog = { [unowned env] message in
            if message.hasPrefix("autopaste_focus_restored") { env.frontmost = Self.targetB }
        }

        let result = await engine.paste("hello")

        XCTAssertFalse(result)
        XCTAssertEqual(env.asyncSleepCalls.first, UInt64(AutoPasteEngine.postFocusSettleMs))
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertEqual(engine.lastPasteRefusal, .targetNotInFront)
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
    }

    func testPasteSkipsFocusRestoreWhenTargetTerminated() async {
        let env = TestEnv(
            frontmost: Self.targetB,
            modifierFlagsSequence: [[]],
            permission: true,
            terminatedPids: [Self.targetA.pid]
        )
        let engine = env.makeEngine()
        // remember target A explicitly, then simulate that A died: frontmost
        // already moved to B (capture B), engine's remembered is still A.
        env.frontmost = Self.targetA
        engine.rememberTargetBeforeRecording()
        env.frontmost = Self.targetB

        let result = await engine.paste("hi")

        XCTAssertTrue(result)
        XCTAssertTrue(env.activatedPids.isEmpty, "must not try to activate a terminated app")
        XCTAssertEqual(env.asyncSleepCalls.first, UInt64(AutoPasteEngine.postFocusSettleMs))
        XCTAssertTrue(env.logs.contains(where: { $0.message.hasPrefix("autopaste_focus_restored from=FloatingPanel to=(terminated)") }))
    }

    func testPasteSkipsFocusRestoreWhenNoRememberedTarget() async {
        let env = TestEnv(
            frontmost: Self.targetB,
            modifierFlagsSequence: [[]],
            permission: true
        )
        let engine = env.makeEngine()

        let result = await engine.paste("hi")

        XCTAssertTrue(result)
        XCTAssertTrue(env.activatedPids.isEmpty)
        XCTAssertTrue(env.logs.contains(where: { $0.message.hasPrefix("autopaste_focus_restored from=FloatingPanel to=(no_target)") }))
        XCTAssertEqual(env.asyncSleepCalls.first, UInt64(AutoPasteEngine.postFocusSettleMs))
    }

    func testPasteActivatesRememberedTargetWhenFocusHasDrifted() async {
        let env = TestEnv(
            frontmost: Self.targetA,  // remembered later
            modifierFlagsSequence: [[]],
            permission: true
        )
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        // Now simulate that focus has drifted to the floating panel.
        env.frontmost = Self.targetB
        // After activate(targetA.pid), the test environment will return
        // targetA on the next frontmost poll.
        env.frontmostAfterActivate = Self.targetA

        let result = await engine.paste("hi")

        XCTAssertTrue(result)
        XCTAssertEqual(env.activatedPids, [Self.targetA.pid])
        XCTAssertTrue(env.logs.contains(where: { $0.message == "autopaste_focus_restored from=FloatingPanel to=TextEdit" }))
        XCTAssertEqual(env.asyncSleepCalls.first, UInt64(AutoPasteEngine.postFocusSettleMs))
    }

    // MARK: - remember()

    func testRememberCapturesFrontmostInfo() {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()

        engine.rememberTargetBeforeRecording()

        XCTAssertEqual(engine.currentTarget(), Self.targetA)
        XCTAssertTrue(env.logs.contains(where: { $0.message == "autopaste_target_remembered name=TextEdit pid=100" }))
    }

    func testRememberHandlesNoFrontmost() {
        let env = TestEnv(frontmost: nil, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()

        engine.rememberTargetBeforeRecording()

        XCTAssertNil(engine.currentTarget())
        XCTAssertTrue(env.logs.contains(where: { $0.message == "autopaste_target_remembered name=(none) pid=0" }))
    }

    // MARK: - Pasteboard preserve/restore (History Strip feature)

    /// Drop must NOT pollute the user's clipboard history. The happy
    /// path: snapshot current pasteboard → write dictation → synth Cmd+V
    /// → restore snapshot once the paste has settled. After the pending
    /// restore, the system pasteboard should match what was there when
    /// the user pressed the hotkey, not the dictated text.
    func testPasteSnapshotsBeforeWriteAndRestoresAfterSuccess() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[]],
            permission: true
        )
        env.initialPasteboardItems = [["public.utf8-plain-text": Data("original".utf8)]]
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()

        let result = await engine.paste("dictated")

        XCTAssertTrue(result)
        XCTAssertTrue(env.restoreCalls.isEmpty, "the restore waits for the target, after paste returns")
        XCTAssertTrue(engine.hasPendingRestore)
        await engine.waitForPendingRestore()
        XCTAssertFalse(engine.hasPendingRestore)
        XCTAssertEqual(env.snapshotCalls, 1, "snapshot must be captured before any write")
        XCTAssertEqual(env.restoreCalls.count, 1, "snapshot must be restored after settle")
        XCTAssertEqual(
            env.restoreCalls.first?.items.first?["public.utf8-plain-text"],
            Data("original".utf8)
        )
        XCTAssertEqual(env.snapshotsTaken.first?.items.first?["public.utf8-plain-text"], Data("original".utf8))
    }

    /// On modifier-wait timeout the engine returns false. The snapshot
    /// should still be restored because we already wrote the dictation
    /// into the pasteboard (step 1) — leaving it there would leak the
    /// dictation into the user's clipboard.
    func testPasteRestoresSnapshotEvenWhenModifierWaitTimesOut() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[.maskCommand]],
            permission: true
        )
        env.initialPasteboardItems = [["public.utf8-plain-text": Data("kept".utf8)]]
        let engine = env.makeEngine()

        let result = await engine.paste("dictated")

        XCTAssertFalse(result)
        XCTAssertEqual(env.snapshotCalls, 1)
        XCTAssertEqual(env.restoreCalls.count, 1, "snapshot must be restored even on failure")
    }

    /// When the pasteboard write itself fails (step 1), we have nothing
    /// to restore — the snapshot is still captured for parity but the
    /// engine returns false without restoring (no write occurred).
    func testPasteSkipsRestoreWhenWriteFailedBeforeMutation() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[]],
            permission: true,
            pasteboardWriteSucceeds: false
        )
        env.initialPasteboardItems = [["public.utf8-plain-text": Data("kept".utf8)]]
        let engine = env.makeEngine()

        let result = await engine.paste("dictated")

        XCTAssertFalse(result)
        XCTAssertEqual(env.snapshotCalls, 1)
        XCTAssertEqual(
            env.restoreCalls.count,
            0,
            "no write happened, so nothing to restore"
        )
    }

    /// Empty dictation: the engine returns false before snapshotting,
    /// since there is no write to compensate for.
    func testPasteEmptyStringDoesNotSnapshot() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[]],
            permission: true
        )
        let engine = env.makeEngine()

        let result = await engine.paste("")

        XCTAssertFalse(result)
        XCTAssertEqual(env.snapshotCalls, 0)
        XCTAssertEqual(env.restoreCalls.count, 0)
    }

    /// The engine sets a suppression flag on its `ClipboardSuppression`
    /// coordinator before any pasteboard mutation, and clears it after
    /// the restore completes. `ClipboardWatcher` reads this flag to skip
    /// capture during the drop window.
    func testPasteSetsAndClearsClipboardSuppressionAcrossDropWindow() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[]],
            permission: true
        )
        env.initialPasteboardItems = [["public.utf8-plain-text": Data("o".utf8)]]
        let engine = env.makeEngine()

        let result = await engine.paste("hi")
        await engine.waitForPendingRestore()

        XCTAssertTrue(result)
        XCTAssertEqual(env.suppressionCalls.first, true, "suppression must be set before write")
        XCTAssertEqual(env.suppressionCalls.last, false, "suppression must be cleared after restore")
    }

    /// Race protection: when the entire drop happens between two
    /// `ClipboardWatcher` polls (the watcher polls every 500 ms; a fast
    /// drop completes in <100 ms), the watcher never observes the flag
    /// set — by the time its next poll fires, the flag is already
    /// cleared but changeCount has bumped twice (write + restore).
    /// The engine must therefore raise the `skipThrough` threshold to
    /// the pasteboard's post-restore changeCount BEFORE clearing the
    /// flag, so the watcher's next poll skips on the threshold check
    /// even though the flag is off.
    func testPasteRaisesSuppressionThresholdAfterRestoreBeforeClearingFlag() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[]],
            permission: true
        )
        env.initialPasteboardItems = [["public.utf8-plain-text": Data("o".utf8)]]
        // The simulated pasteboard bumps changeCount to 1 for the
        // dictation write and to 2 for the restore.
        let engine = env.makeEngine()

        let result = await engine.paste("hi")
        await engine.waitForPendingRestore()

        XCTAssertTrue(result)
        // Order matters: suppressThrough(2) must land BEFORE
        // setSuppressed(false). Otherwise the next poll sees the flag
        // cleared but the threshold still unset → records the restored
        // pasteboard as a clipboard artefact.
        XCTAssertEqual(
            env.suppressionThresholdCalls,
            [1, 2],
            "threshold covers the dictation write, then the restore"
        )
        XCTAssertEqual(env.suppressionEventOrder.prefix(3), [.flag(true), .threshold(1), .flag(false)],
                       "the write is covered by the threshold before the flag drops")
        guard let thresholdIdx = env.suppressionEventOrder.firstIndex(of: .threshold(2)),
              let clearIdx = env.suppressionEventOrder.lastIndex(of: .flag(false))
        else {
            XCTFail("Expected both threshold and clear events to be recorded")
            return
        }
        XCTAssertLessThan(
            thresholdIdx,
            clearIdx,
            "suppressThrough must precede setSuppressed(false) — else race window remains open"
        )
    }

    // MARK: - Restore after the target reads (Chromium/Electron race)

    private func makeRestoreEnv(initial: [[String: Data]] = [["public.utf8-plain-text": Data("original".utf8)]]) -> TestEnv {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        env.initialPasteboardItems = initial
        return env
    }

    private func restoredLine(_ env: TestEnv) -> String? {
        env.logs.first(where: { $0.message.hasPrefix("autopaste_pasteboard_restored") })?.message
    }

    func testPublishedPlainTextSaves40msWithoutChangingKeysOrRestoration() async {
        var times: [UInt64] = []
        for published in [false, true] {
            let env = makeRestoreEnv()
            env.published = published
            env.readerDelaysMs = [400]
            let engine = env.makeEngine()
            engine.rememberTargetBeforeRecording()
            let pasted = await engine.paste("dictated", formatting: .commonMark)
            await engine.waitForPendingRestore()
            XCTAssertTrue(pasted)
            XCTAssertEqual(env.asyncSleepCalls.first, published ? 40 : 80)
            XCTAssertEqual(env.postedEvents.map(\.keyCode), [Self.cmd, Self.v, Self.v, Self.cmd])
            XCTAssertEqual(env.sleepCalls.suffix(3), [12_000, 12_000, 12_000])
            XCTAssertEqual(env.readerSaw, ["dictated"])
            XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
            times.append(env.vDownAtMs ?? 0)
        }
        XCTAssertEqual(Int(times[0]) - Int(times[1]), 40)
    }

    func testPublishedTextRetainsFullWaitForUncertainTargetsModifiersEditAndRichPaste() async {
        for scenario in ["missing", "activated", "quit", "modifiers", "edit", "rich"] {
            let flags: [CGEventFlags] = scenario == "modifiers" ? [.maskAlternate, []] : [[]]
            let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: flags, permission: true)
            env.published = true
            let engine = env.makeEngine()
            if scenario != "missing" { engine.rememberTargetBeforeRecording() }
            if scenario == "activated" {
                env.frontmost = Self.targetB
                env.frontmostAfterActivate = Self.targetA
            }
            if scenario == "quit" { env.terminatedPids = [Self.targetA.pid] }
            let edit = AutoPasteEngine.EditSelection(prepare: { true }, isCurrent: { true })
            _ = await engine.pasteWithOutcome("dictated", formatting: scenario == "rich" ? .slack : .plain,
                                              to: engine.currentTarget(), editSelection: scenario == "edit" ? edit : nil)
            await engine.waitForPendingRestore()
            XCTAssertEqual(env.asyncSleepCalls.first(where: { $0 != AutoPasteEngine.modifierPollIntervalMs }), 80, scenario)
        }
    }

    func testShortWaitStillProtectsFocusAndNewCopiesThroughVDown() async {
        for changeFocus in [true, false] {
            for duringKeys in [true, false] {
                let env = makeRestoreEnv()
                env.published = true
                let engine = env.makeEngine()
                engine.rememberTargetBeforeRecording()
                let change = { [unowned env] in
                    if changeFocus { env.frontmost = Self.targetB } else { env.userCopies("new copy") }
                }
                if duringKeys {
                    env.onSleep = { if $0 == 12_000 { change() } }
                } else {
                    env.onAsyncSleep = change
                }
                let pasted = await engine.paste("dictated")
                XCTAssertFalse(pasted)
                XCTAssertEqual(env.asyncSleepCalls.first, 40)
                XCTAssertEqual(env.postedEvents.map(\.keyCode), duringKeys ? [Self.cmd, Self.cmd] : [])
                XCTAssertEqual(env.pasteboardItems, changeFocus ? env.initialPasteboardItems :
                    [["public.utf8-plain-text": Data("new copy".utf8)]])
            }
        }
    }

    private func waitMs(in line: String?) -> UInt64? {
        guard let line, let range = line.range(of: "wait_ms=") else { return nil }
        return UInt64(line[range.upperBound...].prefix(while: { $0.isNumber }))
    }

    /// The 2026-11-27 bug: a busy Electron renderer read the pasteboard
    /// later than the old fixed 120 ms restore and pasted the previous
    /// clipboard. The dictation must stay until the reader takes it.
    func testSlowReaderAfter120msStillReadsTheDictation() async {
        let env = makeRestoreEnv()
        env.readerDelaysMs = [400]
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()

        let result = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertTrue(result)
        XCTAssertEqual(env.readerSaw, ["dictated"])
        XCTAssertEqual(env.restoreCalls.count, 1)
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
        let line = restoredLine(env)
        XCTAssertTrue(line?.contains("after=read") ?? false, line ?? "no restore line")
        XCTAssertTrue(line?.contains("reads=1") ?? false)
        XCTAssertGreaterThanOrEqual((env.restoreTimesMs.first ?? 0) - (env.readTimesMs.first ?? .max),
                                    AutoPasteEngine.RestoreTiming.standard.afterReadMs)
    }

    func testFastReaderGetsTheClipboardBackSoonAfterItsRead() async {
        let env = makeRestoreEnv()
        env.readerDelaysMs = [20]
        let engine = env.makeEngine()

        _ = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertEqual(env.readerSaw, ["dictated"])
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
        XCTAssertLessThan(waitMs(in: restoredLine(env)) ?? .max, 300)
    }

    /// Readers that take several types read them in a burst; the restore
    /// waits for the quiet time after the last one.
    func testReaderTakingSeveralTypesKeepsTheDictationUntilItsLastRead() async {
        let env = makeRestoreEnv()
        env.readerDelaysMs = [300, 420]
        let engine = env.makeEngine()

        _ = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertEqual(env.readerSaw, ["dictated", "dictated"])
        XCTAssertTrue(restoredLine(env)?.contains("reads=2") ?? false)
        XCTAssertGreaterThanOrEqual((env.restoreTimesMs.first ?? 0) - (env.readTimesMs.last ?? .max),
                                    AutoPasteEngine.RestoreTiming.standard.afterReadMs,
                                    "the restore waits for quiet after the LAST read")
    }

    /// No reader at all (the target ignored Cmd+V): the clipboard still
    /// comes back, after the fallback timeout.
    func testNoReaderRestoresAfterTheFallbackTimeout() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()

        let result = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertTrue(result)
        XCTAssertEqual(env.restoreCalls.count, 1)
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
        let line = restoredLine(env)
        XCTAssertTrue(line?.contains("after=timeout") ?? false, line ?? "no restore line")
        let fallback = AutoPasteEngine.RestoreTiming.standard.fallbackMs
        XCTAssertGreaterThanOrEqual(waitMs(in: line) ?? 0, fallback)
        XCTAssertLessThan(waitMs(in: line) ?? .max, fallback + 100)
    }

    /// A clipboard manager that reads before Cmd+V is not the target: its
    /// read must not shorten the wait (the target would then be served the
    /// cached dictation without a signal, so only the fallback is safe).
    func testReadBeforeCmdVIsNotTakenForTheTarget() async {
        let env = makeRestoreEnv()
        var earlyReads = 0
        env.onAsyncSleep = { [unowned env] in
            if env.postedEvents.isEmpty, earlyReads == 0 {
                earlyReads += 1
                env.readMonitor.noteRead()
            }
        }
        let engine = env.makeEngine()

        _ = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertEqual(earlyReads, 1)
        XCTAssertTrue(restoredLine(env)?.contains("after=timeout") ?? false, restoredLine(env) ?? "no restore line")
    }

    /// The user copies something while the paste waits for its restore:
    /// the copy stays on the clipboard and reaches clipboard history.
    func testUserCopyWhileTheRestoreWaitsIsNotClobbered() async {
        let env = makeRestoreEnv()
        var flagWhenCopied: Bool?
        var copiedChangeCount: Int?
        env.onAsyncSleep = { [unowned env] in
            guard copiedChangeCount == nil, let vDown = env.vDownAtMs, env.nowForTest >= vDown + 50 else { return }
            env.userCopies("mine")
            copiedChangeCount = env.changeCount
            flagWhenCopied = env.suppressionCalls.last
        }
        let engine = env.makeEngine()

        _ = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertTrue(env.restoreCalls.isEmpty)
        XCTAssertEqual(env.pasteboardItems, [["public.utf8-plain-text": Data("mine".utf8)]])
        XCTAssertEqual(flagWhenCopied, false, "the watcher must not be suppressed while the user copies")
        XCTAssertLessThan(env.suppressionThresholdCalls.max() ?? -1, copiedChangeCount ?? 0,
                          "the threshold must not cover the user's copy")
        XCTAssertTrue(env.logs.contains(where: { $0.message.hasPrefix("autopaste_pasteboard_restore_skipped reason=replaced") }))
    }

    /// Two takes back to back: the second starts while the first waits for
    /// its restore. It must not snapshot the first dictation as "the
    /// user's clipboard"; the original comes back once, at the end.
    func testSecondTakeBeforeTheRestoreKeepsTheUsersClipboard() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()

        _ = await engine.paste("one")
        XCTAssertTrue(engine.hasPendingRestore)
        _ = await engine.paste("two")
        await engine.waitForPendingRestore()

        XCTAssertEqual(env.snapshotCalls, 1, "the second take inherits the pending snapshot")
        XCTAssertEqual(env.restoreCalls.count, 1)
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
        XCTAssertTrue(env.logs.contains(where: { $0.message.hasSuffix("inherited=true") }))
    }

    func testSecondTakeAfterAUserCopySnapshotsTheNewClipboard() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()

        _ = await engine.paste("one")
        env.userCopies("mine")
        _ = await engine.paste("two")
        await engine.waitForPendingRestore()

        XCTAssertEqual(env.logs.filter { $0.message.hasSuffix("inherited=false") }.count, 2,
                       "the second take snapshots the user's copy, not the first dictation")
        XCTAssertEqual(env.pasteboardItems, [["public.utf8-plain-text": Data("mine".utf8)]])
    }

    /// The second take inherits the snapshot but its own write fails: the
    /// pasteboard still holds the first dictation, so restore right away.
    func testSecondTakeWhoseWriteFailsStillGivesTheClipboardBack() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()

        _ = await engine.paste("one")
        env.pasteboardWriteSucceeds = false
        let second = await engine.paste("two")
        await engine.waitForPendingRestore()

        XCTAssertFalse(second)
        XCTAssertEqual(env.restoreCalls.count, 1)
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
        XCTAssertFalse(engine.hasPendingRestore)
    }

    /// Image-only previous clipboard (the reported case held png/tiff):
    /// the reader gets the text, and the image comes back intact.
    func testImageOnlyPreviousClipboardComesBackAfterTheRead() async {
        let image: [[String: Data]] = [["public.png": Data([0x89, 0x50]), "public.tiff": Data([0x4D, 0x4D])]]
        let env = makeRestoreEnv(initial: image)
        env.readerDelaysMs = [250]
        let engine = env.makeEngine()

        _ = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertEqual(env.readerSaw, ["dictated"])
        XCTAssertEqual(env.pasteboardItems, image)
    }

    func testQuitWhileTheRestoreWaitsGivesTheClipboardBackImmediately() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()

        _ = await engine.paste("dictated")
        engine.flushPendingRestore()
        await engine.waitForPendingRestore()

        XCTAssertEqual(env.restoreCalls.count, 1)
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
        XCTAssertTrue(restoredLine(env)?.contains("after=flush") ?? false)
    }

    // MARK: - Clipboard ownership (queue ticket 687 review)

    /// A copy that lands between Drop's write and its ownership check is
    /// not Drop's generation: not pasted, not overwritten, and not hidden
    /// from clipboard history by the threshold.
    func testQueue687FreshCopyAfterWriteDoesNotBecomeDropsOwnedGeneration() async {
        let env = makeRestoreEnv()
        env.onLog = { [unowned env] message in
            guard message.hasPrefix("autopaste_clipboard_updated") else { return }
            env.userCopies("fresh copy")
        }
        let engine = env.makeEngine()

        let result = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertFalse(result)
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertEqual(env.pasteboardItems, [["public.utf8-plain-text": Data("fresh copy".utf8)]])
        XCTAssertTrue(env.restoreCalls.isEmpty)
        XCTAssertLessThan(env.suppressionThresholdCalls.max() ?? -1, 2)
        XCTAssertFalse(engine.hasPendingRestore)
    }

    func testQueue687ClipboardReplacementBeforeCmdVAbortsWithoutPosting() async {
        let env = makeRestoreEnv()
        env.onAsyncSleep = { [unowned env] in
            guard env.asyncSleepCalls.count == 1 else { return }
            env.userCopies("newer copy")
        }
        let engine = env.makeEngine()

        let result = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertFalse(result)
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertEqual(env.pasteboardItems, [["public.utf8-plain-text": Data("newer copy".utf8)]])
        XCTAssertTrue(env.restoreCalls.isEmpty)
    }

    func testQueue687ModifierTimeoutDoesNotOverwriteANewerClipboardOwner() async {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[.maskCommand]], permission: true)
        env.initialPasteboardItems = [["public.utf8-plain-text": Data("original".utf8)]]
        env.onAsyncSleep = { [unowned env] in
            guard env.asyncSleepCalls.count == 1 else { return }
            env.userCopies("newer copy")
        }
        let engine = env.makeEngine()

        let result = await engine.paste("dictated")

        XCTAssertFalse(result)
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertEqual(env.pasteboardItems, [["public.utf8-plain-text": Data("newer copy".utf8)]])
        XCTAssertTrue(env.restoreCalls.isEmpty)
    }

    /// Quit while the paste waits before Cmd+V: the clipboard comes back at
    /// once and the paste stops without a key event.
    func testQueue687QuitAtThePrePasteAwaitRestoresImmediatelyAndStopsPosting() async {
        let image: [[String: Data]] = [["public.png": Data([0x89, 0x50]), "public.utf8-plain-text": Data("caption".utf8)]]
        let env = makeRestoreEnv(initial: image)
        let engine = env.makeEngine()
        var clipboardAtQuit: [[String: Data]]?
        env.onAsyncSleep = { [unowned env, weak engine] in
            guard env.asyncSleepCalls.count == 1 else { return }
            engine?.flushPendingRestore()
            clipboardAtQuit = env.pasteboardItems
        }

        let result = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertEqual(clipboardAtQuit, image)
        XCTAssertFalse(result)
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertEqual(env.restoreCalls.count, 1)
    }

    func testQuitBeforeCmdVLeavesANewerClipboardOwnerAlone() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()
        env.onAsyncSleep = { [unowned env, weak engine] in
            guard env.asyncSleepCalls.count == 1 else { return }
            env.userCopies("newer copy")
            engine?.flushPendingRestore()
        }

        let result = await engine.paste("dictated")

        XCTAssertFalse(result)
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertTrue(env.restoreCalls.isEmpty)
        XCTAssertEqual(env.pasteboardItems, [["public.utf8-plain-text": Data("newer copy".utf8)]])
    }

    func testQuitAfterCmdVLeavesANewerClipboardOwnerAlone() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()

        _ = await engine.paste("dictated")
        env.userCopies("newer copy")
        engine.flushPendingRestore()
        await engine.waitForPendingRestore()

        XCTAssertTrue(env.restoreCalls.isEmpty)
        XCTAssertEqual(env.pasteboardItems, [["public.utf8-plain-text": Data("newer copy".utf8)]])
        XCTAssertFalse(engine.hasPendingRestore)
    }

    /// A second Drop must not replace the first dictation before the first
    /// target read it; each target reads its own take, and the user's
    /// clipboard comes back once at the end.
    func testQueue687ASecondDropDoesNotReplaceWhatTheFirstRendererReads() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()

        let first = await engine.paste("take one")
        env.readerDelaysMs = [400]
        env.advanceFixtureClock(by: 300)
        let second = await engine.paste("take two")
        env.readerDelaysMs = [50]                        // the second target reads its take
        await engine.waitForPendingRestore()

        XCTAssertTrue(first)
        XCTAssertTrue(second)
        XCTAssertEqual(env.readerSaw, ["take one", "take two"])
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
        XCTAssertEqual(env.restoreCalls.count, 1)
        XCTAssertTrue(env.logs.contains(where: { $0.message.hasPrefix("autopaste_pasteboard_handed_over after=read") }))
    }

    /// Two pastes started together run one after the other.
    func testConcurrentDropPastesRunOneAtATime() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()

        async let one = engine.paste("take one")
        async let two = engine.paste("take two")
        let results = await [one, two]
        await engine.waitForPendingRestore()

        XCTAssertEqual(results, [true, true])
        XCTAssertEqual(env.postedEvents.count, 8)
        XCTAssertEqual(env.snapshotCalls, 1, "the later paste inherits the first snapshot")
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
    }

    func testQueue687AStillRunningTargetLosingFocusInTheSettleDoesNotRedirectDrop() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        env.onAsyncSleep = { [unowned env] in
            guard env.asyncSleepCalls.count == 1 else { return }
            env.frontmost = Self.targetB
        }

        let result = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertFalse(result)
        XCTAssertTrue(env.postedEvents.isEmpty, "Cmd+V must not reach the app that took focus")
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems, "the clipboard comes back at once")
    }

    /// Selection capture snapshots the pending dictation, copies the
    /// selection and writes the dictation back: Drop recognises its
    /// dictation and still gives the user's clipboard back.
    func testQueue687SelectionFallbackDoesNotStrandPromisedDictationOnClipboard() async {
        await assertSelectionRoundTripKeepsTheUsersClipboard(copies: true)
    }

    func testSelectionFallbackWithoutASelectionDoesNotStrandPromisedDictation() async {
        await assertSelectionRoundTripKeepsTheUsersClipboard(copies: false)
    }

    private func assertSelectionRoundTripKeepsTheUsersClipboard(copies: Bool) async {
        let board = NSPasteboard(name: .init("Queue687-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(Data([0x89, 0x50, 0x4E, 0x47]), forType: .png)
        let original = Pasteboard.snapshot(of: board)
        let reads = PasteboardReadMonitor()
        let engine = makeNamedBoardEngine(board, reads: reads)
        let result = await engine.paste("dictated")
        XCTAssertTrue(result)

        let selection = SelectionFallback.Env(
            frontmostPID: { Self.targetA.pid }, canCopy: { _ in true },
            pasteboardSnapshot: { Pasteboard.snapshot(of: board) },
            canReadPasteboard: { Pasteboard.localItems(of: board) != nil },
            pasteboardRestore: { Pasteboard.restore($0, into: board) },
            setSuppressed: { _ in }, scheduleUnsuppress: { _, work in work() },
            postCmdC: {
                guard copies else { return }
                board.clearContents()
                board.setString("selected text", forType: .string)
            },
            sleepAfterPost: {}, readPasteboardString: { board.string(forType: .string) },
            currentChangeCount: { board.changeCount }, suppressThrough: { _ in },
            dispatcher: { work in work() }
        )
        var captured: String?
        SelectionFallback.captureAsync(targetPID: Self.targetA.pid, env: selection) { captured = $0 }
        XCTAssertEqual(reads.readCount, 0, "selection capture's own snapshot is not the target's read")
        await engine.waitForPendingRestore()

        XCTAssertEqual(captured, copies ? "selected text" : nil)
        XCTAssertEqual(Pasteboard.snapshot(of: board), original)
        XCTAssertNil(board.string(forType: .string))
    }

    func testQueue687FailedScreenshotTextCopyDoesNotStrandPromisedDictation() async throws {
        let board = NSPasteboard(name: .init("Queue687-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(Data([0x89, 0x50, 0x4E, 0x47]), forType: .png)
        let original = Pasteboard.snapshot(of: board)
        let engine = makeNamedBoardEngine(board, reads: PasteboardReadMonitor(), realTime: true)
        let result = await engine.paste("dictated")
        XCTAssertTrue(result)

        let copy = await ScreenshotTextCopy.perform(source: try Self.blankImage(), size: CGSize(width: 40, height: 20),
            annotations: [], crop: CGRect(x: 0, y: 0, width: 40, height: 20), pasteboard: board,
            recognize: { _ in "recognized text" }, write: { _, _ in false }, isCurrent: { true })
        await engine.waitForPendingRestore()

        XCTAssertEqual(copy, .failed)
        XCTAssertEqual(Pasteboard.snapshot(of: board), original)
        XCTAssertNil(board.string(forType: .string))
    }

    /// A successful explicit Shot text copy is the user's new clipboard:
    /// Drop must not restore over it.
    func testSuccessfulScreenshotTextCopyDuringTheWaitIsKept() async throws {
        let board = NSPasteboard(name: .init("Queue687-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(Data([0x89, 0x50, 0x4E, 0x47]), forType: .png)
        let engine = makeNamedBoardEngine(board, reads: PasteboardReadMonitor(), realTime: true)
        _ = await engine.paste("dictated")

        let copy = await ScreenshotTextCopy.perform(source: try Self.blankImage(), size: CGSize(width: 40, height: 20),
            annotations: [], crop: CGRect(x: 0, y: 0, width: 40, height: 20), pasteboard: board,
            recognize: { _ in "recognized text" }, isCurrent: { true })
        await engine.waitForPendingRestore()

        XCTAssertEqual(copy, .copied)
        XCTAssertEqual(board.string(forType: .string), "recognized text")
    }

    private func makeNamedBoardEngine(_ board: NSPasteboard, reads: PasteboardReadMonitor, realTime: Bool = false) -> AutoPasteEngine {
        AutoPasteEngine(
            flagsState: { [] }, frontmostAppInfo: { Self.targetA }, activate: { _ in true },
            isTerminated: { _ in false }, permissionGranted: { _ in true },
            pasteboardWrite: { AutoPasteEngine.writePromisedText($0, to: board, reads: reads) },
            postEvent: { _, _, _ in }, sleepUs: { _ in },
            asyncSleepMs: realTime ? { try? await Task.sleep(nanoseconds: $0 * 1_000_000) } : { _ in await Task.yield() },
            nowMs: realTime ? { DispatchTime.now().uptimeNanoseconds / 1_000_000 } : { 0 },
            logEmit: { _, _ in },
            pasteboardSnapshot: { Pasteboard.snapshot(of: board) },
            pasteboardRestore: { Pasteboard.restore($0, into: board) },
            currentChangeCount: { board.changeCount }, readMonitor: reads,
            restoreTiming: realTime ? .init(pollMs: 10, afterReadMs: 50, fallbackMs: 300) : .standard
        )
    }

    private static func blankImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    func testWhytapsOwnSnapshotOfThePendingDictationIsNotARead() throws {
        let pb = NSPasteboard(name: .init("WhytapPromiseOwnRead-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let reads = PasteboardReadMonitor()
        XCTAssertNotNil(AutoPasteEngine.writePromisedText("dictated", to: pb, reads: reads))

        let snapshot = try XCTUnwrap(Pasteboard.snapshot(of: pb))

        XCTAssertEqual(snapshot.items.first?["public.utf8-plain-text"], Data("dictated".utf8))
        XCTAssertNotNil(snapshot.items.first?[PromisedPasteboardPayload.transientMarker.rawValue])
        XCTAssertEqual(reads.readCount, 0)
    }

    // MARK: - Real pasteboard (named, never the user's clipboard)

    func testPromisedTextCountsTheFirstReadOfEachType() {
        let pb = NSPasteboard(name: .init("WhytapPromise-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let reads = PasteboardReadMonitor()

        XCTAssertNotNil(AutoPasteEngine.writePromisedText("dictated", to: pb, reads: reads))
        XCTAssertEqual(reads.readCount, 0, "publishing is not a read")
        XCTAssertTrue(pb.types?.contains(PromisedPasteboardPayload.transientMarker) ?? false)

        XCTAssertEqual(pb.string(forType: .string), "dictated")
        XCTAssertEqual(pb.string(forType: .string), "dictated")
        XCTAssertEqual(reads.readCount, 1, "later reads are served from the pasteboard's cache")
    }

    /// Whytap's own clipboard history must skip the dictation by its
    /// transient marker without reading it (a read would look like the
    /// target's).
    func testClipboardWatcherSkipsTheDictationWithoutReadingIt() {
        let pb = NSPasteboard(name: .init("WhytapPromiseWatcher-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let reads = PasteboardReadMonitor()
        XCTAssertNotNil(AutoPasteEngine.writePromisedText("dictated", to: pb, reads: reads))

        let snapshot = ClipboardWatcher.readSnapshot(from: pb)

        XCTAssertEqual(snapshot.exclusionMarkers, [.transient])
        XCTAssertNil(snapshot.text)
        XCTAssertEqual(reads.readCount, 0)
    }

    /// End to end with a separate process reading 300 ms after Cmd+V (the
    /// old restore fired at 120 ms) from a pasteboard that held only an
    /// image: the reader gets the dictation and the image comes back.
    func testSeparateProcessReadingLateGetsTheDictationAndTheImageReturns() async throws {
        let pb = NSPasteboard(name: .init("WhytapPromiseE2E-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let tiff = Data([0x4D, 0x4D, 0x00, 0x2A])
        pb.setData(png, forType: .png)
        pb.setData(tiff, forType: .tiff)
        let original = Pasteboard.snapshot(of: pb)

        let reads = PasteboardReadMonitor()
        let output = Pipe()
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        reader.arguments = ["-l", "JavaScript", "-e", """
            ObjC.import('AppKit'); delay(0.3);
            var s = $.NSPasteboard.pasteboardWithName('\(pb.name.rawValue)').stringForType('public.utf8-plain-text');
            s.isNil() ? '(nil)' : ObjC.unwrap(s)
            """]
        reader.standardOutput = output
        reader.standardError = FileHandle.nullDevice
        var logs: [String] = []
        var launchError: Error?
        let engine = AutoPasteEngine(
            flagsState: { [] }, frontmostAppInfo: { Self.targetA }, activate: { _ in true }, isTerminated: { _ in false },
            permissionGranted: { _ in true },
            pasteboardWrite: { AutoPasteEngine.writePromisedText($0, to: pb, reads: reads) },
            postEvent: { keyCode, down, _ in
                guard keyCode == 0x09, down else { return }
                do { try reader.run() } catch { launchError = error }
            },
            sleepUs: { _ in },
            asyncSleepMs: { try? await Task.sleep(nanoseconds: $0 * 1_000_000) },
            nowMs: { DispatchTime.now().uptimeNanoseconds / 1_000_000 },
            logEmit: { _, message in logs.append(message) },
            pasteboardSnapshot: { Pasteboard.snapshot(of: pb) },
            pasteboardRestore: { Pasteboard.restore($0, into: pb) },
            currentChangeCount: { pb.changeCount },
            canShortenTextWait: { generation in
                XCTAssertFalse(PromisedPasteboardPayload.publishesText(on: pb, generation: generation - 1))
                let published = PromisedPasteboardPayload.publishesText(on: pb, generation: generation)
                XCTAssertEqual(reads.readCount, 0)
                return published
            },
            readMonitor: reads,
            // A loaded test machine may start the reader late; only the
            // read itself should end the wait here.
            restoreTiming: .init(pollMs: 10, afterReadMs: 150, fallbackMs: 30_000)
        )

        engine.rememberTargetBeforeRecording()
        let result = await engine.paste("dictated")
        await engine.waitForPendingRestore()
        if let launchError { throw XCTSkip("osascript unavailable: \(launchError)") }
        XCTAssertTrue(logs.contains("autopaste_posted_cmdv settle_ms=40"))
        while reader.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        let seen = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        XCTAssertTrue(result)
        XCTAssertEqual(seen, "dictated")
        XCTAssertEqual(reads.readCount, 1)
        XCTAssertTrue(logs.contains(where: { $0.hasPrefix("autopaste_pasteboard_restored after=read") }), logs.joined(separator: "\n"))
        XCTAssertEqual(Pasteboard.snapshot(of: pb), original)
        XCTAssertNil(pb.string(forType: .string))
    }

    // MARK: - pasteAlreadyOnPasteboard (ROO-208 iter 15)

    /// Happy-path: the history-strip Enter-paste variant skips the
    /// pasteboard-write step (caller already wrote) and emits the same
    /// Cmd+V 4-event sequence as `paste(_:)`.
    func testPasteAlreadyOnPasteboardEmitsCmdVAndNoPasteboardWrite() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[]],
            permission: true
        )
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()

        let result = await engine.pasteAlreadyOnPasteboard(into: Self.targetA, restoringFocus: true, expectedChangeCount: env.changeCount)

        XCTAssertTrue(result)
        XCTAssertNil(env.pastedText, "engine must not write to the pasteboard — caller owns the payload")
        XCTAssertEqual(env.postedEvents.count, 4)
        XCTAssertEqual(env.postedEvents[0].keyCode, Self.cmd)
        XCTAssertTrue(env.postedEvents[0].down)
        XCTAssertEqual(env.postedEvents[1].keyCode, Self.v)
        XCTAssertTrue(env.postedEvents[1].down)
        XCTAssertEqual(env.postedEvents[2].keyCode, Self.v)
        XCTAssertFalse(env.postedEvents[2].down)
        XCTAssertEqual(env.postedEvents[3].keyCode, Self.cmd)
        XCTAssertFalse(env.postedEvents[3].down)
    }

    /// Pasteboard snapshot / restore must NOT run in the Enter-paste
    /// variant. When the user picks a history card explicitly, they
    /// expect it to remain on the system pasteboard afterward — the
    /// snapshot/restore dance is for the drop pipeline only.
    func testPasteAlreadyOnPasteboardSkipsSnapshotAndRestore() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[]],
            permission: true
        )
        env.initialPasteboardItems = [["public.utf8-plain-text": Data("user_clipboard".utf8)]]
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()

        _ = await engine.pasteAlreadyOnPasteboard(into: Self.targetA, restoringFocus: true, expectedChangeCount: env.changeCount)

        XCTAssertEqual(env.snapshotCalls, 0, "no snapshot in the explicit-paste flow")
        XCTAssertEqual(env.restoreCalls.count, 0, "no restore in the explicit-paste flow")
    }

    /// Suppression flag / threshold are the drop pipeline's concern —
    /// the explicit Enter-paste flow doesn't mutate the pasteboard
    /// itself, so it must not touch the watcher's coordination state.
    func testPasteAlreadyOnPasteboardSkipsSuppressionState() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            modifierFlagsSequence: [[]],
            permission: true
        )
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()

        _ = await engine.pasteAlreadyOnPasteboard(into: Self.targetA, restoringFocus: true, expectedChangeCount: env.changeCount)

        XCTAssertEqual(env.suppressionCalls, [], "no flag toggles")
        XCTAssertEqual(env.suppressionThresholdCalls, [], "no threshold raises")
    }

    /// Modifier-wait timeout: Cmd held during the press → wait times
    /// out → no Cmd+V is posted, return false.
    func testPasteAlreadyOnPasteboardReturnsFalseOnModifierWaitTimeout() async {
        let env = TestEnv(
            frontmost: Self.targetA,
            // Stuck Command modifier — wait loop never sees clear flags.
            modifierFlagsSequence: [.maskCommand],
            permission: true
        )
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()

        let result = await engine.pasteAlreadyOnPasteboard(into: Self.targetA, restoringFocus: true, expectedChangeCount: env.changeCount)

        XCTAssertFalse(result)
        XCTAssertTrue(env.postedEvents.isEmpty, "no Cmd+V on modifier-wait timeout")
    }

    /// Focus restore runs same as `paste(_:)`. When a target was
    /// remembered and the frontmost has drifted (e.g. user Cmd+Tabbed
    /// to a different app between strip-open and Enter), activate is
    /// called on the remembered pid.
    func testPasteAlreadyOnPasteboardRestoresFocusToRememberedTarget() async {
        let env = TestEnv(
            frontmost: Self.targetB,  // drifted away from A
            modifierFlagsSequence: [[]],
            permission: true
        )
        env.frontmostAfterActivate = Self.targetA
        let engine = env.makeEngine()
        // Pretend we captured A before the strip opened. Engine then
        // sees B is frontmost and should activate A.
        env.frontmost = Self.targetA
        engine.rememberTargetBeforeRecording()
        env.frontmost = Self.targetB

        _ = await engine.pasteAlreadyOnPasteboard(into: Self.targetA, restoringFocus: true, expectedChangeCount: env.changeCount)

        XCTAssertEqual(env.activatedPids, [Self.targetA.pid], "remembered target reactivated")
    }

    /// `currentTargetName` exposes the last-captured display name so
    /// the strip's hint can fall back to it if NSWorkspace reports
    /// Sidekey itself as frontmost.
    func testCurrentTargetNameReflectsRememberedTarget() {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        XCTAssertNil(engine.currentTargetName)
        engine.rememberTargetBeforeRecording()
        XCTAssertEqual(engine.currentTargetName, Self.targetA.name)
    }

    // MARK: - Drop into one of Whytap's own editors
    // WHY: .project-docs/decisions/2026-11-18-drop-into-whytap-editors.md

    /// The reported defect: the floating Translate input is key while another
    /// app is frontmost. The old path wrote the clipboard, posted Cmd+V and
    /// restored the clipboard before Whytap could handle its own key event.
    func testDropIntoAWhytapEditorInsertsWithoutClipboardKeysOrFocusChange() async {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[.maskCommand]], permission: false)
        env.initialPasteboardItems = [["public.utf8-plain-text": Data("copied-file.pdf".utf8)]]
        env.localEditorAccepts = true
        let engine = env.makeEngine()
        engine.rememberDropTarget()

        // A rich destination profile cannot apply to a Whytap editor either.
        let result = await engine.paste("dictated text", formatting: .slack)

        XCTAssertTrue(result)
        XCTAssertEqual(env.localEditorInsertions, ["dictated text"])
        XCTAssertNil(env.pastedText, "The dictation must not pass through the clipboard")
        XCTAssertEqual(env.snapshotCalls, 0, "The live clipboard must not be read")
        XCTAssertTrue(env.restoreCalls.isEmpty)
        XCTAssertTrue(env.suppressionEventOrder.isEmpty)
        XCTAssertTrue(env.postedEvents.isEmpty, "No Cmd+V: held modifiers and Post Event access do not matter")
        XCTAssertTrue(env.activatedPids.isEmpty)
        XCTAssertTrue(env.sleepCalls.isEmpty)
        XCTAssertTrue(env.logs.contains { $0.message == "autopaste_target_local_editor" })
        XCTAssertTrue(env.logs.contains { $0.message == "autopaste_local_editor_inserted chars=13" })
        XCTAssertFalse(env.logs.contains { $0.message.contains("dictated") }, "Logs carry counts, never the text")
    }

    func testDropWhoseWhytapEditorIsGoneIsDeliveredNowhere() async {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        env.localEditorAccepts = false   // closed palette, moved focus, released window
        let engine = env.makeEngine()
        engine.rememberDropTarget()

        let result = await engine.paste("dictated text")

        XCTAssertFalse(result)
        XCTAssertEqual(env.localEditorInsertions, ["dictated text"])
        XCTAssertNil(env.pastedText)
        XCTAssertEqual(env.snapshotCalls, 0)
        XCTAssertTrue(env.postedEvents.isEmpty, "The frontmost app must not receive the dictation instead")
        XCTAssertTrue(env.activatedPids.isEmpty)
        XCTAssertTrue(env.logs.contains { $0.level == .error && $0.message == "autopaste_failed step=local_editor reason=target_gone" })
    }

    /// Opening History re-captures the frontmost app in the same engine. A
    /// Retry of the take afterwards still belongs to its editor; only the
    /// next take chooses a destination again.
    func testWhytapEditorBelongsToTheTakeUntilTheNextOneStarts() async {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        env.localEditorAccepts = true
        let engine = env.makeEngine()
        engine.rememberDropTarget()

        env.frontmost = Self.targetB
        engine.rememberTargetBeforeRecording()          // History opened
        XCTAssertEqual(engine.currentTarget(), Self.targetB)
        let retried = await engine.paste("first take")
        XCTAssertTrue(retried)
        XCTAssertEqual(env.localEditorInsertions, ["first take"])
        XCTAssertTrue(env.postedEvents.isEmpty)

        env.localEditorAccepts = nil                    // next take starts in another app
        engine.rememberDropTarget()
        let pasted = await engine.paste("second take")
        XCTAssertTrue(pasted)
        XCTAssertEqual(env.localEditorInsertions, ["first take"])
        XCTAssertEqual(env.pastedText, "second take")
        XCTAssertEqual(env.postedEvents.count, 4)
        await engine.waitForPendingRestore()
        XCTAssertEqual(env.restoreCalls.count, 1)
    }

    func testSystemFocusedEditorTakesPriorityOverStaleFrontmostAndPendingReturn() async {
        let own = AutoPasteEngine.RememberedTarget(pid: getpid(), name: "Whytap")
        let env = TestEnv(frontmost: own, modifierFlagsSequence: [[]], permission: true)
        env.receivesKeys = { $0 == Self.targetA.pid }
        env.focusedEditorApp = Self.targetA
        let engine = env.makeEngine()
        engine.rememberDropTarget(returningTo: Self.targetB)
        XCTAssertEqual(engine.currentDropTarget().pid, Self.targetA.pid)
        env.frontmost = Self.targetA
        let result = await engine.pasteWithOutcome("dictated", to: engine.dropRecipient)
        XCTAssertTrue(result.pasted)
        XCTAssertEqual(result.target, Self.targetA)
        XCTAssertTrue(env.activatedPids.isEmpty)
        await engine.waitForPendingRestore()
    }

    func testDropStartsBeforeSettingsReturnsFocusAndPastesIntoOriginalApp() async {
        let own = AutoPasteEngine.RememberedTarget(pid: getpid(), name: "Whytap")
        let env = TestEnv(frontmost: own, modifierFlagsSequence: [[]], permission: true)
        env.receivesKeys = { $0 == Self.targetA.pid }
        let engine = env.makeEngine()
        engine.rememberDropTarget(returningTo: Self.targetA)
        XCTAssertEqual(engine.currentDropTarget().pid, Self.targetA.pid)
        XCTAssertEqual(engine.dropRecipient, Self.targetA)
        env.frontmost = Self.targetA
        let result = await engine.pasteWithOutcome("dictated", to: engine.dropRecipient)
        XCTAssertTrue(result.pasted)
        XCTAssertEqual(result.target, Self.targetA)
        XCTAssertTrue(env.activatedPids.isEmpty)
        XCTAssertEqual(env.postedEvents.count, 4)
        await engine.waitForPendingRestore()
    }

    func testHistoryCannotReplaceAnExternalDropDuringProcessing() async {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberDropTarget(returningTo: Self.targetB)
        env.frontmost = Self.targetB
        engine.rememberTargetBeforeRecording()
        XCTAssertEqual(engine.currentTarget(), Self.targetB)
        XCTAssertEqual(engine.currentDropTarget().pid, Self.targetA.pid)
        env.frontmostAfterActivate = Self.targetA
        let result = await engine.pasteWithOutcome("dictated", to: engine.dropRecipient)
        XCTAssertTrue(result.pasted)
        XCTAssertEqual(result.target, Self.targetA)
        XCTAssertEqual(env.activatedPids, [Self.targetA.pid])
        XCTAssertEqual(env.postedEvents.count, 4)
        await engine.waitForPendingRestore()
        env.frontmost = Self.targetB
        env.frontmostAfterActivate = nil
        engine.rememberDropTarget()
        XCTAssertEqual(engine.dropRecipient, Self.targetB)
    }

    func testEmptyWhytapWindowNeverGetsCmdVAndExplicitRetryBindsOnce() async throws {
        let own = AutoPasteEngine.RememberedTarget(pid: getpid(), name: "Whytap")
        let env = TestEnv(frontmost: own, modifierFlagsSequence: [[]], permission: true)
        env.receivesKeys = { $0 != getpid() }
        let engine = env.makeEngine()
        engine.rememberDropTarget()
        XCTAssertNil(engine.currentDropTarget().pid)
        let outcome = await engine.pasteWithOutcome("dictated", to: engine.dropRecipient)
        XCTAssertFalse(outcome.pasted)
        XCTAssertEqual(outcome.refusal, .noInputField)
        XCTAssertNil(engine.retryRecipient())
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertTrue(env.activatedPids.isEmpty)
        XCTAssertEqual(env.snapshotCalls, 0)
        var pending = try XCTUnwrap(DropPasteRetry.make(
            from: outcome, text: "dictated", rawTranscript: "raw", formatting: .plain
        )?.retry)
        XCTAssertTrue(pending.needsInputField)
        env.frontmost = Self.targetA
        pending.bind(to: try XCTUnwrap(engine.retryRecipient()))
        pending.bind(to: Self.targetB)
        XCTAssertEqual(pending.target, Self.targetA)
        XCTAssertFalse(pending.needsInputField)
        let retry = await engine.pasteWithOutcome(pending.text, to: pending.target)
        XCTAssertTrue(retry.pasted)
        XCTAssertEqual(env.pastedText, "dictated")
        XCTAssertEqual(env.postedEvents.count, 4)
        await engine.waitForPendingRestore()
    }

    func testRealWhytapPasteResponderKeepsPriorityOverReturningApp() async {
        let own = AutoPasteEngine.RememberedTarget(pid: getpid(), name: "Whytap")
        let env = TestEnv(frontmost: own, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        engine.rememberDropTarget(returningTo: Self.targetA)
        XCTAssertEqual(engine.dropRecipient, own)
        let result = await engine.paste("note")
        XCTAssertTrue(result)
        XCTAssertTrue(env.activatedPids.isEmpty)
        await engine.waitForPendingRestore()
    }

    func testWhytapHoldingKeyboardShowsTheRightRefusalAndRetryKeepsOriginalApp() async throws {
        let env = makeRestoreEnv()
        env.receivesKeys = { _ in false }
        let engine = env.makeEngine()
        engine.rememberDropTarget()
        let outcome = await engine.pasteWithOutcome("dictated", to: engine.dropRecipient)
        XCTAssertFalse(outcome.pasted)
        let saved = try XCTUnwrap(DropPasteRetry.make(
            from: outcome, text: "dictated", rawTranscript: "raw", formatting: .plain
        ))
        XCTAssertEqual(saved.refusal, .whytapHasFocus)
        XCTAssertEqual(DropPasteRetry.message(for: saved.refusal), "Whytap has focus")
        XCTAssertFalse(saved.retry.needsInputField)
        XCTAssertEqual(saved.retry.target, Self.targetA)
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
        env.receivesKeys = { _ in true }
        let retried = await engine.pasteWithOutcome(saved.retry.text, to: saved.retry.target)
        XCTAssertTrue(retried.pasted)
        XCTAssertEqual(env.postedEvents.filter { $0.keyCode == Self.v && $0.down }.count, 1)
        await engine.waitForPendingRestore()
    }

    func testIdleTasksPanelReturnsTheKeyboardOnceAndKeepsTheOriginalFieldOnRetry() async throws {
        let env = makeRestoreEnv()
        env.receivesKeys = { _ in false }
        var originalWindow = true
        var returns = 0
        env.returnTasksFocus = { [unowned env] pid in
            XCTAssertEqual(pid, Self.targetA.pid)
            returns += 1
            env.receivesKeys = { $0 == Self.targetA.pid }
            return AutoPasteEngine.ReturnedField { originalWindow }
        }
        let engine = env.makeEngine()
        engine.rememberDropTarget()
        let recipient = try XCTUnwrap(engine.dropRecipient)
        XCTAssertNotNil(recipient.returnedField)
        originalWindow = false
        let changed = await engine.pasteWithOutcome("dictated", to: recipient)
        XCTAssertEqual(changed.refusal, .fieldChanged)
        XCTAssertEqual(DropPasteRetry.message(for: .fieldChanged), "Refocus the field")
        XCTAssertEqual(env.snapshotCalls, 0)
        var retry = try XCTUnwrap(DropPasteRetry.make(
            from: changed, text: "dictated", rawTranscript: "raw", formatting: .plain
        )?.retry)
        retry.bind(to: Self.targetB)
        XCTAssertEqual(retry.target, recipient)
        env.returnTasksFocus = { _ in nil }
        engine.rememberDropTarget()
        XCTAssertNil(engine.dropRecipient?.returnedField, "New takes start with a fresh target")
        let blocked = await engine.pasteWithOutcome(retry.text, to: retry.target)
        XCTAssertEqual(blocked.refusal, .fieldChanged, "A new capture must not erase the old field check")
        XCTAssertTrue(env.postedEvents.isEmpty)
        originalWindow = true
        let delivered = await engine.pasteWithOutcome(retry.text, to: retry.target)
        XCTAssertTrue(delivered.pasted)
        XCTAssertEqual(returns, 1)
        XCTAssertTrue(env.activatedPids.isEmpty)
        XCTAssertEqual(env.postedEvents.filter { $0.keyCode == Self.v && $0.down }.count, 1)
        XCTAssertNil(DropPasteRetry.make(from: delivered, text: "dictated", rawTranscript: "raw", formatting: .plain))
        await engine.waitForPendingRestore()
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
    }

    func testReturningFromTasksPastesOnceEvenIfFocusChangesAfterVDown() async {
        let env = makeRestoreEnv()
        var focused = true
        env.returnTasksFocus = { _ in AutoPasteEngine.ReturnedField { focused } }
        let engine = env.makeEngine()
        engine.rememberDropTarget()
        env.onSleep = { [unowned env] _ in
            if env.postedEvents.count == 2 { focused = false }
        }
        let result = await engine.pasteWithOutcome("dictated", to: engine.dropRecipient)
        XCTAssertTrue(result.pasted)
        XCTAssertFalse(focused)
        XCTAssertNil(DropPasteRetry.make(from: result, text: "dictated", rawTranscript: "raw", formatting: .plain))
        XCTAssertEqual(env.postedEvents.filter { $0.keyCode == Self.v && $0.down }.count, 1)
        await engine.waitForPendingRestore()
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
    }

    func testTasksEditorNeverYieldsToTheAppBehindIt() async {
        let env = makeRestoreEnv()
        env.localEditorAccepts = true
        env.returnTasksFocus = { _ in XCTFail("Must preserve local editing"); return nil }
        let engine = env.makeEngine()
        engine.rememberDropTarget()
        let delivered = await engine.paste("task title")
        XCTAssertTrue(delivered)
        XCTAssertEqual(env.localEditorInsertions, ["task title"])
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertEqual(env.snapshotCalls, 0)
    }

    func testReturningFromTasksRefusesAChangedApplicationLostFieldOrTerminatedTarget() async {
        for loss in ["application", "window", "terminated", "keyboard"] {
            let env = makeRestoreEnv()
            var sameWindow = true
            env.returnTasksFocus = { _ in AutoPasteEngine.ReturnedField { sameWindow } }
            let engine = env.makeEngine()
            engine.rememberDropTarget()
            env.onAsyncSleep = { [unowned env] in
                switch loss {
                case "application": env.frontmost = Self.targetB
                case "window": sameWindow = false
                case "terminated": env.terminatedPids.insert(Self.targetA.pid)
                default: env.receivesKeys = { _ in false }
                }
            }
            let result = await engine.pasteWithOutcome("dictated", to: engine.dropRecipient)
            XCTAssertFalse(result.pasted, loss)
            XCTAssertEqual(result.refusal, loss == "window" ? .fieldChanged :
                            loss == "keyboard" ? .whytapHasFocus : .targetNotInFront, loss)
            XCTAssertTrue(env.activatedPids.isEmpty, loss)
            XCTAssertTrue(env.postedEvents.isEmpty, loss)
            XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems, loss)
        }
    }

    func testReturningFromTasksRechecksFieldAndCancellationBetweenCommandAndV() async {
        for cancel in [false, true] {
            let env = makeRestoreEnv()
            var sameField = true
            env.returnTasksFocus = { _ in AutoPasteEngine.ReturnedField { sameField } }
            let engine = env.makeEngine()
            engine.rememberDropTarget()
            env.onSleep = { [unowned env] _ in
                guard env.postedEvents.count == 1 else { return }
                if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                else { sameField = false }
            }
            let result = await Task { @MainActor in
                await engine.pasteWithOutcome("dictated", to: engine.dropRecipient)
            }.value
            XCTAssertFalse(result.pasted)
            XCTAssertEqual(result.refusal, cancel ? nil : .fieldChanged)
            XCTAssertEqual(env.postedEvents.count, 2)
            XCTAssertFalse(env.postedEvents.contains { $0.keyCode == Self.v })
            XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
        }
    }

    func testPanelTakingKeyboardDuringPasteCannotConsumeDrop() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()
        engine.rememberDropTarget()
        env.onSleep = { [unowned env] _ in
            if env.postedEvents.count == 1 { env.receivesKeys = { _ in false } }
        }
        let result = await engine.pasteWithOutcome("dictated", to: engine.dropRecipient)
        XCTAssertFalse(result.pasted)
        XCTAssertEqual(result.refusal, .whytapHasFocus)
        XCTAssertEqual(result.target, Self.targetA)
        XCTAssertEqual(env.postedEvents.count, 2)
        XCTAssertFalse(env.postedEvents.contains { $0.keyCode == Self.v })
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
    }

    /// Smart reads Accessibility context and picks a paste format from the
    /// take's app. For a Whytap editor the frontmost app is unrelated.
    func testDropTargetIdentityHidesTheFrontmostAppBehindAWhytapEditor() {
        let env = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[]], permission: true)
        let engine = env.makeEngine()
        XCTAssertNil(engine.currentDropTarget().name)
        XCTAssertNil(engine.currentDropTarget().pid)

        engine.rememberDropTarget()
        XCTAssertEqual(engine.currentDropTarget().name, "TextEdit")
        XCTAssertEqual(engine.currentDropTarget().pid, 100)
        XCTAssertFalse(env.logs.contains { $0.message == "autopaste_target_local_editor" })

        env.localEditorAccepts = true
        engine.rememberDropTarget()
        XCTAssertEqual(engine.currentDropTarget().name, "Whytap")
        XCTAssertNil(engine.currentDropTarget().pid)
        XCTAssertEqual(engine.currentTarget(), Self.targetA, "History's app target is still captured")
        XCTAssertEqual(
            SmartFormattingProfile.resolve(bundleID: nil, appName: engine.currentDropTarget().name,
                                           documentURL: nil, focusedRole: nil),
            .plain
        )
    }
}

// MARK: - Test environment

@MainActor
private final class TestEnv {
    struct PostedEvent: Equatable {
        let keyCode: CGKeyCode
        let down: Bool
        let flags: CGEventFlags
        /// The one process the event was addressed to; nil = global HID stream.
        var pid: pid_t? = nil
    }
    /// Runs on every engine sleep, before the clock advances: lets a test
    /// change focus or quit an app inside the 12 ms gaps of a Cmd+V.
    var onSleep: ((UInt32) -> Void)?
    struct LogLine: Equatable {
        let level: AutoPasteEngine.LogLevel
        let message: String
    }

    var frontmost: AutoPasteEngine.RememberedTarget?
    /// If set, the next `frontmostAppInfo` call after `activate` returns this.
    var frontmostAfterActivate: AutoPasteEngine.RememberedTarget?
    private var activateHasRun = false

    /// Iterated by the engine's modifier-wait poll. The last element is
    /// repeated forever (which makes "stuck modifiers" trivial to express
    /// with a single-element `[.maskCommand]` array).
    let modifierFlagsSequence: [CGEventFlags]
    private var modifierFlagsIndex = 0

    let permission: Bool
    var pasteboardWriteSucceeds: Bool
    var published = false
    var terminatedPids: Set<pid_t>

    var pastedText: String?
    var postedEvents: [PostedEvent] = []
    var sleepCalls: [UInt32] = []
    var activatedPids: [pid_t] = []
    var logs: [LogLine] = []
    var onLog: ((String) -> Void)?

    /// Initial pasteboard items returned by the snapshot collaborator.
    /// Empty by default — tests that exercise preserve/restore set this
    /// to a non-empty array of `[type-raw: bytes]` dictionaries.
    var initialPasteboardItems: [[String: Data]] = []
    var snapshotCalls: Int = 0
    var snapshotsTaken: [PasteboardSnapshot] = []
    var restoreCalls: [PasteboardSnapshot] = []
    /// Ordered list of suppression flag changes (true = set, false = clear).
    var suppressionCalls: [Bool] = []
    /// changeCount values handed to `suppressThrough` by the engine.
    var suppressionThresholdCalls: [Int] = []
    /// Combined ordered log of suppression-related calls. Lets a test
    /// assert that `suppressThrough(N)` lands BEFORE `setSuppressed(false)`
    /// in the same drop window.
    enum SuppressionEvent: Equatable {
        case flag(Bool)
        case threshold(Int)
    }
    var suppressionEventOrder: [SuppressionEvent] = []
    /// Simulated system pasteboard: every write or restore bumps the
    /// change count, like `NSPasteboard`.
    var changeCount: Int = 0
    /// What the pasteboard holds now; nil = still `initialPasteboardItems`.
    private var modelItems: [[String: Data]]?
    var pasteboardItems: [[String: Data]] { modelItems ?? initialPasteboardItems }
    /// The user (or another app) copies something.
    func userCopies(_ text: String) {
        modelItems = [["public.utf8-plain-text": Data(text.utf8)]]
        changeCount += 1
    }

    /// Readers of the promised dictation. `readerDelaysMs` lists, relative
    /// to the Cmd+V V-down, when a reader takes the pasteboard; each read
    /// records what the pasteboard held at that moment.
    let readMonitor = PasteboardReadMonitor()
    var readerDelaysMs: [UInt64] = []
    var readerSaw: [String?] = []
    /// Simulated clock at each served read and each restore.
    var readTimesMs: [UInt64] = []
    var restoreTimesMs: [UInt64] = []
    /// Runs on every asynchronous engine sleep, after the clock advanced.
    var onAsyncSleep: (() -> Void)?
    var asyncSleepCalls: [UInt64] = []
    private(set) var vDownAtMs: UInt64?
    var nowForTest: UInt64 { simulatedClockMs }
    func advanceFixtureClock(by milliseconds: UInt64) { simulatedClockMs += milliseconds }
    var restoreTiming = AutoPasteEngine.RestoreTiming.standard

    private func serveDueReaders() {
        guard let vDownAtMs else { return }
        while let next = readerDelaysMs.first, simulatedClockMs >= vDownAtMs + next {
            readerDelaysMs.removeFirst()
            readerSaw.append(pasteboardItems.first?["public.utf8-plain-text"].map { String(decoding: $0, as: UTF8.self) })
            readTimesMs.append(simulatedClockMs)
            readMonitor.noteRead()
        }
    }

    /// nil = the take starts outside Whytap. Otherwise a Whytap editor has
    /// the keyboard at take start and accepts (true) or has gone (false).
    var localEditorAccepts: Bool?
    var localEditorInsertions: [String] = []
    var receivesKeys: (pid_t) -> Bool = { _ in true }
    var focusedEditorApp: AutoPasteEngine.RememberedTarget?
    var returnTasksFocus: (pid_t) -> AutoPasteEngine.ReturnedField? = { _ in nil }

    private var simulatedClockMs: UInt64 = 0

    init(
        frontmost: AutoPasteEngine.RememberedTarget?,
        modifierFlagsSequence: [CGEventFlags],
        permission: Bool,
        pasteboardWriteSucceeds: Bool = true,
        terminatedPids: Set<pid_t> = []
    ) {
        self.frontmost = frontmost
        self.modifierFlagsSequence = modifierFlagsSequence
        self.permission = permission
        self.pasteboardWriteSucceeds = pasteboardWriteSucceeds
        self.terminatedPids = terminatedPids
    }

    func makeEngine(pasteboard: NSPasteboard? = nil) -> AutoPasteEngine {
        AutoPasteEngine(
            flagsState: { [weak self] in
                guard let self else { return [] }
                let i = min(self.modifierFlagsIndex, self.modifierFlagsSequence.count - 1)
                self.modifierFlagsIndex += 1
                return self.modifierFlagsSequence[i]
            },
            frontmostAppInfo: { [weak self] in
                guard let self else { return nil }
                if self.activateHasRun, let next = self.frontmostAfterActivate {
                    self.frontmost = next
                    self.activateHasRun = false
                }
                return self.frontmost
            },
            activate: { [weak self] pid in
                self?.activatedPids.append(pid)
                self?.activateHasRun = true
                return true
            },
            isTerminated: { [weak self] pid in
                self?.terminatedPids.contains(pid) ?? false
            },
            permissionGranted: { [weak self] _ in
                self?.permission ?? false
            },
            pasteboardWrite: { [weak self] text in
                guard let self else { return nil }
                guard self.pasteboardWriteSucceeds else { return nil }
                self.pastedText = text
                let before = self.changeCount
                // Like the production writer: text plus the transient marker.
                self.modelItems = [["public.utf8-plain-text": Data(text.utf8),
                                    PromisedPasteboardPayload.transientMarker.rawValue: Data()]]
                self.changeCount += 1
                return (before: before, after: self.changeCount)
            },
            postEvent: { [weak self] keyCode, down, flags in
                guard let self else { return }
                self.postedEvents.append(PostedEvent(keyCode: keyCode, down: down, flags: flags))
                if keyCode == 0x09, down { self.vDownAtMs = self.simulatedClockMs }
            },
            postEventToPid: { [weak self] keyCode, down, flags, pid in
                self?.postedEvents.append(PostedEvent(keyCode: keyCode, down: down, flags: flags, pid: pid))
            },
            sleepUs: { [weak self] us in
                guard let self else { return }
                self.sleepCalls.append(us)
                self.onSleep?(us)
                // Advance the simulated clock by us / 1000 (ms). The poll
                // loops in production use `nowMs` to detect timeout, so
                // advancing here makes timeouts deterministic without
                // wall-clock waiting.
                self.simulatedClockMs += UInt64(us) / 1000
            },
            asyncSleepMs: { [weak self] ms in
                guard let self else { return }
                self.asyncSleepCalls.append(ms)
                self.simulatedClockMs += ms
                self.serveDueReaders()
                self.onAsyncSleep?()
                await Task.yield()
            },
            nowMs: { [weak self] in
                self?.simulatedClockMs ?? 0
            },
            logEmit: { [weak self] level, message in
                self?.logs.append(LogLine(level: level, message: message))
                self?.onLog?(message)
            },
            pasteboardSnapshot: { [weak self] in
                guard let self else { return PasteboardSnapshot(items: []) }
                self.snapshotCalls += 1
                let snap = PasteboardSnapshot(items: self.pasteboardItems)
                self.snapshotsTaken.append(snap)
                return snap
            },
            pasteboardRestore: { [weak self] snapshot in
                guard let self else { return }
                self.restoreCalls.append(snapshot)
                self.restoreTimesMs.append(self.simulatedClockMs)
                self.modelItems = snapshot.items
                self.changeCount += 1
            },
            setClipboardSuppression: { [weak self] flag in
                self?.suppressionCalls.append(flag)
                self?.suppressionEventOrder.append(.flag(flag))
            },
            suppressClipboardThrough: { [weak self] count in
                self?.suppressionThresholdCalls.append(count)
                self?.suppressionEventOrder.append(.threshold(count))
            },
            currentChangeCount: { [weak self] in
                pasteboard?.changeCount ?? self?.changeCount ?? 0
            },
            canShortenTextWait: { [weak self] count in
                self?.published == true && self?.changeCount == count
            },
            localEditor: { [weak self] in
                guard let self, self.localEditorAccepts != nil else { return nil }
                return AutoPasteEngine.LocalEditorTarget(name: "Whytap") { [weak self] text in
                    self?.localEditorInsertions.append(text)
                    return self?.localEditorAccepts ?? false
                }
            },
            canReceiveDropKeys: { [weak self] pid in self?.receivesKeys(pid) ?? false },
            focusedEditorApp: { [weak self] in self?.focusedEditorApp },
            returnTasksFocus: { [weak self] pid in self?.returnTasksFocus(pid) },
            readMonitor: readMonitor,
            restoreTiming: restoreTiming
        )
    }
}

// MARK: - Build-queue review of ticket 692

extension AutoPasteEngineTests {
    func testBuilder692NewTargetCapturedDuringSettleDoesNotRedirectInFlightDrop() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        env.onAsyncSleep = {
            guard env.asyncSleepCalls.count == 1 else { return }
            env.frontmost = Self.targetB
            engine.rememberTargetBeforeRecording()
        }

        let result = await engine.paste("synthetic fixture")
        XCTAssertFalse(result)
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
        await engine.waitForPendingRestore()
        env.onAsyncSleep = nil
    }

    func testBuilder692FocusChangeBetweenCommandAndVDoesNotPostVGlobally() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        env.onSleep = { _ in
            if env.postedEvents.count == 1 {
                env.frontmost = Self.targetB
            }
        }

        let result = await engine.paste("synthetic fixture")
        XCTAssertFalse(result)
        XCTAssertFalse(env.postedEvents.contains { $0.keyCode == Self.v && $0.down && $0.pid == nil })
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
        await engine.waitForPendingRestore()
        env.onSleep = nil
    }

    func testBuilder692QuitWhileSecondTakeWaitsStopsItsClipboardWriteAndKeyEvents() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()
        let first = await engine.paste("first fixture")
        XCTAssertTrue(first)
        var flushedDuringRestore = false
        env.onAsyncSleep = {
            if env.asyncSleepCalls.last == env.restoreTiming.pollMs, !flushedDuringRestore {
                flushedDuringRestore = true
                engine.flushPendingRestore()
            }
        }

        let second = await engine.paste("second fixture")
        XCTAssertTrue(flushedDuringRestore)
        XCTAssertFalse(second)
        XCTAssertEqual(env.postedEvents.filter { $0.keyCode == Self.v && $0.down }.count, 1)
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
        await engine.waitForPendingRestore()
        env.onAsyncSleep = nil
    }
}

extension AutoPasteEngineTests {
    func testBuilder692ExternalCopyBetweenCommandAndVRemainsOwnedByItsWriter() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()
        env.onSleep = { [unowned env] _ in
            if env.postedEvents.count == 1 { env.userCopies("newer clipboard fixture") }
        }

        let result = await engine.paste("synthetic dictation")
        await engine.waitForPendingRestore()
        XCTAssertFalse(result)
        XCTAssertFalse(env.postedEvents.contains { $0.keyCode == Self.v && $0.down })
        XCTAssertEqual(env.pasteboardItems, [["public.utf8-plain-text": Data("newer clipboard fixture".utf8)]])
    }

    func testBuilder692FailedWriteDoesNotRestoreOverAnExternalCopy() async {
        let env = makeRestoreEnv()
        env.pasteboardWriteSucceeds = false
        env.onLog = { [unowned env] message in
            if message.contains("reason=write_returned_nil") { env.userCopies("newer clipboard fixture") }
        }
        let engine = env.makeEngine()

        let result = await engine.paste("synthetic dictation")
        XCTAssertFalse(result)
        XCTAssertTrue(env.postedEvents.isEmpty)
        XCTAssertTrue(env.restoreCalls.isEmpty)
        XCTAssertEqual(env.pasteboardItems, [["public.utf8-plain-text": Data("newer clipboard fixture".utf8)]])
    }
}

extension AutoPasteEngineTests {
    /// Quit while one take waits for the previous target's read and another
    /// waits for its paste turn: neither writes or posts a key event, and
    /// the user's clipboard is back.
    func testQuitWhileTwoLaterTakesWaitStopsBothOfThem() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()
        let first = await engine.paste("first fixture")
        XCTAssertTrue(first)
        env.onAsyncSleep = { [unowned env, weak engine] in
            if env.asyncSleepCalls.count == 6 { engine?.flushPendingRestore() }
        }

        async let two = engine.paste("second fixture")
        async let three = engine.paste("third fixture")
        let results = await [two, three]
        await engine.waitForPendingRestore()

        XCTAssertEqual(results, [false, false])
        XCTAssertEqual(env.postedEvents.filter { $0.keyCode == Self.v && $0.down }.count, 1)
        XCTAssertEqual(env.pastedText, "first fixture", "the waiting takes never wrote")
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
    }

    /// The same last-boundary check without a remembered target: only
    /// clipboard ownership decides, and a newer copy is never pasted.
    func testExternalCopyBetweenCommandAndVWithoutATargetIsNotPasted() async {
        let env = makeRestoreEnv()
        env.frontmost = nil
        env.onSleep = { [unowned env] _ in
            if env.postedEvents.count == 1 { env.userCopies("newer clipboard fixture") }
        }
        let engine = env.makeEngine()

        let result = await engine.paste("synthetic dictation")

        XCTAssertFalse(result)
        XCTAssertEqual(env.postedEvents.map(\.down), [true, false], "Command is pressed and released, V never")
        XCTAssertEqual(env.pasteboardItems, [["public.utf8-plain-text": Data("newer clipboard fixture".utf8)]])
    }
}

// MARK: - Build-queue review of ticket 697


extension AutoPasteEngineTests {
    func testBuilder697FailedDropWriteDoesNotClaimExternalGenerationInsideWriter() async {
        for dropClearedFirst in [false, true] {
            let original = PasteboardSnapshot(items: [["fixture": Data("old".utf8)]])
            let external = PasteboardSnapshot(items: [["fixture": Data("new copy".utf8)]])
            var board = original
            var generation = 10
            var restored = false
            var posts = 0
            var skipThrough: [Int] = []
            let engine = AutoPasteEngine(
                flagsState: { [] }, frontmostAppInfo: { Self.targetA },
                activate: { _ in true }, isTerminated: { _ in false },
                permissionGranted: { _ in true },
                pasteboardWrite: { _ in
                    if dropClearedFirst {
                        board = PasteboardSnapshot(items: [])
                        generation += 1
                    }
                    board = external
                    generation += 1
                    return nil
                },
                postEvent: { _, _, _ in posts += 1 }, sleepUs: { _ in },
                nowMs: { 0 }, logEmit: { _, _ in },
                pasteboardSnapshot: { board },
                pasteboardRestore: {
                    restored = true
                    board = $0
                    generation += 1
                },
                suppressClipboardThrough: { skipThrough.append($0) },
                currentChangeCount: { generation }
            )
            let result = await engine.paste("fixture")
            XCTAssertFalse(result)
            XCTAssertEqual(posts, 0)
            XCTAssertEqual(board, external, "A failed write cannot adopt another app's copy")
            XCTAssertFalse(restored, "Don't restore over the external generation")
            XCTAssertTrue(skipThrough.isEmpty, "Don't suppress the external copy in History")
        }
    }

    func testBuilder697DoesNotRebindStillLivingTargetWhenFocusMovesAtRecipientCapture() async {
        var focusReads = 0
        var generation = 1
        var postedV = false
        var restored = false
        let engine = AutoPasteEngine(
            flagsState: { [] },
            frontmostAppInfo: {
                focusReads += 1
                return focusReads < 5 ? Self.targetA : Self.targetB
            },
            activate: { _ in true }, isTerminated: { _ in false },
            permissionGranted: { _ in true },
            pasteboardWrite: { _ in generation = 2; return (before: 1, after: 2) },
            postEvent: { code, down, _ in
                if code == Self.v && down { postedV = true }
            },
            sleepUs: { _ in }, nowMs: { 0 }, logEmit: { _, _ in },
            pasteboardRestore: { _ in generation += 1; restored = true },
            currentChangeCount: { generation }
        )
        engine.rememberTargetBeforeRecording()

        let result = await engine.paste("fixture")
        XCTAssertFalse(result, "The originally remembered target is alive but lost focus")
        XCTAssertFalse(postedV, "Do not redirect V-down to the new foreground app")
        XCTAssertTrue(restored, "Return the previous clipboard when the paste is stopped")
        await engine.waitForPendingRestore()
    }

    func testBuilder697DoesNotPostVWhenFocusMovesDuringFinalClipboardOwnershipCheck() async {
        var frontmost = Self.targetA
        var generation = 1
        var commandWasPosted = false
        var postedV = false
        var restored = false
        let engine = AutoPasteEngine(
            flagsState: { [] }, frontmostAppInfo: { frontmost },
            activate: { _ in true }, isTerminated: { _ in false },
            permissionGranted: { _ in true },
            pasteboardWrite: { _ in generation = 2; return (before: 1, after: 2) },
            postEvent: { code, down, _ in
                if code == Self.cmd && down { commandWasPosted = true }
                if code == Self.v && down { postedV = true }
            },
            sleepUs: { _ in }, nowMs: { 0 }, logEmit: { _, _ in },
            pasteboardRestore: { _ in generation += 1; restored = true },
            currentChangeCount: {
                if commandWasPosted { frontmost = Self.targetB }
                return generation
            }
        )
        engine.rememberTargetBeforeRecording()

        let result = await engine.paste("fixture")
        XCTAssertFalse(result)
        XCTAssertFalse(postedV, "The ownership check can run after the last focus sample")
        XCTAssertTrue(restored)
        await engine.waitForPendingRestore()
    }
}

extension AutoPasteEngineTests {
    /// Another app copies inside Drop's writer, at either observation
    /// boundary (the write reports success with its own generation, or it
    /// fails), with or without Drop's own clear first, for plain and rich
    /// paste, with and without a previous take whose claim this one took
    /// over. Drop never pastes, restores over or hides that copy.
    func testExternalCopyInsideTheWriterIsNeverClaimedRestoredOverOrHidden() async {
        for rich in [false, true] {
            for predecessor in [false, true] {
                for clearedFirst in [false, true] {
                    for reportsSuccess in [false, true] where clearedFirst || !reportsSuccess {
                        let label = "rich=\(rich) predecessor=\(predecessor) cleared=\(clearedFirst) success=\(reportsSuccess)"
                        let marker = PromisedPasteboardPayload.transientMarker.rawValue
                        let original = PasteboardSnapshot(items: [["fixture": Data("old".utf8)]])
                        let external = PasteboardSnapshot(items: [["fixture": Data("new copy".utf8)]])
                        var board = original
                        var generation = 10
                        var faulty = !predecessor
                        var restores = 0
                        var vDowns = 0
                        var skipThrough: [Int] = []
                        let ledger = PasteboardWriteLedger()
                        let write: () -> (before: Int, after: Int)? = {
                            let before = generation
                            guard faulty else {
                                generation += 1
                                board = PasteboardSnapshot(items: [["public.utf8-plain-text": Data("take one".utf8), marker: Data()]])
                                return (before, generation)
                            }
                            var own: Int?
                            if clearedFirst {
                                generation += 1
                                own = generation
                                board = PasteboardSnapshot(items: [])
                            }
                            generation += 1
                            board = external
                            if reportsSuccess, let own { return (before, own) }
                            if let own { ledger.recordFailedWrite(ownedChangeCount: own) }
                            return nil
                        }
                        let engine = AutoPasteEngine(
                            flagsState: { [] }, frontmostAppInfo: { nil }, activate: { _ in true },
                            isTerminated: { _ in false }, permissionGranted: { _ in true },
                            pasteboardWrite: { _ in write() }, richPasteboardWrite: { _ in write() },
                            postEvent: { code, down, _ in if code == Self.v && down { vDowns += 1 } },
                            sleepUs: { _ in }, nowMs: { 0 }, logEmit: { _, _ in },
                            pasteboardSnapshot: { board },
                            pasteboardRestore: { restores += 1; board = $0; generation += 1 },
                            suppressClipboardThrough: { skipThrough.append($0) },
                            currentChangeCount: { generation }, writeLedger: ledger
                        )
                        if predecessor {
                            let first = await engine.paste("take one")
                            XCTAssertTrue(first, label)
                            faulty = true
                        }
                        let skipsBefore = skipThrough.count
                        let result = await engine.paste(rich ? "**Важно**" : "take two", formatting: rich ? .slack : .plain)
                        await engine.waitForPendingRestore()

                        XCTAssertFalse(result, label)
                        XCTAssertEqual(vDowns, predecessor ? 1 : 0, label)
                        XCTAssertEqual(restores, 0, label)
                        XCTAssertEqual(board, external, label)
                        XCTAssertFalse(skipThrough.dropFirst(skipsBefore).contains { $0 >= generation }, "\(label): \(skipThrough)")
                        XCTAssertFalse(engine.hasPendingRestore, label)
                    }
                }
            }
        }
    }

    /// The positive side: Drop's own clear is still the current generation
    /// after its write failed, so the user's clipboard comes back.
    func testFailedWriteWithItsOwnClearStandingRestoresTheClipboard() async {
        let original = PasteboardSnapshot(items: [["fixture": Data("old".utf8)]])
        var board = original
        var generation = 10
        var vDowns = 0
        let ledger = PasteboardWriteLedger()
        let engine = AutoPasteEngine(
            flagsState: { [] }, frontmostAppInfo: { nil }, activate: { _ in true },
            isTerminated: { _ in false }, permissionGranted: { _ in true },
            pasteboardWrite: { _ in
                generation += 1
                board = PasteboardSnapshot(items: [])
                ledger.recordFailedWrite(ownedChangeCount: generation)
                return nil
            },
            postEvent: { code, down, _ in if code == Self.v && down { vDowns += 1 } },
            sleepUs: { _ in }, nowMs: { 0 }, logEmit: { _, _ in },
            pasteboardSnapshot: { board },
            pasteboardRestore: { board = $0; generation += 1 },
            currentChangeCount: { generation }, writeLedger: ledger
        )

        let result = await engine.paste("dictated")

        XCTAssertFalse(result)
        XCTAssertEqual(vDowns, 0)
        XCTAssertEqual(board, original)
    }

    /// A live target that could not be brought to the front (activation
    /// refused): the dictation is not pasted into the app that is in front.
    /// The take stops as a retryable refusal with the clipboard given back,
    /// and Retry pastes the same text once the target is in front again.
    func testLiveTargetThatCannotTakeFocusRefusesAndRetryPastesItWhenItIsBack() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()          // target A
        env.frontmost = Self.targetB                     // focus moved; A refuses activation

        let refused = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertFalse(refused)
        XCTAssertEqual(engine.lastPasteRefusal, .targetNotInFront)
        XCTAssertFalse(env.postedEvents.contains { $0.keyCode == Self.v && $0.down }, "nothing reaches the app in front")
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems, "the clipboard comes back at once")
        XCTAssertEqual(env.activatedPids, [Self.targetA.pid])
        XCTAssertEqual(DropPasteRetry.message(for: .targetNotInFront), "Couldn't paste — app not in front")

        env.frontmost = Self.targetA                     // the user returns to A and presses Retry
        let retried = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertTrue(retried)
        XCTAssertNil(engine.lastPasteRefusal)
        XCTAssertEqual(env.postedEvents.filter { $0.keyCode == Self.v && $0.down }.count, 1)
        XCTAssertEqual(env.pasteboardItems, env.initialPasteboardItems)
    }

    /// The documented fallback stays: when the take's target quit, the
    /// paste goes to the app that has focus.
    func testTerminatedTargetStillPastesWhereFocusIs() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()
        engine.rememberTargetBeforeRecording()          // target A
        env.frontmost = Self.targetB
        env.terminatedPids = [Self.targetA.pid]

        let result = await engine.paste("dictated")
        await engine.waitForPendingRestore()

        XCTAssertTrue(result)
        XCTAssertNil(engine.lastPasteRefusal)
        XCTAssertEqual(env.postedEvents.filter { $0.keyCode == Self.v && $0.down }.count, 1)
    }

    /// Which stops are retryable refusals: a clipboard change is; quit and
    /// held modifiers are not.
    func testOnlyFocusAndClipboardStopsAreRetryableRefusals() async {
        let changed = makeRestoreEnv()
        changed.onAsyncSleep = { [unowned changed] in
            if changed.asyncSleepCalls.count == 1 { changed.userCopies("newer copy") }
        }
        let changedEngine = changed.makeEngine()
        _ = await changedEngine.paste("dictated")
        XCTAssertEqual(changedEngine.lastPasteRefusal, .clipboardChanged)
        XCTAssertEqual(DropPasteRetry.message(for: .clipboardChanged), "Couldn't paste — clipboard changed")

        let quitting = makeRestoreEnv()
        let quittingEngine = quitting.makeEngine()
        quitting.onAsyncSleep = { [unowned quitting, weak quittingEngine] in
            if quitting.asyncSleepCalls.count == 1 { quittingEngine?.flushPendingRestore() }
        }
        _ = await quittingEngine.paste("dictated")
        XCTAssertNil(quittingEngine.lastPasteRefusal)

        let held = TestEnv(frontmost: Self.targetA, modifierFlagsSequence: [[.maskCommand]], permission: true)
        let heldEngine = held.makeEngine()
        _ = await heldEngine.paste("dictated")
        XCTAssertNil(heldEngine.lastPasteRefusal)
    }
}

// MARK: - Build-queue review of ticket 704


extension AutoPasteEngineTests {
    func testBuilder704FailedSuccessorRevalidatesItsOwnClearAfterReadingPreviousClaim() async {
        let original = PasteboardSnapshot(items: [["fixture": Data("old".utf8)]])
        let external = PasteboardSnapshot(items: [["fixture": Data("new copy".utf8)]])
        let marker = PromisedPasteboardPayload.transientMarker.rawValue
        let ledger = PasteboardWriteLedger()
        var board = original
        var generation = 10
        var injectAfterSamplingClear = false
        var restoreCalls = 0
        var waitingForPreviousTake = false
        var suppressThrough: [Int] = []
        let engine = AutoPasteEngine(
            flagsState: { [] }, frontmostAppInfo: { Self.targetA },
            activate: { _ in true }, isTerminated: { _ in false },
            permissionGranted: { _ in true },
            pasteboardWrite: { text in
                let before = generation
                generation += 1
                if text == "first" {
                    board = PasteboardSnapshot(items: [[marker: Data(), "public.utf8-plain-text": Data(text.utf8)]])
                    return (before: before, after: generation)
                }
                board = PasteboardSnapshot(items: [])
                ledger.recordFailedWrite(ownedChangeCount: generation)
                injectAfterSamplingClear = true
                return nil
            },
            postEvent: { _, _, _ in }, sleepUs: { _ in },
            asyncSleepMs: { ms in
                if ms == 1 {
                    while !waitingForPreviousTake { await Task.yield() }
                }
            },
            nowMs: { 0 },
            logEmit: { _, message in
                if message.contains("waiting_for_previous_paste") { waitingForPreviousTake = true }
            },
            pasteboardSnapshot: { board },
            pasteboardRestore: {
                restoreCalls += 1
                board = $0
                generation += 1
            },
            suppressClipboardThrough: { suppressThrough.append($0) },
            currentChangeCount: {
                let sampled = generation
                if injectAfterSamplingClear {
                    injectAfterSamplingClear = false
                    board = external
                    generation += 1
                }
                return sampled
            },
            restoreTiming: .init(pollMs: 1, afterReadMs: 1, fallbackMs: 2),
            writeLedger: ledger
        )
        let first = await engine.paste("first")
        XCTAssertTrue(first)
        let second = await engine.paste("second")
        XCTAssertTrue(waitingForPreviousTake, "Use an inherited clipboard claim")
        XCTAssertFalse(second)
        XCTAssertEqual(board, external, "Recheck the clear after inspecting the previous claim")
        XCTAssertEqual(restoreCalls, 0)
        XCTAssertEqual(suppressThrough, [11])
    }

    func testBuilder704ExternalCopyDuringLastForegroundSampleDoesNotPostV() async {
        let original = PasteboardSnapshot(items: [["fixture": Data("old".utf8)]])
        let external = PasteboardSnapshot(items: [["fixture": Data("new copy".utf8)]])
        var board = original
        var generation = 10
        var commandWasPosted = false
        var didPostV = false
        let engine = AutoPasteEngine(
            flagsState: { [] },
            frontmostAppInfo: {
                if commandWasPosted {
                    board = external
                    generation = 12
                }
                return Self.targetA
            },
            activate: { _ in true }, isTerminated: { _ in false },
            permissionGranted: { _ in true },
            pasteboardWrite: { text in
                board = PasteboardSnapshot(items: [["public.utf8-plain-text": Data(text.utf8)]])
                generation = 11
                return (before: 10, after: 11)
            },
            postEvent: { key, down, _ in
                if key == Self.cmd && down { commandWasPosted = true }
                if key == Self.v && down { didPostV = true }
            },
            sleepUs: { _ in }, nowMs: { 0 }, logEmit: { _, _ in },
            pasteboardSnapshot: { board },
            pasteboardRestore: { board = $0; generation += 1 },
            currentChangeCount: { generation }
        )
        engine.rememberTargetBeforeRecording()
        let result = await engine.paste("fixture")
        await engine.waitForPendingRestore()
        XCTAssertFalse(result)
        XCTAssertFalse(didPostV, "The final foreground query must not create an unchecked clipboard window")
        XCTAssertEqual(board, external)
    }
}

extension AutoPasteEngineTests {
    /// The no-target fallback keeps the same final boundary: a copy that
    /// arrives during the last foreground lookup is not pasted.
    func testExternalCopyDuringLastForegroundSampleWithoutATargetDoesNotPostV() async {
        let external = PasteboardSnapshot(items: [["fixture": Data("new copy".utf8)]])
        var board = PasteboardSnapshot(items: [["fixture": Data("old".utf8)]])
        var generation = 10
        var commandWasPosted = false
        var didPostV = false
        let engine = AutoPasteEngine(
            flagsState: { [] },
            frontmostAppInfo: {
                if commandWasPosted { board = external; generation = 12 }
                return Self.targetB
            },
            activate: { _ in true }, isTerminated: { _ in false }, permissionGranted: { _ in true },
            pasteboardWrite: { text in
                board = PasteboardSnapshot(items: [["public.utf8-plain-text": Data(text.utf8)]])
                generation = 11
                return (before: 10, after: 11)
            },
            postEvent: { key, down, _ in
                if key == Self.cmd && down { commandWasPosted = true }
                if key == Self.v && down { didPostV = true }
            },
            sleepUs: { _ in }, nowMs: { 0 }, logEmit: { _, _ in },
            pasteboardSnapshot: { board },
            pasteboardRestore: { board = $0; generation += 1 },
            currentChangeCount: { generation }
        )

        let result = await engine.paste("fixture")
        await engine.waitForPendingRestore()

        XCTAssertFalse(result)
        XCTAssertFalse(didPostV)
        XCTAssertEqual(board, external)
        XCTAssertEqual(engine.lastPasteRefusal, .clipboardChanged)
    }
}

// MARK: - Build-queue review of ticket 706


extension AutoPasteEngineTests {
    func testBuilder706OpeningHistoryMustNotRedirectParkedDictation() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()
        engine.rememberDropTarget() // Drop starts in A.
        env.frontmost = Self.targetB
        let initial = await engine.paste("retained fixture")
        XCTAssertFalse(initial)
        XCTAssertEqual(engine.lastPasteRefusal, .targetNotInFront)
        let parked = engine.lastPasteTarget // DropPasteRetry keeps the take's own target.
        engine.rememberTargetBeforeRecording() // The History open path captures B.
        XCTAssertEqual(parked, Self.targetA)
        // AppDelegate's Retry pastes the kept text to the kept target.
        let retry = await engine.paste("retained fixture", to: parked)
        await engine.waitForPendingRestore()
        XCTAssertFalse(retry)
        XCTAssertFalse(env.postedEvents.contains { $0.keyCode == Self.v && $0.down })
    }
}

// MARK: - Build-queue review of ticket 713


extension AutoPasteEngineTests {
    func testBuilder713QueuedPasteCannotBorrowOrOverwriteAnotherTakesRefusal() async throws {
        var generation = 0
        var now: UInt64 = 0
        var paused: CheckedContinuation<Void, Never>?
        let engine = AutoPasteEngine(
            flagsState: { [] }, frontmostAppInfo: { Self.targetB },
            activate: { _ in true }, isTerminated: { _ in false },
            permissionGranted: { _ in true },
            pasteboardWrite: { text in
                guard text != "second fixture" else { return nil }
                generation += 1
                return (before: generation - 1, after: generation)
            },
            postEvent: { _, _, _ in }, sleepUs: { now += UInt64($0) / 1_000 },
            asyncSleepMs: { milliseconds in
                now += milliseconds
                if milliseconds == UInt64(AutoPasteEngine.postWriteSettleMs), paused == nil {
                    await withCheckedContinuation { paused = $0 }
                }
            },
            nowMs: { now }, logEmit: { _, _ in }, currentChangeCount: { generation }
        )

        let first = Task { @MainActor in
            let pasted = await engine.paste("first fixture", to: Self.targetA)
            XCTAssertFalse(pasted)
            return DropPasteRetry.make(after: engine, text: "first fixture", rawTranscript: "first fixture", formatting: .plain)
        }
        while paused == nil { await Task.yield() }
        let second = Task { @MainActor in
            let pasted = await engine.paste("second fixture", to: Self.targetB)
            XCTAssertFalse(pasted)
            return DropPasteRetry.make(after: engine, text: "second fixture", rawTranscript: "second fixture", formatting: .plain)
        }
        for _ in 0..<20 { await Task.yield() }
        paused?.resume()
        let firstRefusal = await first.value
        let secondRefusal = await second.value
        XCTAssertEqual(firstRefusal?.refusal, .targetNotInFront)
        XCTAssertEqual(firstRefusal?.retry.target, Self.targetA, "The pending second take must not retarget the first")
        XCTAssertNil(secondRefusal, "The second failed write must not inherit the first refusal")
    }

    func testBuilder713ClosedLocalEditorDoesNotInheritAnEarlierClipboardRefusal() async {
        let env = makeRestoreEnv()
        let engine = env.makeEngine()
        engine.rememberDropTarget()
        env.frontmost = Self.targetB
        let first = await engine.paste("old external take")
        XCTAssertFalse(first)
        XCTAssertEqual(engine.lastPasteRefusal, .targetNotInFront)

        env.localEditorAccepts = false
        engine.rememberDropTarget()
        let second = await engine.paste("new local raw partial")
        XCTAssertFalse(second)
        XCTAssertTrue(engine.hasLocalDropTarget)
        XCTAssertNil(DropPasteRetry.make(after: engine, text: "new local raw partial",
                                         rawTranscript: "new local raw partial", formatting: .plain),
                     "The local-editor failure must take the local History path without an external paste Retry")
    }
}

extension AutoPasteEngineTests {
    private enum RecipientMode: CaseIterable { case live, missing, quit }

    /// A send-boundary fixture: global events are delivered to whatever
    /// app is in front at V-down. `onCountAfterCommand(i)` / `onFrontAfterCommand(i)`
    /// run on the i-th change-count / foreground query after Command-down.
    private func runBoundary(
        _ mode: RecipientMode,
        onCountAfterCommand: @escaping (Int, inout AutoPasteEngine.RememberedTarget?, inout Int) -> Void = { _, _, _ in },
        onFrontAfterCommand: @escaping (Int, inout AutoPasteEngine.RememberedTarget?, inout Int) -> Void = { _, _, _ in }
    ) async -> (result: Bool, deliveredTo: pid_t?, order: [String]) {
        var foreground: AutoPasteEngine.RememberedTarget? = Self.targetA
        var clipboard = PasteboardSnapshot(items: [])
        var generation = 10
        var cmdDown = false
        var counts = 0, fronts = 0
        var order: [String] = []
        var deliveredTo: pid_t?
        let engine = AutoPasteEngine(
            flagsState: { [] },
            frontmostAppInfo: {
                if cmdDown, deliveredTo == nil {
                    fronts += 1; order.append("front")
                    onFrontAfterCommand(fronts, &foreground, &generation)
                }
                return foreground
            },
            activate: { _ in true }, isTerminated: { _ in mode == .quit }, permissionGranted: { _ in true },
            pasteboardWrite: {
                clipboard = PasteboardSnapshot(items: [["public.utf8-plain-text": Data($0.utf8)]])
                generation += 1
                return (before: generation - 1, after: generation)
            },
            postEvent: { key, down, _ in
                if key == Self.cmd { cmdDown = down }
                if key == Self.v && down { deliveredTo = foreground?.pid; order.append("V") }
            },
            sleepUs: { _ in }, nowMs: { 0 }, logEmit: { _, _ in },
            pasteboardSnapshot: { clipboard },
            pasteboardRestore: { clipboard = $0; generation += 1 },
            currentChangeCount: {
                if cmdDown, deliveredTo == nil {
                    counts += 1; order.append("count")
                    onCountAfterCommand(counts, &foreground, &generation)
                }
                return generation
            }
        )
        if mode != .missing { engine.rememberDropTarget() }
        let result = await engine.paste("synthetic dictation")
        engine.flushPendingRestore()
        return (result, deliveredTo, order)
    }

    /// The fixed boundary order, which the accepted residual window is
    /// defined against: ownership, foreground, ownership, foreground (the
    /// recipient) last, then V-down.
    func testSendBoundaryChecksOwnershipThenRecipientLast() async {
        for mode in RecipientMode.allCases {
            let run = await runBoundary(mode)
            XCTAssertTrue(run.result, "\(mode)")
            XCTAssertEqual(run.order, ["count", "front", "count", "front", "V"], "\(mode)")
        }
    }

    /// Class of ticket 713 item 1: focus moves while the last ownership
    /// sample runs. The recipient sample after it catches it in every mode.
    func testFocusMovingDuringTheLastOwnershipSampleNeverDeliversToTheLaterApp() async {
        for mode in RecipientMode.allCases {
            let run = await runBoundary(mode, onCountAfterCommand: { index, foreground, _ in
                if index == 2 { foreground = Self.targetB }
            })
            XCTAssertFalse(run.result, "\(mode)")
            XCTAssertNil(run.deliveredTo, "\(mode): the later app never receives the dictation")
        }
    }

    /// Focus moving during the first ownership check, and a copy during the
    /// first foreground lookup, are caught by the check that follows.
    func testChangesDuringEarlierBoundaryChecksAreCaught() async {
        for mode in RecipientMode.allCases {
            let focus = await runBoundary(mode, onCountAfterCommand: { index, foreground, _ in
                if index == 1 { foreground = Self.targetB }
            })
            XCTAssertNil(focus.deliveredTo, "\(mode) focus")
            let copy = await runBoundary(mode, onFrontAfterCommand: { index, _, generation in
                if index == 1 { generation = 99 }
            })
            XCTAssertNil(copy.deliveredTo, "\(mode) copy")
            XCTAssertFalse(copy.result, "\(mode) copy")
        }
    }
}
