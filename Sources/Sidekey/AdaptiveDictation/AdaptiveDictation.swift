import Combine
import Foundation
import os.log

/// Adaptive Dictation notices what the user fixes in dictated text and, when
/// the same fix repeats, asks beside Edge whether to put it into Vocab,
/// Replace or Filler. Nothing changes without a Yes. Everything stays on this
/// Mac: no model, no network, no words in the log.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
@MainActor
final class AdaptiveDictation: ObservableObject {
    static let shared = AdaptiveDictation()

    nonisolated static let enabledKey = "sidekey.adaptiveDictation.enabled"
    static let questionSeconds: TimeInterval = 8
    static let savedSeconds: TimeInterval = 3
    /// A question that found Edge busy (the next take, an answer) waits
    /// this long for a free moment.
    static let waitSeconds: TimeInterval = 120
    static let settleSeconds: TimeInterval = 0.4

    /// The question on screen.
    @Published private(set) var question: AdaptiveSuggestion?
    /// Just saved by a Yes, shown for a moment with Undo.
    @Published private(set) var saved: AdaptiveSuggestion?

    struct Dependencies {
        var defaults: UserDefaults = .standard
        var vocabulary: VocabularyCache = .shared
        var watcher: AdaptiveTakeWatcher.System
        var lexicon: @MainActor (AdaptiveTake) -> AdaptiveLexicon = { SystemAdaptiveLexicon(take: $0.pasted) }
        var now: () -> Date = Date.init
        /// Runs the work later on the main actor; returns the cancel.
        var after: (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void = { seconds, work in
            let task = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) } catch { return }
                guard !Task.isCancelled else { return }
                work()
            }
            return { task.cancel() }
        }
    }

    /// Edge is quiet enough for a new question.
    var canAsk: () -> Bool = { true }
    /// Something more important needs Edge: the question steps back.
    var mustYield: () -> Bool = { false }
    /// The pointer is on the card: it stays.
    var isPointed: () -> Bool = { false }
    var openVocabulary: () -> Void = {}

    private struct Waiting {
        let candidate: AdaptiveCandidate
        let until: Date
    }

    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "adaptive-dictation")
    private let deps: Dependencies
    private let watcher: AdaptiveTakeWatcher
    private lazy var ledger = AdaptiveDictationLedger(defaults: deps.defaults, now: deps.now)
    /// A Vocab answer during this take cannot have influenced recognition.
    private var vocabularyAtStart: [String]?
    private var asked: Waiting?
    private var waiting: Waiting?
    private var cancelTimer: () -> Void = {}
    private var cancelRetry: () -> Void = {}
    private var takeBack: (() -> Void)?

    init(dependencies: Dependencies? = nil) {
        deps = dependencies ?? Dependencies(watcher: .init(fields: AXAdaptiveFieldAccess()))
        watcher = AdaptiveTakeWatcher(system: deps.watcher)
        watcher.onEnd = { [weak self] reason, seen in self?.learn(reason, seen) }
    }

    /// On unless the user switched it off.
    nonisolated static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    var isEnabled: Bool { Self.isEnabled(in: deps.defaults) }

    /// Off ends the watch at once and takes the question away.
    func setEnabled(_ enabled: Bool) {
        deps.defaults.set(enabled, forKey: Self.enabledKey)
        if !enabled { stop() }
    }

    /// Sleep, quit or switched off.
    func stop() {
        watcher.stop()
        vocabularyAtStart = nil
        waiting = nil
        cancelRetry()
        clear()
    }

    // MARK: - A take

    func takeStarted(targetPID: pid_t?, editingDraft: Bool = false) {
        guard isEnabled else { return }
        if editingDraft, vocabularyAtStart == deps.vocabulary.terms,
           watcher.pauseForEdit(targetPID: targetPID) { return }
        watcher.takeStarted(targetPID: targetPID)
        vocabularyAtStart = deps.vocabulary.terms
    }

    func capture(pid: pid_t?) -> AdaptiveFieldHandle? {
        guard isEnabled, let pid else { return nil }
        let handle = watcher.capture(pid: pid)
        if handle == nil {
            os_log("capture skipped reason=%{public}@", log: Self.log, type: .default,
                   deps.watcher.fields.lastRefusal ?? "unknown")
        }
        return handle
    }

    func delivered(_ take: AdaptiveTake, handle: AdaptiveFieldHandle?) {
        guard isEnabled else { return }
        watcher.delivered(take, handle: handle)
    }

    func editFinished(unchanged: Bool) {
        if unchanged, watcher.resumeAfterEdit() { return }
        watcher.notDelivered()
    }

    func notDelivered() { watcher.notDelivered() }

    var isWatching: Bool { watcher.isWatching }

    private func learn(_ reason: AdaptiveTakeWatcher.End, _ seen: AdaptiveTakeWatcher.Seen?) {
        guard isEnabled, let seen else {
            os_log("take ended reason=%{public}@ learned=0", log: Self.log, type: .default, reason.rawValue)
            return
        }
        let words = DropWords.current(deps.defaults)
        let lists = AdaptiveLists(vocabulary: deps.vocabulary.terms, fillers: words.fillers,
                                  betweenPauses: words.betweenPauses, replacements: words.replacements)
        let lexicon = deps.lexicon(seen.take)
        func observe(_ field: String) -> AdaptiveObservation {
            AdaptiveDictationRules.observe(take: seen.take, field: field, context: seen.context, lists: lists, lexicon: lexicon)
        }
        var observation = observe(seen.last)
        if !observation.candidates.isEmpty {
            let before = Set(observe(seen.first).candidates.map(\.countKey))
            observation.candidates.removeAll { before.contains($0.countKey) }
        }
        if let initial = vocabularyAtStart, initial != lists.vocabulary {
            observation.candidates.removeAll { candidate in
                guard case .replaceAdd(let rule) = candidate.suggestion else { return false }
                return !initial.contains { $0.caseInsensitiveCompare(rule.wanted) == .orderedSame }
            }
        }
        let ready = ledger.observe(observation)
        os_log("take ended reason=%{public}@ learned=%{public}d ready=%{public}d", log: Self.log, type: .default,
               reason.rawValue, observation.candidates.count, ready.count)
        // A third quick submission may arrive while the second one's
        // question is visible. Never queue that question behind itself.
        let offers = ready.filter { $0.suggestion.identity != asked?.candidate.suggestion.identity }
        guard let best = offers.min(by: { Self.priority($0.suggestion) < Self.priority($1.suggestion) }) else { return }
        waiting = Waiting(candidate: best, until: deps.now().addingTimeInterval(Self.waitSeconds))
        // A moment later: the next take may be starting right now.
        cancelRetry()
        cancelRetry = deps.after(Self.settleSeconds) { [weak self] in self?.askIfPossible() }
    }

    /// One question per take, Vocab first.
    static func priority(_ suggestion: AdaptiveSuggestion) -> Int {
        switch suggestion {
        case .vocabAdd: return 0
        case .replaceAdd: return 1
        case .fillerRemove: return 2
        case .fillerAdd: return 3
        case .replaceRemove: return 4
        case .vocabRemove: return 5
        case .vocabFull: return 6
        }
    }

    // MARK: - The question

    private func askIfPossible() {
        cancelRetry()
        guard let next = waiting else { return }
        guard deps.now() < next.until else { waiting = nil; return }
        guard asked == nil, canAsk() else {
            cancelRetry = deps.after(1) { [weak self] in self?.askIfPossible() }
            return
        }
        waiting = nil
        cancelTimer()
        saved = nil
        asked = next
        question = next.candidate.suggestion
        startTimer()
    }

    private func startTimer() {
        cancelTimer()
        cancelTimer = deps.after(Self.questionSeconds) { [weak self] in
            guard let self, let asked = self.asked else { return }
            if self.isPointed() { return self.startTimer() }
            // Silence is "not now": the fixes are counted from the start again.
            self.ledger.reset(asked.candidate)
            self.clear()
        }
    }

    /// The pointer came over the card or left it.
    func hold(_ hovering: Bool) {
        guard asked != nil else { return }
        if hovering { cancelTimer() } else { startTimer() }
    }

    /// Edge got something else to show: the question waits for the end of it.
    func islandChanged() {
        guard mustYield() else { return }
        if let asked { waiting = asked }
        clear()
        askIfPossible()
    }

    /// Yes saves; No is remembered and the same question never comes back.
    func answer(_ yes: Bool) {
        guard let asked else { return }
        let suggestion = asked.candidate.suggestion
        clear()
        guard yes else {
            // "Not now" about a full Vocab says nothing about the word.
            if case .vocabFull = suggestion { return ledger.reset(asked.candidate) }
            return ledger.decline(asked.candidate)
        }
        ledger.reset(asked.candidate)
        guard let takeBack = apply(suggestion) else { return }
        self.takeBack = takeBack
        saved = suggestion
        cancelTimer = deps.after(Self.savedSeconds) { [weak self] in
            guard let self else { return }
            if self.isPointed() { self.cancelTimer = self.deps.after(1) { [weak self] in self?.clear() } }
            else { self.clear() }
        }
    }

    func undo() {
        guard saved != nil, let takeBack else { return }
        clear()
        takeBack()
    }

    private func clear() {
        cancelTimer()
        cancelTimer = {}
        asked = nil
        takeBack = nil
        if question != nil { question = nil }
        if saved != nil { saved = nil }
    }

    // MARK: - The lists

    private var fillers: FillerTermsStore { FillerTermsStore(defaults: deps.defaults) }
    private var replacements: DropReplacementStore { DropReplacementStore(defaults: deps.defaults) }

    /// Writes to the list and returns how to take it back; nil when nothing
    /// was written.
    private func apply(_ suggestion: AdaptiveSuggestion) -> (() -> Void)? {
        let vocabulary = deps.vocabulary, fillers = fillers, replacements = replacements
        switch suggestion {
        case .vocabAdd(let term):
            guard vocabulary.add(term) == .added else { return nil }
            return { vocabulary.remove(term) }
        case .vocabRemove(let term):
            vocabulary.remove(term)
            return { vocabulary.add(term) }
        case .replaceAdd(let rule):
            guard replacements.add(rule) == .added else { return nil }
            return { replacements.remove(heard: rule.heard) }
        case .replaceRemove(let rule):
            replacements.remove(heard: rule.heard)
            return { replacements.add(rule) }
        case .fillerAdd(let term, let setOff):
            // Cut between pauses so far, from now on everywhere.
            let widened = !setOff && isBetweenPauses(term)
            if widened { fillers.remove(term) }
            guard fillers.add(term, betweenPauses: setOff) == .added else { return nil }
            return {
                fillers.remove(term)
                if widened { fillers.add(term, betweenPauses: true) }
            }
        case .fillerRemove(let term):
            let pauses = isBetweenPauses(term)
            fillers.remove(term)
            return { fillers.add(term, betweenPauses: pauses) }
        case .vocabFull:
            openVocabulary()
            return nil
        }
    }

    private func isBetweenPauses(_ term: String) -> Bool {
        fillers.betweenPauses().contains { $0.caseInsensitiveCompare(term) == .orderedSame }
    }
}
