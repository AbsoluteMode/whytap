import AppKit
import ApplicationServices
import SwiftUI
import XCTest
@testable import Sidekey

/// From a paste to a saved word: the user edits dictated text, sends it, gets
/// a question beside Edge and answers it.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
@MainActor
final class AdaptiveDictationTests: XCTestCase {
    private final class FakeField: AdaptiveFieldAccess {
        final class Watch: AdaptiveFieldWatch { func cancel() {} }
        var monitorAvailable = true
        var send: (@MainActor (AdaptiveSendGesture) -> Void)?
        var length: Int?
        func countAfterSend(_ handle: AdaptiveFieldHandle, gesture: AdaptiveSendGesture?) -> Int? { length }
        var capturable = true
        var focused = true
        /// What the field holds at each read; the last value repeats, nil is unreadable.
        var reads: [String?] = [] { didSet { position = 0 } }
        var caret: Int?
        private var position = 0
        private(set) var readCount = 0
        private(set) var captures = 0
        private(set) var onChange: (@MainActor (AdaptiveFieldChange) -> Void)?
        var onSubscribe: (() -> Void)?
        var needsExposure = false
        private(set) var exposed = 0
        private(set) var released = 0

        func capture(pid: pid_t) -> AdaptiveFieldHandle? {
            captures += 1
            onChange = nil
            return capturable ? AdaptiveFieldHandle(pid: pid, element: AXUIElementCreateApplication(pid)) : nil
        }
        var pendingFocusChecks = 0
        func pasteFocus(_ handle: AdaptiveFieldHandle) -> AdaptivePasteFocus {
            guard focused else { return .lost }
            guard pendingFocusChecks > 0 else { return .confirmed }
            pendingFocusChecks -= 1
            return .pending
        }
        func read(_ handle: AdaptiveFieldHandle) -> AdaptiveFieldRead {
            readCount += 1
            guard focused else { return .focusLeft }
            guard !reads.isEmpty else { return .unreadable }
            defer { position = min(position + 1, reads.count - 1) }
            return reads[position].map { .text($0, caret: caret) } ?? .unreadable
        }
        func watch(_ handle: AdaptiveFieldHandle,
                   onChange: @escaping @MainActor (AdaptiveFieldChange) -> Void) -> AdaptiveFieldWatch? {
            onSubscribe?()
            self.onChange = onChange
            return Watch()
        }
        func exposeFields(pid: pid_t) -> AdaptiveAccessibilityLease? {
            guard needsExposure else { return nil }
            exposed += 1
            return AdaptiveAccessibilityLease(pid: pid) { [unowned self] in released += 1 }
        }
    }

    private struct Lexicon: AdaptiveLexicon {
        func isKnownWord(_ word: String) -> Bool { !["супабейс", "клод", "supabase", "claude"].contains(word.lowercased()) }
    }

    /// Work the feature asked to run later, run by the test.
    private final class Later {
        struct Item { let seconds: TimeInterval; let work: @MainActor () -> Void }
        var items: [Int: Item] = [:]
        var next = 0
        @MainActor func run(_ seconds: TimeInterval) {
            for (id, item) in items.sorted(by: { $0.key < $1.key }) where item.seconds == seconds {
                items[id] = nil
                item.work()
            }
        }
    }

    private var suite = ""
    private var defaults: UserDefaults!
    private var field: FakeField!
    private var later: Later!
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var free = true

    override func setUp() async throws {
        suite = "adaptive.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        field = FakeField()
        later = Later()
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func makeFeature() -> AdaptiveDictation {
        let feature = AdaptiveDictation(dependencies: .init(
            defaults: defaults, vocabulary: VocabularyCache(defaults: defaults),
            watcher: .init(fields: field, sleep: { [unowned self] seconds in
                now += seconds
                await Task.yield()
            }, clock: { [unowned self] in now.timeIntervalSince1970 }, watchSend: { [unowned self] pid, callback in
                XCTAssertEqual(pid, 42)
                guard field.monitorAvailable else { return nil }
                field.send = callback
                return { [weak field] in field?.send = nil }
            }),
            lexicon: { _ in Lexicon() }, now: { [unowned self] in now },
            after: { [unowned self] seconds, work in
                let id = later.next
                later.next += 1
                later.items[id] = .init(seconds: seconds, work: work)
                return { [weak later] in later?.items[id] = nil }
            }))
        feature.canAsk = { [unowned self] in free }
        feature.mustYield = { [unowned self] in !free }
        return feature
    }

    private func waitForPaste(_ feature: AdaptiveDictation) async {
        for _ in 0..<200 where feature.isWatching && field.onChange == nil { await Task.yield() }
        if feature.isWatching { XCTAssertNotNil(field.onChange) }
    }

    /// Dictated, edited to `sent` and sent: the field empties.
    private func dictate(_ feature: AdaptiveDictation, _ pasted: String, _ sent: String,
                         account: ProviderAccount? = .deepgram, fired: DropWords.Fired = .init()) async {
        field.reads = [pasted]
        feature.takeStarted(targetPID: 42)
        let handle = feature.capture(pid: 42)
        feature.delivered(AdaptiveTake(pasted: pasted, raw: pasted, mode: .fast, translated: false,
                                       firedReplacements: fired.replacements, firedFillers: fired.fillers,
                                       speechAccount: account), handle: handle)
        await waitForPaste(feature)
        field.reads = [sent, ""]
        field.send?(.enter)
        for _ in 0..<200 where feature.isWatching { await Task.yield() }
        XCTAssertFalse(feature.isWatching)
        later.run(AdaptiveDictation.settleSeconds)
    }

    private var fillers: FillerTermsStore { FillerTermsStore(defaults: defaults) }
    private var rules: [DropReplacement] { DropReplacementStore(defaults: defaults).replacements() }
    private var vocabulary: [String] { VocabularyCache(defaults: defaults).terms }

    // MARK: - The three offers

    func testAWordDeletedTwiceIsOfferedForFillerAndAYesCutsItFromTheNextTake() async {
        let feature = makeFeature()
        await dictate(feature, "Короче, я приду завтра", "Я приду завтра")
        XCTAssertNil(feature.question)
        await dictate(feature, "Завтра, короче, едем проверить", "Завтра, едем проверить")
        XCTAssertEqual(feature.question, .fillerAdd(term: "короче", setOff: true))
        XCTAssertEqual(fillers.terms(), [], "nothing is saved without a Yes")
        feature.answer(true)
        XCTAssertEqual(fillers.betweenPauses(), ["короче"])
        XCTAssertEqual(feature.saved, .fillerAdd(term: "короче", setOff: true))
        var fired = DropWords.Fired()
        XCTAssertEqual(DropWords.current(defaults).apply("Короче, сделай текст короче", fired: &fired), "Сделай текст короче")
        XCTAssertEqual(fired.fillers, ["короче"])
    }

    func testAMisheardNameIsOfferedForVocab() async {
        let feature = makeFeature()
        await dictate(feature, "Открой супабейс сейчас", "Открой Supabase сейчас")
        await dictate(feature, "Проверь супабейс ещё раз", "Проверь Supabase ещё раз")
        XCTAssertEqual(feature.question, .vocabAdd(term: "Supabase"))
        feature.answer(true)
        XCTAssertEqual(vocabulary, ["Supabase"])
        feature.undo()
        XCTAssertEqual(vocabulary, [])
        XCTAssertNil(feature.saved)
    }

    func testVocabGroupsByTargetThenReplaceNeedsThreeNewEditsOfOnePair() async {
        let feature = makeFeature()
        await dictate(feature, "Cloud.", "satorama", account: .thisMac)
        XCTAssertNil(feature.question)
        await dictate(feature, "Try storm XR", "Try satorama XR", account: .thisMac)
        XCTAssertEqual(feature.question, .vocabAdd(term: "satorama"))
        XCTAssertTrue(vocabulary.isEmpty)
        XCTAssertTrue(rules.isEmpty)
        feature.answer(true)
        later.run(AdaptiveDictation.savedSeconds)
        XCTAssertEqual(vocabulary, ["satorama"])
        for _ in 0..<2 {
            await dictate(feature, "Read storm", "Read satorama", account: .thisMac)
            XCTAssertNil(feature.question)
        }
        await dictate(feature, "Cloud", "satorama", account: .thisMac)
        XCTAssertNil(feature.question)
        await dictate(feature, "Use storm XR", "Use satorama XR", account: .thisMac)
        let rule = DropReplacement(heard: "storm", wanted: "satorama")
        XCTAssertEqual(feature.question, .replaceAdd(rule))
        XCTAssertTrue(rules.isEmpty)
        feature.answer(true)
        var fired = DropWords.Fired()
        XCTAssertEqual(DropWords.current(defaults).apply("Try storm XR", fired: &fired), "Try satorama XR")
        feature.undo()
        XCTAssertTrue(rules.isEmpty)
        XCTAssertEqual(vocabulary, ["satorama"])
    }

    func testAWordHeardWrongDespiteVocabIsOfferedForReplaceAndTheRuleWorks() async {
        VocabularyCache(defaults: defaults).add("Claude")
        let feature = makeFeature()
        for text in ["Спроси клод об этом", "Открой клод сейчас", "Пусть клод проверит"] {
            XCTAssertNil(feature.question)
            await dictate(feature, text, text.replacingOccurrences(of: "клод", with: "Claude"))
        }
        let rule = DropReplacement(heard: "клод", wanted: "Claude")
        XCTAssertEqual(feature.question, .replaceAdd(rule))
        feature.answer(true)
        XCTAssertEqual(rules, [rule])
        var fired = DropWords.Fired()
        XCTAssertEqual(DropWords.current(defaults).apply("Спроси клод", fired: &fired), "Спроси Claude")
        XCTAssertEqual(fired.replacements, [rule])
    }

    // MARK: - Answers

    func testExpiredVocabOfferRestartsTheTargetCountAcrossSources() async {
        let feature = makeFeature()
        await dictate(feature, "Stone", "satorama")
        await dictate(feature, "Wind", "satorama")
        XCTAssertEqual(feature.question, .vocabAdd(term: "satorama"))
        later.run(AdaptiveDictation.questionSeconds)
        await dictate(feature, "Stone", "satorama")
        XCTAssertNil(feature.question)
        await dictate(feature, "Rain", "satorama")
        XCTAssertEqual(feature.question, .vocabAdd(term: "satorama"))
        feature.answer(false)
        await dictate(feature, "Light", "satorama")
        await dictate(feature, "Fog", "satorama")
        XCTAssertNil(feature.question)
        XCTAssertTrue(vocabulary.isEmpty)
        XCTAssertTrue(rules.isEmpty)
    }

    func testAThirdCorrectionDoesNotQueueTheSameQuestionBehindItself() async {
        let feature = makeFeature()
        for _ in 0..<3 { await dictate(feature, "Storm", "satorama") }
        XCTAssertEqual(feature.question, .vocabAdd(term: "satorama"))
        feature.answer(false)
        later.run(1)
        XCTAssertNil(feature.question)
        XCTAssertTrue(vocabulary.isEmpty)
        for _ in 0..<4 { await dictate(feature, "Storm", "satorama") }
        XCTAssertNil(feature.question)
        XCTAssertTrue(rules.isEmpty)
    }

    func testAcceptingVocabDuringAnExistingDraftCannotCountThatDraftTowardReplace() async {
        let feature = makeFeature()
        for _ in 0..<2 { await dictate(feature, "супабейс", "Supabase") }
        await editDraft(feature)
        feature.answer(true)
        XCTAssertEqual(vocabulary, ["Supabase"])
        field.send?(.enter)
        blank()
        blank(after: 0.09)
        later.run(AdaptiveDictation.savedSeconds)
        for _ in 0..<2 {
            await dictate(feature, "супабейс", "Supabase")
            XCTAssertNil(feature.question)
        }
        await dictate(feature, "супабейс", "Supabase")
        XCTAssertEqual(feature.question, .replaceAdd(.init(heard: "супабейс", wanted: "Supabase")))
    }

    func testNoIsForeverSilenceIsNot() async {
        let feature = makeFeature()
        for _ in 0..<2 { await dictate(feature, "Это типа готово уже", "Это готово уже") }
        XCTAssertNotNil(feature.question)
        later.run(AdaptiveDictation.questionSeconds)
        XCTAssertNil(feature.question, "it leaves by itself")
        await dictate(feature, "Это типа готово уже", "Это готово уже")
        XCTAssertNil(feature.question, "counted from the start again")
        await dictate(feature, "Это типа готово уже", "Это готово уже")
        XCTAssertNotNil(feature.question)
        feature.answer(false)
        for _ in 0..<5 { await dictate(feature, "Это типа готово уже", "Это готово уже") }
        XCTAssertNil(feature.question)
        XCTAssertEqual(fillers.terms(), [])
    }

    func testThePointerHoldsTheQuestion() async {
        let feature = makeFeature()
        for _ in 0..<2 { await dictate(feature, "Это типа готово уже", "Это готово уже") }
        feature.isPointed = { true }
        later.run(AdaptiveDictation.questionSeconds)
        XCTAssertNotNil(feature.question)
        feature.isPointed = { false }
        later.run(AdaptiveDictation.questionSeconds)
        XCTAssertNil(feature.question)
    }

    func testTheQuestionWaitsForABusyIslandAndStepsBackForIt() async {
        let feature = makeFeature()
        free = false
        for _ in 0..<2 { await dictate(feature, "Это типа готово уже", "Это готово уже") }
        XCTAssertNil(feature.question)
        free = true
        later.run(1)
        XCTAssertNotNil(feature.question)
        free = false
        feature.islandChanged()
        XCTAssertNil(feature.question, "the next take owns the island")
        free = true
        later.run(1)
        XCTAssertNotNil(feature.question)
        free = false
        feature.islandChanged()
        now += AdaptiveDictation.waitSeconds + 1
        free = true
        later.run(1)
        XCTAssertNil(feature.question, "too late to ask")
    }

    func testUndoGivesBackAFillerThatWasCutBetweenPauses() async {
        fillers.add("типа", betweenPauses: true)
        let feature = makeFeature()
        for _ in 0..<2 { await dictate(feature, "Это типа готово уже", "Это готово уже") }
        XCTAssertEqual(feature.question, .fillerAdd(term: "типа", setOff: false))
        feature.answer(true)
        XCTAssertEqual(fillers.everywhere(), ["типа"])
        XCTAssertEqual(fillers.betweenPauses(), [])
        feature.undo()
        XCTAssertEqual(fillers.everywhere(), [])
        XCTAssertEqual(fillers.betweenPauses(), ["типа"])
    }

    // MARK: - Watching

    /// Synchronous events let the test control the ordering of Accessibility
    /// notifications, global send gestures and clock ticks.
    private func startDraft(_ feature: AdaptiveDictation) {
        let pasted = "Open супабейс today"
        field.focused = true
        field.reads = [pasted, "Open Supabase today"]
        feature.takeStarted(targetPID: 42)
        feature.delivered(AdaptiveTake(pasted: pasted, raw: pasted, mode: .fast, translated: false,
                                       firedReplacements: [], firedFillers: [], speechAccount: .deepgram),
                          handle: feature.capture(pid: 42))
        XCTAssertNil(field.onChange)
    }

    private func editDraft(_ feature: AdaptiveDictation) async {
        startDraft(feature)
        await waitForPaste(feature)
        field.onChange?(.value)
        XCTAssertEqual(feature.isWatching, field.monitorAvailable)
    }

    private func blank(after delay: Double = 0) {
        now += delay
        field.reads = [""]
        field.onChange?(.value)
    }

    func testUnsentDraftsNeverReachTheLedger() async {
        let feature = makeFeature()
        for reason in ["clear", "focus", "removed", "timeout", "new take", "unreadable", "disabled"] {
            await editDraft(feature)
            switch reason {
            case "clear": blank(); blank(after: 0.13)
            case "focus": field.focused = false; field.onChange?(.focusLeft)
            case "removed": field.onChange?(.removed)
            case "timeout": now += 120; field.onChange?(.value)
            case "new take": feature.takeStarted(targetPID: 42)
            case "unreadable": field.reads = [nil]; field.onChange?(.value)
            default: feature.setEnabled(false)
            }
            XCTAssertFalse(feature.isWatching, reason)
            XCTAssertNil(field.send, reason)
            XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key), reason)
        }
    }

    func testNoEventMonitorDoesNotObserveDrafts() async {
        let feature = makeFeature()
        field.monitorAvailable = false
        await editDraft(feature)
        XCTAssertEqual(field.readCount, 0)
        XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key))
    }

    func testEnterNeedsTwoBlankReadsSeparatedByAtLeast80Milliseconds() async {
        let feature = makeFeature()
        await editDraft(feature)
        field.send?(.enter)
        blank()
        blank(after: 0.07)
        XCTAssertTrue(feature.isWatching)
        XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key))
        blank(after: 0.02)
        XCTAssertFalse(feature.isWatching)
        XCTAssertNotNil(defaults.data(forKey: AdaptiveDictationLedger.key))
    }

    func testClearCanArriveJustBeforeTheSendEvent() async {
        let feature = makeFeature()
        await editDraft(feature)
        blank()
        now += 0.09
        field.send?(.sendButton)
        XCTAssertFalse(feature.isWatching)
        XCTAssertNotNil(defaults.data(forKey: AdaptiveDictationLedger.key))
    }

    private func startWord(_ feature: AdaptiveDictation, fieldText: String = "супабейс.") async {
        let pasted = "супабейс."
        field.focused = true
        field.reads = [fieldText]
        feature.takeStarted(targetPID: 42)
        feature.delivered(AdaptiveTake(pasted: pasted, raw: pasted, mode: .fast, translated: false,
                                       firedReplacements: [], firedFillers: [], speechAccount: .deepgram),
                          handle: feature.capture(pid: 42))
        await waitForPaste(feature)
        XCTAssertTrue(feature.isWatching)
    }

    func testDeletingTheOnlyWordThenRetypingItStillNeedsAFreshSubmission() async {
        let feature = makeFeature()
        for notifications in [true, false] {
            await startWord(feature)
            if notifications {
                blank()
                blank(after: 0.4)
                field.reads = ["S"]
                field.onChange?(.value)
                now += 2 // Only the start of the replacement must be prompt.
                field.reads = ["Supabase"]
            } else {
                // No AX changes: three settling polls see an empty field and the
                // gesture is the first time we can read the completed word.
                let reads = field.readCount
                field.reads = ["", "", "", "S"]
                for _ in 0..<200 where feature.isWatching && field.readCount < reads + 4 { await Task.yield() }
                XCTAssertGreaterThanOrEqual(field.readCount, reads + 4)
                field.reads = ["Supabase"]
            }
            XCTAssertTrue(feature.isWatching)
            field.send?(.enter)
            blank()
            XCTAssertTrue(feature.isWatching)
            blank(after: 0.09)
            XCTAssertFalse(feature.isWatching)
            later.run(AdaptiveDictation.settleSeconds)
            XCTAssertEqual(feature.question, notifications ? nil : .vocabAdd(term: "Supabase"))
        }
    }

    func testDeletingOnlyTheWordCanLeavePunctuationButThatIsNeverProofOfSend() async {
        let feature = makeFeature()
        await startWord(feature)
        field.reads = ["."]
        field.onChange?(.value)
        now += 0.25
        field.send?(.enter)
        XCTAssertFalse(feature.isWatching)
        XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key))

        for _ in 0..<2 {
            await startWord(feature)
            field.reads = [".", "S.", "Supabase."]
            field.onChange?(.value)
            now += 0.25
            field.onChange?(.value)
            field.send?(.enter)
            blank()
            blank(after: 0.09)
            later.run(AdaptiveDictation.settleSeconds)
        }
        XCTAssertEqual(feature.question, .vocabAdd(term: "Supabase"))
    }

    func testPastedWordCanBeRetypedBetweenUnchangedDraftWords() async {
        let feature = makeFeature()
        for _ in 0..<2 {
            await startWord(feature, fieldText: "Try супабейс. Later")
            field.reads = ["Try . Later", "Try Supabase. Later"]
            field.onChange?(.value)
            now += 0.25
            field.send?(.enter)
            blank()
            blank(after: 0.09)
            later.run(AdaptiveDictation.settleSeconds)
        }
        XCTAssertEqual(feature.question, .vocabAdd(term: "Supabase"))
    }

    func testClearingTheRemainingDraftCannotResumeAWordCorrection() async {
        let feature = makeFeature()
        await startWord(feature, fieldText: "Try супабейс. Later")
        field.reads = ["Try . Later"]
        field.onChange?(.value)
        blank()
        XCTAssertFalse(feature.isWatching)
        XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key))
    }

    func testADeletedWordCannotBridgeASendALateDraftOrAnotherField() async {
        let feature = makeFeature()
        for reason in ["empty", "late word", "late send", "sent", "old text", "new sentence", "focus"] {
            await startWord(feature, fieldText: reason == "old text" ? "Draft супабейс." : "супабейс.")
            if reason == "sent" { field.send?(.enter) }
            blank()
            switch reason {
            case "empty": blank(after: AdaptiveTakeWatcher.retypeWindow + 0.1)
            case "late send": now += 0.25; field.send?(.enter)
            case "focus": field.focused = false; field.onChange?(.focusLeft)
            default:
                if reason == "late word" { now += AdaptiveTakeWatcher.retypeWindow + 0.1 }
                field.reads = ["Other", "Other message"]
                field.onChange?(.value)
                if reason == "new sentence" { field.onChange?(.value) }
            }
            XCTAssertFalse(feature.isWatching, reason)
            XCTAssertNil(field.send, reason)
            XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key), reason)
        }
    }

    func testStaleSendEditsAfterEnterAndTransientClearsAreDiscarded() async {
        let feature = makeFeature()
        for reason in ["late gesture", "expired", "edited", "restored", "focus", "never cleared"] {
            await editDraft(feature)
            if reason == "late gesture" {
                blank()
                now += 0.13
                field.send?(.enter)
            } else {
                field.send?(.enter)
                switch reason {
                case "expired": now += 1.51
                case "edited": field.reads = ["Open Supabase today."]; field.onChange?(.value)
                case "restored": blank(); field.reads = ["Open Supabase today"]; field.onChange?(.value)
                case "focus": field.focused = false; field.length = nil; field.onChange?(.focusLeft)
                default: feature.takeStarted(targetPID: 42)
                }
                blank()
                blank(after: 0.13)
            }
            XCTAssertFalse(feature.isWatching, reason)
            XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key), reason)
        }
    }

    func testNoOpEditAndReturnThatBlursTheEditorStillOfferVocab() async {
        let feature = makeFeature()
        startDraft(feature)
        await waitForPaste(feature)
        feature.takeStarted(targetPID: 42, editingDraft: true)
        field.reads = ["Open супабейс today"]
        now += 2
        field.onChange?(.value)
        feature.editFinished(unchanged: true)
        field.reads = ["Open Supabase today"]
        field.send?(.enter)
        blank()
        blank(after: 0.09)
        later.run(AdaptiveDictation.settleSeconds)
        XCTAssertNotNil(defaults.data(forKey: AdaptiveDictationLedger.key))
        XCTAssertNil(feature.question)

        await editDraft(feature)
        field.send?(.enter)
        field.focused = false
        field.length = 0
        field.onChange?(.focusLeft)
        let reads = field.readCount
        XCTAssertTrue(feature.isWatching)
        now += 0.09
        field.onChange?(.value)
        XCTAssertEqual(field.readCount, reads)
        XCTAssertFalse(feature.isWatching)
        later.run(AdaptiveDictation.settleSeconds)
        XCTAssertEqual(feature.question, .vocabAdd(term: "Supabase"))
    }

    func testOnlyAnUntouchedEditOfTheSameDraftCanResume() async {
        let feature = makeFeature()
        for reason in ["different app", "changed", "silent change", "posted", "cleared", "focus", "send", "timeout", "failed"] {
            await editDraft(feature)
            feature.takeStarted(targetPID: reason == "different app" ? 43 : 42, editingDraft: true)
            switch reason {
            case "changed": field.reads = ["Open another draft"]; field.onChange?(.value)
            case "silent change": field.reads = ["Open another draft"]
            case "cleared": blank()
            case "focus": field.focused = false; field.onChange?(.focusLeft)
            case "send": field.send?(.enter)
            case "timeout": now += 120; field.onChange?(.value)
            case "failed": feature.notDelivered()
            default: break
            }
            feature.editFinished(unchanged: reason != "posted")
            XCTAssertFalse(feature.isWatching, reason)
            field.send?(.enter)
            blank()
            blank(after: 0.09)
            XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key), reason)
        }
    }

    func testBlurredReturnCanArriveBeforeOrAfterTheFirstZeroCount() async {
        for order in ["enter", "together", "before clear", "zero", "focused zero"] {
            let feature = makeFeature()
            await editDraft(feature)
            if order == "enter" { field.send?(.enter) }
            if order == "focused zero" { blank() }
            field.focused = false
            let delayedClear = order == "enter" || order == "before clear"
            field.length = delayedClear ? "Open Supabase today".utf16.count : 0
            if order == "together" || order == "before clear" {
                field.send?(.enter)
            } else { field.onChange?(.focusLeft) }
            if delayedClear { field.length = 0; field.onChange?(.value) }
            now += 0.05
            if order == "zero" || order == "focused zero" { field.send?(.enter) }
            XCTAssertTrue(feature.isWatching, order)
            XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key), order)
            now += 0.04
            field.onChange?(.value)
            XCTAssertFalse(feature.isWatching, order)
            XCTAssertNotNil(defaults.data(forKey: AdaptiveDictationLedger.key), order)
            feature.stop()
            defaults.removeObject(forKey: AdaptiveDictationLedger.key)
        }
    }

    func testBlurDoesNotProveReturnOrAFinalClear() async {
        let feature = makeFeature()
        for reason in ["no gesture", "late", "in another field", "changed count", "missing count", "restored", "expired"] {
            await editDraft(feature)
            if ["changed count", "missing count", "restored", "expired"].contains(reason) { field.send?(.enter) }
            field.focused = false
            field.length = reason == "in another field" ? "Open Supabase today".utf16.count : 0
            if reason == "changed count" { field.length = 1 }
            if reason == "expired" { now += 1.51 }
            field.onChange?(.focusLeft)
            now += 0.13
            if reason == "late" || reason == "in another field" { field.send?(.enter) }
            if reason == "missing count" { field.length = nil }
            if reason == "restored" { field.length = "Open Supabase today".utf16.count }
            field.onChange?(.value)
            XCTAssertFalse(feature.isWatching, reason)
            XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key), reason)
        }
    }

    func testSendButtonCanTakeFocusButOnlyTheOriginalLengthIsChecked() async {
        let feature = makeFeature()
        await editDraft(feature)
        field.focused = false
        field.length = "Open Supabase today".utf16.count
        field.send?(.sendButton)
        let reads = field.readCount
        XCTAssertTrue(feature.isWatching)
        field.length = 0
        field.onChange?(.value)
        XCTAssertTrue(feature.isWatching)
        now += 0.09
        field.onChange?(.value)
        XCTAssertFalse(feature.isWatching)
        XCTAssertEqual(field.readCount, reads)
        XCTAssertNotNil(defaults.data(forKey: AdaptiveDictationLedger.key))
    }

    func testSendButtonRejectsAnUnknownOrChangedLengthAndAnExpiredClick() async {
        let feature = makeFeature()
        for length in [nil, 3, "Open Supabase today".utf16.count] {
            await editDraft(feature)
            field.send?(.sendButton)
            field.focused = false
            field.length = length
            field.onChange?(.focusLeft)
            now += 1.51
            field.length = 0
            field.onChange?(.value)
            XCTAssertFalse(feature.isWatching)
            XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key))
        }
    }

    func testAnEventFromAPreviousTakeCannotSubmitTheNewDraft() async {
        let feature = makeFeature()
        await editDraft(feature)
        let stale = field.send
        await editDraft(feature)
        stale?(.enter)
        blank()
        blank(after: 0.13)
        XCTAssertFalse(feature.isWatching)
        XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key))
    }

    func testSwitchedOffNothingIsCapturedOrRead() async {
        let feature = makeFeature()
        XCTAssertTrue(feature.isEnabled)
        feature.setEnabled(false)
        for _ in 0..<2 {
            feature.takeStarted(targetPID: 42)
            XCTAssertNil(feature.capture(pid: 42))
            feature.delivered(AdaptiveTake(pasted: "Это типа готово", raw: "Это типа готово", mode: .fast, translated: false,
                                           firedReplacements: [], firedFillers: [], speechAccount: nil), handle: nil)
        }
        XCTAssertEqual(field.captures, 0)
        XCTAssertEqual(field.readCount, 0)
        XCTAssertFalse(feature.isWatching)
    }

    func testPromisedPasteReachesEditorBeforeBlockingNotificationRegistration() async {
        let feature = makeFeature()
        var registrations = 0
        for _ in 0..<2 {
            let count = field.readCount
            var provided = false
            field.onSubscribe = { [unowned self] in
                // An editor waiting for our main thread to provide pasteboard
                // data would block three AX requests for 250 ms each.
                if !provided { now += 0.75 }
                XCTAssertTrue(provided)
                XCTAssertGreaterThanOrEqual(field.readCount - count, 2)
                registrations += 1
            }
            startDraft(feature)
            field.send?(.enter)
            XCTAssertEqual(field.readCount, count, "no synchronous AX while Cmd+V is pending")
            field.reads = ["", "Open супабейс today"]
            provided = true
            await waitForPaste(feature)
            field.reads = ["Open Supabase today"]
            field.onChange?(.value)
            field.send?(.enter)
            blank()
            blank(after: 0.09)
            later.run(AdaptiveDictation.settleSeconds)
        }
        XCTAssertEqual(registrations, 2)
        XCTAssertEqual(feature.question, .vocabAdd(term: "Supabase"))
        XCTAssertTrue(vocabulary.isEmpty)
    }

    func testNoSubscriptionForAnUnconfirmedOrMissingPaste() async {
        let feature = makeFeature()
        field.onSubscribe = { XCTFail("must not register before the paste is visible") }
        startDraft(feature)
        field.reads = [""]
        now += AdaptiveTakeWatcher.alignSeconds
        for _ in 0..<200 where feature.isWatching { await Task.yield() }
        XCTAssertFalse(feature.isWatching)
        XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key))
    }

    func testDelayedPasteFocusCanRecoverBeforeAnyTextIsRead() async {
        let feature = makeFeature()
        for _ in 0..<2 {
            let count = field.readCount
            field.pendingFocusChecks = 2
            startDraft(feature)
            XCTAssertEqual(field.readCount, count)
            for _ in 0..<200 where field.readCount == count { await Task.yield() }
            XCTAssertGreaterThan(field.readCount, count)
            field.onChange?(.value)
            field.send?(.enter)
            blank()
            blank(after: 0.09)
            later.run(AdaptiveDictation.settleSeconds)
        }
        XCTAssertEqual(feature.question, .vocabAdd(term: "Supabase"))
        XCTAssertTrue(vocabulary.isEmpty)
    }

    func testPendingPasteFocusExpiresOrCancelsWithoutReadingOrLearning() async {
        let feature = makeFeature()
        for reason in ["timeout", "late confirmation", "new take", "switch", "disabled"] {
            field.pendingFocusChecks = 100
            startDraft(feature)
            field.send?(.enter)
            switch reason {
            case "late confirmation":
                now += 0.7
                field.pendingFocusChecks = 0
            case "new take": feature.takeStarted(targetPID: 42)
            case "switch": field.focused = false
            case "disabled": feature.setEnabled(false)
            default: break
            }
            for _ in 0..<200 where feature.isWatching { await Task.yield() }
            XCTAssertFalse(feature.isWatching, reason)
            XCTAssertNil(field.send, reason)
            XCTAssertEqual(field.readCount, 0, reason)
            XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key), reason)
        }
    }

    func testAFieldThatLostFocusDuringThePasteIsNeverRead() async {
        let feature = makeFeature()
        field.focused = false
        await dictate(feature, "Это типа готово", "Это готово")
        XCTAssertEqual(field.readCount, 0)
    }

    /// The user rewrote the message: it says nothing about single words.
    func testARewrittenOrUnreadableMessageTeachesNothing() async {
        let feature = makeFeature()
        for _ in 0..<4 {
            await dictate(feature, "Это типа готово уже", "Давай лучше созвонимся вечером и обсудим всё голосом")
        }
        XCTAssertNil(feature.question)
        XCTAssertNil(defaults.data(forKey: AdaptiveDictationLedger.key))
    }

    /// An older draft that already lacked the word is not an edit of this take.
    func testTextAlreadyInTheFieldIsNotAnEdit() async {
        let feature = makeFeature()
        for _ in 0..<3 {
            field.reads = ["Старый черновик. Это типа готово", "Старый черновик. Это типа готово", ""]
            let handle = feature.capture(pid: 42)
            feature.delivered(AdaptiveTake(pasted: "Это типа готово", raw: "Это типа готово", mode: .fast, translated: false,
                                           firedReplacements: [], firedFillers: [], speechAccount: .deepgram), handle: handle)
            await waitForPaste(feature)
            field.send?(.enter)
            for _ in 0..<200 where feature.isWatching { await Task.yield() }
        }
        later.run(AdaptiveDictation.settleSeconds)
        XCTAssertNil(feature.question)
    }

    func testAnAppIsAskedToShowItsFieldsAndPutBackWhenTheWatchEnds() async {
        field.needsExposure = true
        let feature = makeFeature()
        await dictate(feature, "Это готово уже", "Это готово уже")
        XCTAssertEqual(field.exposed, 1)
        XCTAssertEqual(field.released, 1)
        feature.takeStarted(targetPID: 42)
        feature.notDelivered()
        XCTAssertEqual(field.released, 2, "a cancelled take leaves nothing on")
    }

    // MARK: - The card

    /// A coordinator of its own: nothing moves in the shared one.
    private func popups(_ side: IslandPosition, in area: CGRect) -> EdgePopupCoordinator {
        var screen = IslandScreenDescriptor(uuid: nil, frame: area, visibleFrame: area,
                                            safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        screen.edge = EdgeAnchor(side: side, fraction: 0.5)
        return EdgePopupCoordinator(screen: { screen }, publish: { _, _ in })
    }

    /// An inactive app can lose the first click before SwiftUI sees it: the
    /// panel itself knows where the buttons are. Never shown on screen here.
    func testThePanelFindsItsButtonsUnderThePointer() throws {
        let area = CGRect(x: -20000, y: -20000, width: 1440, height: 900)
        for side in [IslandPosition.left, .right, .top, .bottom] {
            let panel = AdaptiveDictationPanel(feature: makeFeature(), popups: popups(side, in: area))
            // The panel first hears that there is no question, which clears it.
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            func center(_ button: AdaptiveDictationPanel.Button) throws -> NSPoint {
                let frame = try XCTUnwrap(panel.frames[button])
                return NSPoint(x: frame.midX, y: panel.frame.height - frame.midY)
            }
            XCTAssertTrue(panel.fill(question: .fillerAdd(term: "короче", setOff: true), saved: nil))
            panel.contentView?.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            XCTAssertEqual(panel.button(at: try center(.yes)), .yes)
            XCTAssertEqual(panel.button(at: try center(.no)), .no)
            let yes = try center(.yes), no = try center(.no)
            XCTAssertLessThan(yes.x, no.x, "the order of an Agent request")
            XCTAssertNil(panel.button(at: NSPoint(x: (yes.x + no.x) / 2, y: yes.y)), "the gap is not an answer")
            func mouse(_ type: NSEvent.EventType, _ point: NSPoint) throws {
                panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
            try mouse(.leftMouseDown, yes)
            XCTAssertEqual(panel.pointer.answer, true)
            try mouse(.leftMouseDragged, no)
            XCTAssertNil(panel.pointer.answer)
            try mouse(.leftMouseDragged, yes)
            XCTAssertEqual(panel.pointer.answer, true)
            try mouse(.leftMouseUp, no)
            XCTAssertNil(panel.pointer.button)
            XCTAssertNil(panel.button(at: NSPoint(x: 40, y: panel.frame.height / 2)), "the words are no button")
            XCTAssertEqual(panel.frame.height, 52)
            let answers = try XCTUnwrap(panel.frames[.no])
            XCTAssertEqual(panel.frame.width, answers.maxX + 9, accuracy: 1, "the panel is as wide as its chip")
            XCTAssertTrue(area.contains(panel.frame), "\(side) \(panel.frame)")
            // Centred on the light, along the edge it sits on.
            XCTAssertEqual(side.horizontal ? panel.frame.midX : panel.frame.midY,
                           side.horizontal ? area.midX : area.midY, accuracy: 1, "\(side) \(panel.frame)")
            XCTAssertTrue(panel.fill(question: nil, saved: .fillerAdd(term: "короче", setOff: true)))
            panel.contentView?.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            XCTAssertEqual(panel.button(at: try center(.undo)), .undo)
            try mouse(.leftMouseDown, center(.undo))
            XCTAssertEqual(panel.pointer.button, .undo)
            try mouse(.leftMouseUp, center(.undo))
            XCTAssertNil(panel.pointer.button)
            XCTAssertEqual(panel.frame.height, 44)
            XCTAssertEqual(panel.frame.width, try XCTUnwrap(panel.frames[.undo]).maxX + 7, accuracy: 1)
            XCTAssertFalse(panel.fill(question: nil, saved: nil))
            XCTAssertFalse(panel.isVisible)
            XCTAssertFalse(panel.canBecomeKey)
        }
    }

    /// macOS gives a key to one owner, and an Agent request wants the same two.
    func testAnAgentRequestGetsTheKeysAtOnce() async throws {
        let state = AppState.shared
        defer {
            state.agentApprovalActive = false
            state.adaptiveCardAttached = false
        }
        var held = false
        var delayedAnswer: (@MainActor (Bool) -> Void)?
        let feature = makeFeature()
        let panel = AdaptiveDictationPanel(feature: feature, popups: popups(.right, in: CGRect(x: -20000, y: -20000, width: 1440, height: 900)),
                                           keys: .init(start: { delayedAnswer = $0; held = true }, stop: { held = false }))
        defer { panel.orderOut(nil) }
        for _ in 0..<2 { await dictate(feature, "Открой супабейс сейчас", "Открой Supabase сейчас", account: .elevenLabs) }
        XCTAssertNotNil(feature.question)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(held)
        XCTAssertTrue(state.adaptiveCardAttached)
        state.agentApprovalActive = true
        XCTAssertFalse(held, "before the request registers its own")
        state.agentApprovalActive = false
        try XCTUnwrap(delayedAnswer)(true)
        XCTAssertTrue(vocabulary.isEmpty, "a queued key from the old question cannot accept it")
    }

    func testAFullVocabAsksAgainAfterNotNow() async {
        let vocabulary = VocabularyCache(defaults: defaults)
        // Fill what the provider takes, whatever its limit is today.
        for index in 0..<VocabularyCache.maxTermCount
        where VocabularyBudget.accepts("Supabase", appendedTo: vocabulary.terms, on: .elevenLabsRealtime) {
            vocabulary.add("term\(index)")
        }
        // Replace cannot help either: the heard word already has a rule.
        DropReplacementStore(defaults: defaults).add(DropReplacement(heard: "супабейс", wanted: "база"))
        let feature = makeFeature()
        var opened = 0
        feature.openVocabulary = { opened += 1 }
        for yes in [false, true] {
            for _ in 0..<2 {
                XCTAssertNil(feature.question)
                await dictate(feature, "Открой супабейс сейчас", "Открой Supabase сейчас", account: .elevenLabs)
            }
            guard case .vocabFull(term: "Supabase", _)? = feature.question else { return XCTFail("no question") }
            feature.answer(yes)
        }
        XCTAssertEqual(opened, 1)
        XCTAssertNil(feature.saved, "nothing was saved, so there is nothing to undo")
    }

    func testEveryQuestionStaysOneLineAndNamesItsWords() throws {
        let rule = DropReplacement(heard: "супабейс", wanted: "Supabase")
        let long = "высокопревосходительствующий человеконенавистнический"
        let all: [(String, AdaptiveSuggestion)] = [
            ("vocab", .vocabAdd(term: "Supabase")), ("replace", .replaceAdd(rule)),
            ("filler-pauses", .fillerAdd(term: "короче", setOff: true)), ("filler", .fillerAdd(term: "типа", setOff: false)),
            ("vocab-remove", .vocabRemove(term: "Supabase")), ("replace-remove", .replaceRemove(rule)),
            ("filler-remove", .fillerRemove(term: "короче")),
            ("vocab-full", .vocabFull(term: "Supabase", usage: .init(used: 50, limit: 50, unit: .terms))),
            ("long-replace", .replaceRemove(DropReplacement(heard: long, wanted: long))),
            ("long-filler", .fillerAdd(term: long, setOff: true)),
        ]
        let directory = ProcessInfo.processInfo.environment["ADAPTIVE_RENDER_DIR"].map(URL.init(fileURLWithPath:))
        func check(_ view: some View, height: CGFloat, name: String) throws {
            let size = NSHostingView(rootView: view).fittingSize
            XCTAssertEqual(size.height, height, name)
            // The narrowest supported display is 1024 pt wide.
            XCTAssertLessThan(size.width, 640, name)
            guard let directory else { return }
            let canvas = NSSize(width: size.width + 40, height: size.height + 40)
            _ = try FeaturesFixture.render(view.frame(width: canvas.width, height: canvas.height), size: canvas,
                                           dark: true, to: directory.appendingPathComponent("\(name).png"))
        }
        for (name, suggestion) in all {
            let copy = AdaptiveQuestionCopy(suggestion)
            // VoiceOver hears the full words, also when the line shows them shortened.
            for word in copy.words { XCTAssertTrue(copy.label.contains(word), name) }
            try check(AdaptiveQuestionChip(copy: copy, onAnswer: { _ in }), height: 52, name: name)
            if !copy.saved.isEmpty { try check(AdaptiveSavedChip(copy: copy) {}, height: 44, name: "\(name)-saved") }
        }
    }

    func testALongWordKeepsItsBeginningAndItsEnd() {
        XCTAssertEqual(AdaptiveQuestionCopy.short("Supabase", limit: 8), "Supabase")
        let short = AdaptiveQuestionCopy.short("высокопревосходительство", limit: 12)
        XCTAssertEqual(short.count, 12)
        XCTAssertTrue(short.hasPrefix("высокоп"))
        XCTAssertTrue(short.hasSuffix("ство"))
    }
}
