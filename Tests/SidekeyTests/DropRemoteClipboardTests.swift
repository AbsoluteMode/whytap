import AppKit
import XCTest
@testable import Sidekey

@MainActor
final class DropRemoteClipboardTests: XCTestCase {
    private let target = AutoPasteEngine.RememberedTarget(pid: 100, name: "Editor")
    private let board = NSPasteboard(name: .init("DropRemote-\(UUID().uuidString)"))
    private let provider = Provider()

    private final class Provider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
        private let lock = NSLock()
        private var reads = 0
        var count: Int { lock.withLock { reads } }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                        provideDataForType type: NSPasteboard.PasteboardType) {
            lock.withLock { reads += 1 }
            item.setData(Data("manual copy".utf8), forType: type)
        }
    }

    private func offerRemoteCopy(secondItem: Bool = false) {
        board.clearContents()
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.string, .png])
        let marked = secondItem ? NSPasteboardItem() : item
        marked.setData(Data(), forType: ClipboardWatcher.ExclusionMarker.remoteClipboard.pasteboardType)
        XCTAssertTrue(board.writeObjects(secondItem ? [item, marked] : [item]))
    }

    private func engine(
        foreground: (() -> AutoPasteEngine.RememberedTarget?)? = nil,
        settle: @escaping () -> Void = {},
        bundleID: String? = nil,
        browserFocus: @escaping (pid_t) -> (() -> Bool)? = { _ in { true } },
        flags: @escaping () -> CGEventFlags = { [] },
        unicode: @escaping AutoPasteEngine.DirectInsertFn = { _, _ in XCTFail("Unexpected Unicode input"); return false },
        insert: @escaping AutoPasteEngine.DirectInsertFn = { _, _ in XCTFail("Unexpected insert"); return false }
    ) -> AutoPasteEngine {
        AutoPasteEngine(
            flagsState: flags, frontmostAppInfo: foreground ?? { [target] in target },
            activate: { _ in XCTFail("Unexpected reactivation"); return false },
            isTerminated: { _ in false }, permissionGranted: { _ in true },
            pasteboardWrite: { _ in XCTFail("Overwrote remote copy"); return nil },
            richPasteboardWrite: { _ in XCTFail("Overwrote remote copy"); return nil },
            postEvent: { _, _, _ in XCTFail("Posted a key") }, sleepUs: { _ in },
            asyncSleepMs: { _ in settle() }, nowMs: { 0 }, logEmit: { _, _ in },
            pasteboardSnapshot: { [board] in Pasteboard.snapshot(of: board) },
            directInsert: insert, targetBundleID: { _ in bundleID }, browserFieldFocus: browserFocus, postUnicode: unicode,
            pasteboardRestore: { _ in XCTFail("Restored over remote copy") },
            currentChangeCount: { [board] in board.changeCount }
        )
    }

    func testRemoteEditUsesBoundAXWriterOnlyOnceEvenIfItsResultIsUncertain() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy(secondItem: true)
        let generation = board.changeCount
        for acknowledged in [true, false] {
            var steps: [String] = []
            let edit = AutoPasteEngine.EditSelection(
                prepare: { steps.append("prepare"); return true },
                isCurrent: { steps.append("check"); return true },
                insertDirect: { text in steps.append(text); return acknowledged },
                willPost: { steps.append("post") }
            )
            let result = await engine().pasteWithOutcome(" **важно**", formatting: .slack, to: target, editSelection: edit)
            XCTAssertEqual(result.pasted, acknowledged)
            XCTAssertEqual(steps, ["prepare", "check", "post", " важно"])
            XCTAssertNil(result.refusal)
            XCTAssertFalse(result.partialUnicode)
        }
        XCTAssertEqual(provider.count, 0)
        XCTAssertEqual(board.changeCount, generation)
    }

    func testRemoteEditRechecksSafetyAfterSelectionAndNeverReactivatesTarget() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        enum Stop: CaseIterable { case alreadyAway, moved, changed, modifier, flush }
        let other = AutoPasteEngine.RememberedTarget(pid: 200, name: "Other")
        for reason in Stop.allCases {
            var focus = reason == .alreadyAway ? other : target
            var flags: CGEventFlags = []
            let engine = engine(foreground: { focus }, flags: { flags })
            let edit = AutoPasteEngine.EditSelection(prepare: {
                switch reason {
                case .alreadyAway: XCTFail("No selection in background")
                case .moved: focus = other
                case .changed: break
                case .modifier: flags = .maskCommand
                case .flush: engine.flushPendingRestore()
                }
                return true
            }, isCurrent: { reason != .changed },
               insertDirect: { _ in XCTFail("Unsafe write"); return false },
               willPost: { XCTFail("An aborted edit must not be marked posted") })
            let result = await engine.pasteWithOutcome("changed", to: target, editSelection: edit)
            XCTAssertFalse(result.pasted)
            XCTAssertFalse(result.partialUnicode)
        }
        XCTAssertEqual(provider.count, 0)
    }

    func testRemoteEditAtStopUsesOneCorrectionWithoutReadingTheCopy() async throws {
        defer { board.releaseGlobally() }
        offerRemoteCopy(secondItem: true)
        let generation = board.changeCount
        let prefix = "Start "
        let suffix = " " + String(repeating: "а", count: 31)
        let original = prefix + "три" + suffix
        let updated = prefix + "пять" + suffix
        let speech = String(repeating: "я", count: 28)
        XCTAssertEqual(original.count, 41)
        XCTAssertEqual(updated.count, 42)
        var value = ""
        var selection = NSRange(location: 0, length: 0)
        var posts = [String]()
        let field = DropEditTarget.Field(selection: { selection }, count: { value.utf16.count },
            text: { (value as NSString).substring(with: $0) }, select: { selection = $0; return true },
            bounds: { _ in nil }, focused: { true })
        let start = try XCTUnwrap(DropEditTarget(recipient: target, field: field, text: original))
        value = original
        selection.location = value.utf16.count
        let engine = engine(bundleID: "com.openai.codex", unicode: { text, pid in
            XCTAssertEqual(pid, self.target.pid)
            XCTAssertEqual(selection, NSRange(location: prefix.utf16.count, length: 3))
            posts.append(text)
            value = (value as NSString).replacingCharacters(in: selection, with: text)
            selection = NSRange(location: selection.location + text.utf16.count, length: 0)
            return true
        })
        let session = DropEditSession(enabled: { true })
        defer { session.reset() }
        session.offer(start) { .init(route: DirectLLMRoute(endpoint: .openAI(apiKey: "test"), model: "test")) }
        session.begin(recipient: target, at: .now)
        var requests = 0
        let live = DropEditLive(session: session, engine: engine, turnID: UUID().uuidString, now: 0,
                                mode: { .fast }, isCurrent: { true }) { input, _, _ in
            requests += 1
            XCTAssertEqual(input.previous, original)
            return .init(action: .edit, text: updated, chunk: nil, formatting: .plain)
        }
        await live.finish(transcript: speech)
        await live.finish(transcript: speech)
        let closed = await session.closeRecording()
        let context = try XCTUnwrap(closed)
        let take = DropProcessingRetry(rawText: speech, targetApp: "Test", targetPID: target.pid, mode: .fast)
        let history = try SQLiteHistoryStore(path: ":memory:")
        let recorder = DropHistoryRecorder(store: history)
        XCTAssertNil(context.interruptedNotice(for: take, recorder: recorder))
        let verified = try XCTUnwrap(context.verifiedResult)
        XCTAssertEqual(verified.text, updated)
        XCTAssertTrue(context.recordOnce(take, result: verified, recorder: recorder))
        XCTAssertEqual(try history.latestDropEntries(limit: 3).map(\.formattedText), [updated])
        XCTAssertTrue(session.finishLive(context))
        XCTAssertEqual(value, updated)
        XCTAssertEqual(selection, NSRange(location: updated.utf16.count, length: 0))
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(posts, ["пять"])
        XCTAssertEqual(provider.count, 0)
        XCTAssertEqual(board.changeCount, generation)
    }

    func testRemoteUnicodePreflightNeverSelectsForUnsafeOrUnverifiableEdits() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        let engine = engine(bundleID: "com.openai.codex")
        let long = String(repeating: "я", count: 1254)
        var edit = AutoPasteEngine.EditSelection(
            prepare: { XCTFail("Do not select before preflight"); return false }, isCurrent: { true },
            acceptsPrefix: { _ in true }, insertDirect: { _ in XCTFail("No AX fallback"); return false },
            willPost: { XCTFail("Nothing may be sent") }
        )
        let unsafe = await engine.pasteWithOutcome(long, to: target, editSelection: edit)
        XCTAssertFalse(unsafe.pasted)
        edit.allowsChunkedInsertion = true
        let malformed = await engine.pasteWithOutcome("\nfirst", to: target, editSelection: edit)
        XCTAssertFalse(malformed.pasted)
        edit.acceptsPrefix = nil
        let unchecked = await engine.pasteWithOutcome(long, to: target, editSelection: edit)
        XCTAssertFalse(unchecked.pasted)
        XCTAssertEqual(provider.count, 0)
    }

    func testRemoteUnicodeSingleReplacementAndVerifiedAppendSignalOnePostingBoundary() async throws {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        let generation = board.changeCount
        for append in [false, true] {
            let text = append ? " " + String(repeating: "Привет 👋🏾!\n\n", count: 11) : "Пятница"
            let chunks = try XCTUnwrap(DropUnicodeInput.chunks(text))
            var sent = ""
            var attempts = 0
            var checks = 0
            let engine = engine(bundleID: "com.openai.codex", unicode: { chunk, pid in
                XCTAssertEqual(pid, self.target.pid)
                XCTAssertEqual(attempts, sent.isEmpty ? 0 : 1)
                XCTAssertEqual(sent, chunks.prefix(checks).joined())
                sent += chunk
                return true
            })
            var edit = AutoPasteEngine.EditSelection(
                prepare: { true }, isCurrent: { sent.isEmpty },
                willPost: { attempts += 1 }, allowsChunkedInsertion: append
            )
            if append {
                edit.acceptsPrefix = { prefix in
                    checks += 1
                    XCTAssertEqual(prefix, sent)
                    return true
                }
            }
            let result = await engine.pasteWithOutcome(text, to: target, editSelection: edit)
            XCTAssertTrue(result.pasted)
            XCTAssertFalse(result.partialUnicode)
            XCTAssertEqual(sent, text)
            XCTAssertEqual(checks, chunks.count - 1)
            XCTAssertEqual(attempts, 1)
        }
        XCTAssertEqual(board.changeCount, generation)
        XCTAssertEqual(provider.count, 0)
    }

    func testEditCanRetryWhenUnicodeEventCreationFailsBeforeFirstPost() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        let engine = engine(bundleID: "com.openai.codex", unicode: { _, _ in false })
        let edit = AutoPasteEngine.EditSelection(prepare: { true }, isCurrent: { true },
            willPost: { XCTFail("No key event was created") })
        let result = await engine.pasteWithOutcome("new", to: target, editSelection: edit)
        XCTAssertFalse(result.partialUnicode)
        XCTAssertFalse(result.pasted)
        XCTAssertEqual(provider.count, 0)
    }

    func testRemoteUnicodeNeverReplaysOrRedirectsPartialEditAfterPrefixCheck() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        enum Stop: CaseIterable { case changedField, moved, modifier, flush, cancel }
        for reason in Stop.allCases {
            var focus = target
            var flags: CGEventFlags = []
            var posts = 0
            let engine = engine(foreground: { focus }, bundleID: "com.openai.codex", flags: { flags },
                                unicode: { _, _ in posts += 1; return true })
            let edit = AutoPasteEngine.EditSelection(
                prepare: { true }, isCurrent: { posts == 0 },
                acceptsPrefix: { _ in
                    await Task.yield()
                    switch reason {
                    case .changedField: return false
                    case .moved: focus = .init(pid: 200, name: "Other")
                    case .modifier: flags = .maskShift
                    case .flush: engine.flushPendingRestore()
                    case .cancel: withUnsafeCurrentTask { $0?.cancel() }
                    }
                    return true
                },
                insertDirect: { _ in XCTFail("No fallback after a partial post"); return false },
                allowsChunkedInsertion: true
            )
            let result = await Task { @MainActor in
                await engine.pasteWithOutcome(String(repeating: "x", count: 80), to: self.target, editSelection: edit)
            }.value
            XCTAssertFalse(result.pasted)
            XCTAssertTrue(result.partialUnicode)
            XCTAssertNil(result.refusal)
            XCTAssertEqual(posts, 1)
        }
        XCTAssertEqual(provider.count, 0)
    }

    func testLocalEditSignalsAttemptImmediatelyBeforeVDownOnly() async {
        for valid in [false, true] {
            var steps: [String] = []
            let engine = AutoPasteEngine(
                flagsState: { [] }, frontmostAppInfo: { self.target }, activate: { _ in false },
                isTerminated: { _ in false }, permissionGranted: { _ in true },
                pasteboardWrite: { _ in (0, 1) },
                postEvent: { _, _, _ in XCTFail("Global key") },
                postEventToPid: { key, down, _, _ in steps.append("\(key)\(down ? "+" : "-")") },
                sleepUs: { _ in }, asyncSleepMs: { _ in }, nowMs: { 0 }, logEmit: { _, _ in },
                currentChangeCount: { 1 }, restoreTiming: .init(fallbackMs: 1)
            )
            let edit = AutoPasteEngine.EditSelection(
                prepare: { true }, isCurrent: { valid }, willPost: { steps.append("post") }
            )
            let result = await engine.pasteWithOutcome("Hi", to: target, editSelection: edit)
            XCTAssertEqual(result.pasted, valid)
            XCTAssertEqual(steps, valid ? ["55+", "post", "9+", "9-", "55-"] : ["55+", "55-"])
            await engine.waitForPendingRestore()
        }
    }

    func testRemoteCopyStaysUnreadAndAvailableForManualPaste() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        let generation = board.changeCount
        var inserted: [String] = []
        let engine = engine(insert: { text, pid in
            XCTAssertEqual(pid, self.target.pid)
            inserted.append(text)
            return true
        })
        let result = await engine.pasteWithOutcome("диктовка 👋", formatting: .plain, to: target)
        XCTAssertTrue(result.pasted)
        XCTAssertEqual(inserted, ["диктовка 👋"])
        engine.flushPendingRestore()
        XCTAssertEqual(board.changeCount, generation)
        XCTAssertEqual(provider.count, 0)
        XCTAssertEqual(board.string(forType: .string), "manual copy")
        XCTAssertGreaterThan(provider.count, 0)
    }

    func testDiaDoesNotTrustAnAcknowledgedAXWriteOrTouchRemoteCopy() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy(secondItem: true)
        let generation = board.changeCount
        var sent = ""
        var directWrites = 0
        let engine = engine(bundleID: "company.thebrowser.dia", unicode: { chunk, pid in
            XCTAssertEqual(pid, self.target.pid)
            sent += chunk
            return true
        }, insert: { _, _ in
            directWrites += 1
            return true // A browser can acknowledge AXSelectedText and leave the field empty.
        })
        let text = "Отправь обновлённый макет на проверку завтра. 👋"
        let outcome = await engine.pasteWithOutcome(text, to: target)
        XCTAssertTrue(outcome.pasted)
        XCTAssertEqual(sent, text)
        XCTAssertEqual(directWrites, 0)
        XCTAssertFalse(outcome.partialUnicode)
        XCTAssertEqual(board.changeCount, generation)
        XCTAssertEqual(provider.count, 0)
    }

    func testDiaRefusesMissingFieldAndStopsOnTabSwitchWithoutReplay() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        let text = String(repeating: "я", count: 46)
        let missing = engine(bundleID: "company.thebrowser.dia", browserFocus: { _ in nil })
        let blocked = await missing.pasteWithOutcome(text, to: target)
        XCTAssertEqual(blocked.refusal, .remoteClipboard)
        for afterFirst in [false, true] {
            var focused = true
            var posts = 0
            let e = engine(settle: { if !afterFirst { focused = false } },
                           bundleID: "company.thebrowser.dia", browserFocus: { pid in
                XCTAssertEqual(pid, self.target.pid)
                return { focused }
            }, unicode: { _, _ in
                posts += 1
                focused = false
                return true
            })
            let outcome = await e.pasteWithOutcome(text, to: target)
            XCTAssertFalse(outcome.pasted)
            XCTAssertEqual(posts, afterFirst ? 1 : 0)
            XCTAssertEqual(outcome.partialUnicode, afterFirst)
            XCTAssertEqual(outcome.refusal, afterFirst ? nil : .targetNotInFront)
        }
        XCTAssertEqual(provider.count, 0)
    }

    func testDiaEditPostsOnceAndDoesNotSelectForAnUnsafeLongReplacement() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        var writes = [String]()
        var selections = 0
        let engine = engine(bundleID: "company.thebrowser.dia", unicode: { chunk, pid in
            XCTAssertEqual(pid, self.target.pid)
            writes.append(chunk)
            return true
        })
        let edit = AutoPasteEngine.EditSelection(
            prepare: { selections += 1; return true }, isCurrent: { true },
            insertDirect: { _ in XCTFail("No AX write"); return false }
        )
        let short = await engine.pasteWithOutcome("В пятницу.", to: target, editSelection: edit)
        XCTAssertTrue(short.pasted)
        let long = await engine.pasteWithOutcome(String(repeating: "я", count: 33), to: target, editSelection: edit)
        XCTAssertFalse(long.pasted)
        XCTAssertFalse(long.partialUnicode)
        XCTAssertEqual(selections, 1)
        XCTAssertEqual(writes, ["В пятницу."])
        XCTAssertEqual(provider.count, 0)
    }

    func testChatGPTPostsOnlyUnicodeToOriginalProcessAndKeepsRemoteCopy() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        let generation = board.changeCount
        var sent: [String] = []
        let engine = engine(bundleID: "com.openai.codex", unicode: { text, pid in
            XCTAssertEqual(pid, self.target.pid)
            sent.append(text)
            return true
        })
        let text = String(repeating: "я", count: 32) + "\n\n" + String(repeating: "Привет 👩🏽‍💻! ", count: 15)
        let outcome = await engine.pasteWithOutcome(text, to: target)
        XCTAssertTrue(outcome.pasted)
        XCTAssertGreaterThan(sent.count, 1)
        XCTAssertEqual(sent.joined(), text)
        XCTAssertEqual(sent.flatMap { Array($0) }, Array(text))
        XCTAssertTrue(sent.allSatisfy { $0.utf16.count <= 32 && $0.first?.isNewline == false })
        engine.flushPendingRestore()
        XCTAssertEqual(board.changeCount, generation)
        XCTAssertEqual(provider.count, 0)
        XCTAssertEqual(board.string(forType: .string), "manual copy")
    }

    func testTasksHandoffChecksTheOriginalFieldBeforeEachRemoteClipboardWrite() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        let generation = board.changeCount
        for afterFirst in [false, true] {
            var sameField = true
            var destination = target
            destination.returnedField = .init { sameField }
            var posts = 0
            let engine = engine(
                settle: { if !afterFirst { sameField = false } },
                bundleID: afterFirst ? "com.openai.codex" : nil,
                unicode: { _, _ in
                    posts += 1
                    sameField = false
                    return true
                }
            )
            let text = String(repeating: "x", count: 80)
            let result = await engine.pasteWithOutcome(text, to: destination)
            XCTAssertFalse(result.pasted)
            XCTAssertEqual(result.partialUnicode, afterFirst)
            XCTAssertEqual(result.refusal, afterFirst ? nil : .fieldChanged)
            XCTAssertEqual(posts, afterFirst ? 1 : 0)
            if afterFirst {
                XCTAssertNil(DropPasteRetry.make(from: result, text: text, rawTranscript: text, formatting: .plain))
            }
        }
        XCTAssertEqual(provider.count, 0)
        XCTAssertEqual(board.changeCount, generation)
    }

    func testChatGPTStopsOnFocusChangeWithoutReplayingPrefix() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        var focus = target
        var posts = 0
        let engine = engine(foreground: { focus }, bundleID: "com.openai.codex", unicode: { _, _ in
            posts += 1
            focus = .init(pid: 200, name: "Other")
            return true
        })
        let text = String(repeating: "x", count: 80)
        let outcome = await engine.pasteWithOutcome(text, to: target)
        XCTAssertFalse(outcome.pasted)
        XCTAssertTrue(outcome.partialUnicode)
        XCTAssertNil(outcome.refusal)
        XCTAssertNil(DropPasteRetry.make(from: outcome, text: text, rawTranscript: text, formatting: .plain))
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(provider.count, 0)
    }

    func testPartialPostDuringManualRetryCannotBeReplayed() async throws {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        var modifiers: CGEventFlags = []
        var sent: [String] = []
        var rejectFirst = true
        let engine = engine(bundleID: "com.openai.codex", flags: { modifiers }, unicode: { text, _ in
            if rejectFirst { return false }
            sent.append(text)
            modifiers = .maskShift
            return true
        })
        let text = String(repeating: "Привет 👩🏽‍💻! ", count: 8)
        let first = await engine.pasteWithOutcome(text, to: target)
        XCTAssertFalse(first.partialUnicode)
        var retry = try XCTUnwrap(DropPasteRetry.make(
            from: first, text: text, rawTranscript: "raw words", formatting: .plain
        )).retry
        let store = try SQLiteHistoryStore(path: ":memory:")
        let recorder = DropHistoryRecorder(store: store)
        XCTAssertTrue(retry.recordHistoryIfNeeded(using: recorder, targetApp: target.name))
        let originalID = try XCTUnwrap(retry.historyID)
        rejectFirst = false
        let interrupted = await engine.pasteWithOutcome(retry.text, to: retry.target)
        XCTAssertTrue(interrupted.partialUnicode)
        XCTAssertNil(interrupted.refusal)
        XCTAssertEqual(sent, [try XCTUnwrap(DropUnicodeInput.chunks(text)?.first)])
        XCTAssertNil(DropPasteRetry.make(from: interrupted, text: text, rawTranscript: text, formatting: .plain))
        XCTAssertTrue(retry.recordHistoryIfNeeded(using: recorder, targetApp: target.name))
        let rows = try store.latestDropEntries(limit: 10)
        XCTAssertEqual(rows.map(\.formattedText), [text])
        XCTAssertEqual(rows.map(\.rawTranscript), ["raw words"])
        XCTAssertEqual(retry.historyID, originalID)
        XCTAssertEqual(rows.first?.id, originalID)
        XCTAssertEqual(provider.count, 0)

        // The serialized next take starts clean and can offer Retry again.
        modifiers = []
        rejectFirst = true
        let next = await engine.pasteWithOutcome("new", to: target)
        XCTAssertFalse(next.partialUnicode)
        XCTAssertEqual(next.refusal, .remoteClipboard)
    }

    func testChatGPTChecksModifiersAgainAfterFocusSettles() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        var modifiers: CGEventFlags = []
        let engine = engine(settle: { modifiers = .maskCommand }, bundleID: "com.openai.codex",
                            flags: { modifiers })
        let outcome = await engine.pasteWithOutcome("text", to: target)
        XCTAssertEqual(outcome.refusal, .remoteClipboard)
        XCTAssertEqual(provider.count, 0)
    }

    func testChatGPTChecksEntireTextBeforePostingAndOffersRetryOnFailure() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        var posts = 0
        let engine = engine(bundleID: "com.openai.codex", unicode: { _, _ in posts += 1; return false })
        let hugeGrapheme = "a" + String(repeating: "\u{301}", count: 32)
        for text in ["\nline", String(repeating: "x", count: 64) + hugeGrapheme] {
            let outcome = await engine.pasteWithOutcome(text, to: target)
            XCTAssertEqual(outcome.refusal, .remoteClipboard)
        }
        XCTAssertEqual(posts, 0)
        let failed = await engine.pasteWithOutcome("text", to: target)
        XCTAssertEqual(failed.refusal, .remoteClipboard)
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(provider.count, 0)
    }

    func testChatGPTStopsBetweenEventsOnFlush() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        weak var ref: AutoPasteEngine?
        var posts = 0
        let engine = engine(bundleID: "com.openai.codex", unicode: { _, _ in
            posts += 1
            ref?.flushPendingRestore()
            return true
        })
        ref = engine
        let stopped = await engine.pasteWithOutcome(String(repeating: "x", count: 80), to: target)
        XCTAssertFalse(stopped.pasted)
        XCTAssertNil(stopped.refusal)
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(provider.count, 0)
    }

    func testCheckAllItemTypesBeforeReadingAnyPayload() {
        defer { board.releaseGlobally() }
        offerRemoteCopy(secondItem: true)
        XCTAssertNil(Pasteboard.snapshot(of: board))
        XCTAssertEqual(provider.count, 0)
        board.clearContents()
        XCTAssertEqual(Pasteboard.snapshot(of: board)?.items, [])
        board.setString("local", forType: .string)
        XCTAssertEqual(Pasteboard.snapshot(of: board)?.items.first?[NSPasteboard.PasteboardType.string.rawValue], Data("local".utf8))
    }

    func testSelectionFallbackLeavesRemoteCopyAloneBeforeAndAfterCmdC() {
        defer { board.releaseGlobally() }
        for alreadyRemote in [true, false] {
            board.clearContents()
            board.setString("local", forType: .string)
            if alreadyRemote { offerRemoteCopy(secondItem: true) }
            var generation = board.changeCount
            var suppression: [Bool] = []
            var completed = false
            let env = SelectionFallback.Env(
                frontmostPID: { 100 }, canCopy: { _ in true },
                pasteboardSnapshot: { Pasteboard.snapshot(of: self.board) },
                canReadPasteboard: { Pasteboard.localItems(of: self.board) != nil },
                pasteboardRestore: { _ in XCTFail("Restored over remote copy") },
                setSuppressed: { suppression.append($0) },
                scheduleUnsuppress: { _, _ in XCTFail("Hid another owner’s copy") },
                postCmdC: { XCTAssertFalse(alreadyRemote) },
                sleepAfterPost: {
                    self.offerRemoteCopy(secondItem: true)
                    generation = self.board.changeCount
                },
                readPasteboardString: { XCTFail("Read remote copy"); return nil },
                currentChangeCount: { self.board.changeCount },
                suppressThrough: { _ in XCTFail("Suppressed unrelated copy") }, dispatcher: { $0() }
            )
            SelectionFallback.captureAsync(targetPID: 100, env: env) { result in
                completed = true
                XCTAssertNil(result)
            }
            XCTAssertTrue(completed)
            XCTAssertEqual(suppression, alreadyRemote ? [] : [true, false])
            XCTAssertEqual(board.changeCount, generation)
            XCTAssertEqual(provider.count, 0)
        }
    }

    func testShotDoesNotReadOrOverwriteRemoteCopy() async throws {
        defer { board.releaseGlobally() }
        offerRemoteCopy(secondItem: true)
        let generation = board.changeCount
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try XCTUnwrap(context.makeImage())
        let result = await ScreenshotTextCopy.perform(
            source: image, size: CGSize(width: 40, height: 20), annotations: [],
            crop: CGRect(x: 0, y: 0, width: 40, height: 20), pasteboard: board,
            recognize: { _ in "Recognized text" },
            write: { _, _ in XCTFail("Overwrote remote copy"); return false }, isCurrent: { true }
        )
        XCTAssertEqual(result, .failed)
        XCTAssertEqual(provider.count, 0)
        XCTAssertEqual(board.changeCount, generation)
    }

    func testUnsupportedEditorKeepsOriginalTakeAndTargetForRetry() async throws {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        let markdown = "**Hello**"
        var attempts = 0
        let engine = engine(insert: { text, _ in
            attempts += 1
            XCTAssertEqual(text, SmartRichTextPaste.make(markdown)?.plainText)
            return false
        })
        let outcome = await engine.pasteWithOutcome(markdown, formatting: .slack, to: target)
        let retry = try XCTUnwrap(DropPasteRetry.make(
            from: outcome, text: markdown, rawTranscript: "Hello", formatting: .slack
        ))
        XCTAssertEqual(retry.refusal, .remoteClipboard)
        XCTAssertEqual(retry.retry.text, markdown)
        XCTAssertEqual(retry.retry.target, target)
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(provider.count, 0)
    }

    func testLostFocusAndQuitPreventDirectInsertion() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        var focus = target
        let lost = engine(foreground: { focus }, settle: { focus = .init(pid: 200, name: "Other") })
        let outcome = await lost.pasteWithOutcome("text", to: target)
        XCTAssertEqual(outcome.refusal, .targetNotInFront)
        weak var ref: AutoPasteEngine?
        let quitting = engine(settle: { ref?.flushPendingRestore() })
        ref = quitting
        let stopped = await quitting.pasteWithOutcome("text", to: target)
        XCTAssertFalse(stopped.pasted)
        XCTAssertNil(stopped.refusal)
        XCTAssertEqual(provider.count, 0)
    }

    func testNoTargetDoesNotRedirectToFrontmostApp() async {
        defer { board.releaseGlobally() }
        offerRemoteCopy()
        let outcome = await engine().pasteWithOutcome("text", to: nil)
        XCTAssertEqual(outcome.refusal, .targetNotInFront)
        XCTAssertEqual(provider.count, 0)
    }

    func testRemoteCopyArrivingDuringSnapshotStopsTheWrite() async {
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("local", forType: .string)
        let engine = AutoPasteEngine(
            flagsState: { [] }, frontmostAppInfo: { [target] in target }, activate: { _ in true },
            isTerminated: { _ in false }, permissionGranted: { _ in true },
            pasteboardWrite: { _ in XCTFail("Overwrote newer copy"); return nil },
            postEvent: { _, _, _ in XCTFail("Posted a key") }, sleepUs: { _ in },
            nowMs: { 0 }, logEmit: { _, _ in },
            pasteboardSnapshot: {
                let snapshot = Pasteboard.snapshot(of: self.board)
                self.offerRemoteCopy()
                return snapshot
            },
            currentChangeCount: { [board] in board.changeCount }
        )
        let outcome = await engine.pasteWithOutcome("text", to: target)
        XCTAssertEqual(outcome.refusal, .clipboardChanged)
        XCTAssertEqual(provider.count, 0)
    }

    func testNewRemoteCopyDuringPendingRestoreIsNeverReadOrReplaced() async {
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("local", forType: .string)
        let reads = PasteboardReadMonitor()
        let engine = AutoPasteEngine(
            flagsState: { [] }, frontmostAppInfo: { [target] in target }, activate: { _ in true },
            isTerminated: { _ in false }, permissionGranted: { _ in true },
            pasteboardWrite: { [board] in AutoPasteEngine.writePromisedText($0, to: board, reads: reads) },
            postEvent: { _, _, _ in }, sleepUs: { _ in }, nowMs: { 0 }, logEmit: { _, _ in },
            pasteboardSnapshot: { [board] in Pasteboard.snapshot(of: board) },
            pasteboardRestore: { _ in XCTFail("Replaced a newer copy") },
            currentChangeCount: { [board] in board.changeCount }, readMonitor: reads
        )
        let pasted = await engine.paste("local dictation", to: target)
        XCTAssertTrue(pasted)
        offerRemoteCopy()
        let generation = board.changeCount
        engine.flushPendingRestore()
        XCTAssertEqual(provider.count, 0)
        XCTAssertEqual(board.changeCount, generation)
    }
}
