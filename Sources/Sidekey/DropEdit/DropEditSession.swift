import AppKit
import Combine
import Foundation

/// A verified paste is available to the next take for ten seconds. Once
/// claimed, it belongs to that take (including its Retry), however long the
/// speaker talks. No editor prefix or provider credentials are retained.
/// WHY: docs/decisions/2026-12-19-drop-edit.md
@MainActor
final class DropEditSession {
    typealias Route = DropEditRequest.Route
    @MainActor final class Context {
        fileprivate(set) var target: DropEditTarget
        let route: Route
        fileprivate(set) var pending: DropEditRequest.Result?
        fileprivate(set) var mayHavePosted = false
        fileprivate(set) var liveOriginal: DropEditTarget?
        /// First shareable version of this range. A typed separator can
        /// move Edit to just the new dictated suffix. Keep rollback local.
        fileprivate(set) var reviewOriginal: String?
        fileprivate var writing = false
        fileprivate var liveRange: DropEditTarget?
        fileprivate(set) var closed = false
        fileprivate(set) var lastLiveAction: DropEditRequest.Action?
        fileprivate var lastAppendWords: Int?
        // Earlier takes are hints only. Only the current take advances liveSpeech.
        // WHY: docs/decisions/2026-12-30-edit-clarifications.md
        fileprivate(set) var priorAttempts: [String] = []
        var failedReview: (ModelFailure, DropEditLive.Input, TranscriptionMode)?
        var finalAttempt: (speech: String, waiting: Bool)?
        var liveSpeech = ""
        var liveMode: TranscriptionMode?
        var continuationOnly = true
        var liveUnconfirmed: DropEditRequest.Result?
        // Set only by a clean endpoint. Batch recovery cannot rearm Edit.
        var silentRepeat = false
        var blockedEdit: (remaining: String?, cached: Bool)?
        /// A complete preview can fill an empty audio Retry in History only.
        var retryPreview = ""
        fileprivate(set) var diagnostics = DropEditDiagnostics()
        var isNewDraft: Bool { target.text.isEmpty }

        private(set) var historyID: Int64?
        private var remainingHistoryID: Int64?
        private var abandoned: (DropProcessingRetry, DropHistoryRecorder)?

        /// Keep unprocessed speech until Retry resolves or the user moves on.
        /// Otherwise History could show the instruction instead of the result.
        @discardableResult
        func recordOnce(_ take: DropProcessingRetry, result: DropEditRequest.Result?, recorder: DropHistoryRecorder?) -> Bool {
            guard historyID == nil else { return true }
            guard let recorder else { return false }
            guard let result else {
                abandoned = (take, recorder)
                return false
            }
            abandoned = nil
            let output = result.action == .append && liveOriginal == nil ? result.chunk ?? result.text : result.text
            historyID = recorder.recordID(rawTranscript: take.rawText, formattedText: output, targetApp: take.targetApp)
            return historyID != nil
        }

        var verifiedResult: DropEditRequest.Result? {
            guard let action = lastLiveAction else { return nil }
            return .init(action: action, text: target.previousDictation, chunk: nil, formatting: .plain)
        }

        /// Acknowledgements consume speech even without a change in the field.
        /// Never include an already handled command in a known remainder.
        func markInterrupted(_ transcript: String, cached: Bool = false) {
            guard !mayHavePosted, !liveSpeech.isEmpty else { return }
            switch DropEditSpeechProgress.delta(applied: liveSpeech, current: transcript) {
            case .unchanged: return
            case .continuation(let words): blockedEdit = (words, cached)
            case .revised: blockedEdit = (nil, cached)
            }
        }

        /// Preserve the verified draft and its full transcript as usual.
        /// Link to a separate remainder only when the spoken prefix matches.
        func interruptedNotice(for take: DropProcessingRetry, recorder: DropHistoryRecorder?) -> LocalNotificationEvent? {
            guard !mayHavePosted, !isNewDraft,
                  !take.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            if let blockedEdit, let verifiedResult {
                let savedDraft = recordOnce(take, result: verifiedResult, recorder: recorder)
                var remaining = blockedEdit.remaining
                if remaining == nil, continuationOnly, lastLiveAction == .append {
                    remaining = DropEditSpeechProgress.historyRemainder(applied: liveSpeech, current: take.rawText)
                }
                if savedDraft, let remaining, remainingHistoryID == nil {
                    remainingHistoryID = recorder?.recordID(rawTranscript: remaining, formattedText: remaining,
                                                            targetApp: take.targetApp)
                }
                let linkedID = remaining == nil ? historyID : remainingHistoryID
                return DropEditRecovery.partialNotice(historyID: linkedID, added: lastAppendWords,
                                                      remaining: remaining.map(Self.wordCount))
            }
            // An acknowledgement alone stays silent. A later blocked edit
            // still has its own undelivered speech.
            guard lastLiveAction == nil, liveSpeech.isEmpty || blockedEdit != nil else { return nil }
            let words = blockedEdit?.remaining ?? take.rawText
            if historyID == nil {
                historyID = recorder?.recordID(rawTranscript: words, formattedText: words,
                                               targetApp: take.targetApp)
            }
            return LocalNotificationEvent(
                id: UUID().uuidString, source: "builtin.drop", sourceName: "Drop",
                title: "Couldn’t apply the edit",
                body: historyID != nil ? "Find your dictation in History → Drop." : "The draft was left unchanged.",
                link: nil, timestamp: Date(), dropHistoryID: historyID
            )
        }

        fileprivate static func wordCount(_ text: String) -> Int {
            text.split(whereSeparator: \.isWhitespace).count { token in
                token.contains { $0.isLetter || $0.isNumber }
            }
        }

        fileprivate func saveIfAbandoned() {
            if let (take, recorder) = abandoned, historyID == nil {
                abandoned = nil
                recorder.record(rawTranscript: take.rawText, formattedText: take.rawText, targetApp: take.targetApp)
            }
        }

        init(target: DropEditTarget, route: Route) {
            self.target = target
            self.route = route
        }
    }

    private struct Offer {
        let recipient: AutoPasteEngine.RememberedTarget
        let expires: ContinuousClock.Instant
        let confirmation: Task<Context?, Never>
    }

    let continuation = DropEditTarget.Continuation()
    private let glow = DropEditGlow()
    private let enabled: @MainActor () -> Bool
    private let now: () -> ContinuousClock.Instant
    @Published private(set) var offersEdit = false
    private var offer: Offer?
    private var claimedDeadline: ContinuousClock.Instant?
    private var waiting: Task<Context?, Never>?
    private var active: Context?
    private var watcher: Task<Void, Never>?
    private var revision: UInt64 = 0
    // A Retry can arrive before even the first transcript. Never use it to
    // rebind an old command to typing or a different draft.
    private var awaitingFirstCheck = false
    private var stoppedAt: ContinuousClock.Instant?
    private var insertionAtStop: DropEditTarget?
    private var verifiedDuringRecording = false

    init(enabled: @escaping @MainActor () -> Bool = { DropEditPreferences.shared.isEnabled },
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.enabled = enabled
        self.now = now
    }

    var hasRepeat: Bool { waiting != nil || active != nil }

    /// A visible offer can be claimed after a very short take without any
    /// check during recording. Only a verified repeat can bridge a missing
    /// selection when Hold hands Escape over to final processing.
    var canCancelStoppedEdit: Bool {
        guard stoppedAt != nil, insertionAtStop == nil, enabled(),
              let active, !active.isNewDraft, !active.closed else { return false }
        return active.writing || active.target.canCancel(allowMissingSelection: verifiedDuringRecording)
    }

    enum Verification: String { case noRoute, unconfirmed, confirmed }

    /// The paste event and the AX update can finish on different turns of
    /// the editor's run loop. Don't block the next microphone start on either.
    func offer(_ target: DropEditTarget, probe: DropEditDiagnostics.PasteProbe? = nil,
               verification: @escaping (Verification) -> Void = { _ in },
               route: @escaping () async -> Route?) {
        reset()
        guard enabled() else { return }
        let confirmation = Task<Context?, Never> {
            guard let route = await route() else {
                if !Task.isCancelled { verification(.noRoute) }
                return nil
            }
            guard let verified = await target.confirmed(probe: probe), !Task.isCancelled else {
                if !Task.isCancelled { verification(.unconfirmed) }
                return nil
            }
            verification(.confirmed)
            return Context(target: verified, route: route)
        }
        arm(target.recipient, confirmation, trace: target.offerDiagnostics)
    }

    private func arm(_ recipient: AutoPasteEngine.RememberedTarget, _ confirmation: Task<Context?, Never>,
                     trace: DropEditDiagnostics?, until originalDeadline: ContinuousClock.Instant? = nil) {
        let deadline = originalDeadline ?? now().advanced(by: .seconds(10))
        offer = Offer(recipient: recipient, expires: deadline, confirmation: confirmation)
        watcher = Task { [weak self] in
            guard let context = await confirmation.value else {
                if !Task.isCancelled { self?.reset() }
                return
            }
            guard !Task.isCancelled else { return }
            let wheel = context.target.scroll.observe(context.target)
            defer { if let wheel { NSEvent.removeMonitor(wheel) } }
            let retryUntil = ContinuousClock.now.advanced(by: .milliseconds(700))
            var last: DropEditDiagnostics.Offer?
            defer { if Task.isCancelled { trace?.offer(.stopped) } }
            while !Task.isCancelled {
                guard let self else { return }
                guard self.now() <= deadline else {
                    trace?.offer(.expired)
                    self.reset()
                    return
                }
                guard self.enabled() else {
                    trace?.offer(.disabled)
                    self.reset()
                    return
                }
                let check = context.target.check()
                guard check != .focus else {
                    trace?.offer(.field(.focus, eligible: false))
                    self.reset()
                    return
                }
                // Whitespace alone keeps Edit available. Eligibility is
                // visual only. The first request will recheck from scratch.
                let display = check == .ready ? context.target
                    : check == .length ? context.target.withVerifiedSeparator() : nil
                let observed = DropEditDiagnostics.Offer.field(check, eligible: display != nil)
                if observed != last {
                    trace?.offer(observed)
                    last = observed
                }
                if self.offersEdit != (display != nil) { self.offersEdit = display != nil }
                if check == .ready, ContinuousClock.now < retryUntil {
                    await context.target.prepareContinuation()
                    guard !Task.isCancelled else { return }
                }
                if self.glow.isTracking {
                    if let display { self.glow.refreshIfMoved(display) }
                    else { self.glow.hide() }
                }
                let delay = self.glow.isTracking && context.target.scroll.moving ? 20 : 120
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            }
        }
    }

    func begin(recipient: AutoPasteEngine.RememberedTarget?, at start: ContinuousClock.Instant) {
        guard let candidate = offer, start <= candidate.expires, enabled(),
              candidate.recipient.pid == recipient?.pid else { reset(); return }
        let visibleWhenPressed = offersEdit
        offer = nil
        reset()
        claimedDeadline = candidate.expires
        awaitingFirstCheck = true
        let token = revision
        waiting = Task { [weak self] in
            guard let context = await candidate.confirmation.value, !Task.isCancelled else { return nil }
            if self?.stoppedAt != nil && visibleWhenPressed { return context }
            // Backspace for hold-Space has been posted, but some editors
            // publish their restored caret on the next run loop. Spend the
            // extra 180 ms only on a missing read, never on a changed field.
            var check = DropEditTarget.Check.unreadable
            for delay in [0, 20, 40, 60, 80, 100] {
                if delay > 60, check != .unreadable { break }
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return nil }
                }
                guard !Task.isCancelled, self?.revision == token, self?.enabled() == true else { return nil }
                if self?.stoppedAt != nil && visibleWhenPressed { return context }
                check = context.target.check()
                guard check != .focus else { return nil }
                if check == .ready {
                    // Start the full underline during speech. A very short
                    // take can finish before this asynchronous check does.
                    if let self, self.revision == token, self.enabled() {
                        self.verifiedDuringRecording = self.stoppedAt == nil
                        self.active = context
                        self.track(context)
                    }
                    return context
                }
            }
            // Typing before a toggle take can leave the caret beyond the
            // offered fragment. Keep the field bound while recording. A
            // fresh insertion still needs stable proof before processing.
            guard let bound = context.target.afterTyping(), bound.matches() else { return nil }
            if let self, self.revision == token, self.enabled() {
                self.active = context
                if !bound.text.isEmpty { self.track(context, showing: bound) }
            }
            return context
        }
    }

    /// nil means this was a normal new dictation. A claimed repeat that
    /// becomes unsafe later must never fall through and paste its command.
    func claim(turnID: String? = nil) async -> Context? {
        if let waiting {
            let token = revision
            let value = await waiting.value
            guard token == revision else { return nil }
            self.waiting = nil
            value?.diagnostics = DropEditDiagnostics(turnID: turnID)
            active = value
        }
        return active
    }

    /// AX can temporarily report a missing selection, a stale length or
    /// the pre-send draft. Recheck the captured field without changing it.
    /// A cleared field or a short addition at the end needs repeated
    /// observations of the same editor. Never follow focus to a new one.
    /// WHY: docs/decisions/2026-12-22-drop-manual-continuation.md
    func prepare(_ context: Context) async -> DropEditTarget.Check {
        guard active === context, !context.closed else { return .unreadable }
        let token = revision
        let canRebind = awaitingFirstCheck && context.pending == nil && !context.isNewDraft
        awaitingFirstCheck = false
        var last = DropEditTarget.Check.unreadable
        var observed: (target: DropEditTarget, since: ContinuousClock.Instant)?
        for delay in [0, 30, 60, 90, 120] {
            if delay > 0 {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return .unreadable }
            }
            guard !Task.isCancelled, revision == token, active === context, enabled(),
                  !context.closed, !context.mayHavePosted else { return .unreadable }
            last = context.target.check()
            if last == .ready {
                if !context.isNewDraft && !glow.isTracking { track(context) }
                return .ready
            }
            guard canRebind, stoppedAt == nil, last == .empty || last == .length else {
                observed = nil
                continue
            }
            if let observed, observed.target.matches() {
                guard observed.since.duration(to: .now) >= .milliseconds(150) else { continue }
                watcher?.cancel()
                glow.hide()
                context.target = observed.target
                if context.isNewDraft { context.priorAttempts = [] }
                else { track(context) }
                return .ready
            }
            let candidate = last == .empty
                ? context.target.blankInsertion() : context.target.afterTyping()
            observed = candidate.map { ($0, .now) }
        }
        return last
    }

    private func track(_ context: Context, showing target: DropEditTarget? = nil, replacing previous: String? = nil) {
        watcher?.cancel()
        let initial = target ?? context.target
        if let previous { glow.showLiveChange(initial, replacing: previous) }
        else { glow.show(initial) }
        watcher = Task { [weak self] in
            var displayed = initial
            var wheel = displayed.scroll.observe(displayed)
            defer { if let wheel { NSEvent.removeMonitor(wheel) } }
            while !Task.isCancelled {
                let delay = displayed.scroll.moving ? 20 : 80
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard self.enabled() else { self.glow.hide(); return }
                let check = displayed.check()
                if check == .ready {
                    self.glow.refreshIfMoved(displayed)
                    // After a live change's glint fades, the user can still
                    // dictate another change to this entire verified range.
                    if !self.glow.isTracking { self.glow.show(displayed) }
                } else if check == .unreadable {
                    // Retire unverified ink, but keep watching this exact
                    // draft so a dropped AX reply cannot end tracking.
                    self.glow.hide()
                } else if check == .length, self.awaitingFirstCheck, let expanded = context.target.withVerifiedSeparator() {
                    if let wheel { NSEvent.removeMonitor(wheel) }
                    displayed = expanded
                    wheel = displayed.scroll.observe(displayed)
                    self.glow.show(displayed)
                } else {
                    self.glow.hide()
                    return
                }
            }
        }
    }

    /// Snapshot any fresh insertion synchronously at the gesture. A send,
    /// click or keystroke during final recognition cannot turn the command
    /// into a new dictation in the now empty or extended editor.
    func markStopped() {
        guard hasRepeat, stoppedAt == nil else { return }
        stoppedAt = .now
        defer { awaitingFirstCheck = false }
        guard let context = active, !context.isNewDraft else { return }
        // Leave the verified range available to the final answer. Only
        // closeRecording seals it after the pending change has settled.
        guard awaitingFirstCheck, !context.writing, !context.mayHavePosted,
              context.liveOriginal == nil else { return }
        switch context.target.check() {
        case .empty: insertionAtStop = context.target.blankInsertion()
        case .length:
            if let candidate = context.target.afterTyping() {
                if candidate.text.isEmpty { insertionAtStop = candidate }
                else if candidate.matches() { context.target = candidate }
            }
        default: break
        }
    }

    /// The ordinary path can only take over if the same fresh insertion was
    /// already present at Stop and is still verifiable after settling.
    func closeRecording(turnID: String? = nil) async -> Context? {
        markStopped()
        guard let context = await claimRecordedEdit(turnID: turnID) else { return nil }
        context.closed = true
        return context
    }

    /// A broken stream must resolve the full recording before sealing this
    /// draft. An independently verified fresh insertion keeps ordinary Drop.
    func claimRecordedEdit(turnID: String? = nil) async -> Context? {
        guard let context = await claim(turnID: turnID), !context.isNewDraft else { return nil }
        if let insertion = insertionAtStop, let stoppedAt {
            insertionAtStop = nil
            try? await Task.sleep(until: stoppedAt.advanced(by: .milliseconds(150)), clock: .continuous)
            guard active === context, !Task.isCancelled else { return nil }
            if insertion.matches() {
                watcher?.cancel()
                glow.hide()
                context.target = insertion
                context.priorAttempts = []
                return nil
            }
        }
        return context
    }

    /// The user sees an append immediately. Paste just its suffix so that
    /// the editor keeps formatting in the preceding draft.
    /// WHY: docs/decisions/2026-12-24-continuous-drop-edit.md
    func applyLive(_ result: DropEditRequest.Result, to context: Context, using engine: AutoPasteEngine,
                   isCurrent: @escaping @MainActor () -> Bool) async -> Bool {
        guard result.action != .noChange,
              let replacement = context.target.replacement(for: result),
              result.action != .append || replacement.utf16.starts(with: context.target.text.utf16)
        else { return false }
        return await replaceLive(replacement, result: result, in: context, using: engine, isCurrent: isCurrent)
    }

    /// Restore only our own last verified text. Native Undo may include
    /// unrelated user edits, even when the editor still has focus.
    func rollbackLive(_ context: Context, using engine: AutoPasteEngine,
                      isCurrent: @escaping @MainActor () -> Bool) async -> Bool {
        guard let original = context.liveOriginal else { return false }
        return await replaceLive(original.text, result: nil, in: context, using: engine, isCurrent: isCurrent)
    }

    private func replaceLive(_ replacement: String, result: DropEditRequest.Result?, in context: Context,
                             using engine: AutoPasteEngine, isCurrent: @escaping @MainActor () -> Bool) async -> Bool {
        let token = revision
        let current = { [weak self] in
            // A nonactivating Shot panel can own the keyboard while AX
            // still reports the original editor as focused. Recheck after
            // every suspension, including selection and posting.
            guard let self, !AppState.shared.screenshotActive else { return false }
            return !Task.isCancelled && self.revision == token && self.active === context && !context.closed && self.enabled() && isCurrent()
        }
        guard !context.closed, !context.writing, !context.mayHavePosted, context.pending == nil,
              !context.isNewDraft, current(), context.target.matches(),
              context.liveRange?.matches() != false else { return false }
        awaitingFirstCheck = false
        let before = result == nil ? (context.liveRange ?? context.target) : context.target
        if result != nil && replacement.utf16.elementsEqual(before.text.utf16) { return true }
        context.writing = true
        defer { context.writing = false }
        watcher?.cancel()
        glow.hide()
        let append = result?.action == .append
        guard let updated = await before.replace(with: replacement, using: engine, appendOnly: append,
                formatting: append ? result?.formatting ?? .plain : .plain,
                willPost: { context.mayHavePosted = true }, stillCurrent: current) else {
            if revision == token, active === context, enabled(), !context.mayHavePosted, before.matches() {
                track(context)
            }
            return false
        }
        // Speech may already have advanced past this request. After posting,
        // the confirmed editor value is still the base for the next change.
        context.mayHavePosted = false
        if let result {
            if context.liveOriginal == nil { context.liveOriginal = before }
            context.lastLiveAction = result.action
            context.lastAppendWords = nil
            if append, updated.text.utf16.starts(with: before.text.utf16) {
                let added = (updated.text as NSString).substring(from: before.text.utf16.count)
                context.lastAppendWords = Context.wordCount(added)
            }
            let next = before.nextOffer(after: result, updated: updated)
            if next.range.location != before.range.location {
                context.priorAttempts = []
                context.reviewOriginal = next.previousDictation
            } else if context.reviewOriginal == nil {
                context.reviewOriginal = before.previousDictation
            }
            let whole = updated.retainingPrefix(from: context.liveRange)
            context.liveRange = next.range == whole.range ? nil : whole
            context.target = next
        } else if let original = context.liveOriginal {
            context.target = original
            context.liveOriginal = nil
            context.reviewOriginal = nil
            context.liveRange = nil
            context.lastLiveAction = nil
            context.lastAppendWords = nil
        }
        guard revision == token, active === context else { return false }
        if result != nil, enabled() { track(context, replacing: before.text) }
        return true
    }

    func finishLive(_ context: Context, savedInterruption: Bool = false) -> Bool {
        guard active === context, enabled(), !context.writing, !context.isNewDraft,
              !context.mayHavePosted, context.pending == nil else { return false }
        if context.silentRepeat {
            // Only a silent, successfully ended recording may return the unused
            // time. Keep spelling clues without replaying a closed take.
            guard !Task.isCancelled, !savedInterruption, context.closed, context.liveOriginal == nil,
                  context.finalAttempt == nil, context.liveSpeech.isEmpty, context.blockedEdit == nil,
                  context.liveUnconfirmed == nil, let deadline = claimedDeadline, now() <= deadline,
                  context.target.matches() else { return false }
            let next = Context(target: context.target, route: context.route)
            next.priorAttempts = context.priorAttempts
            reset()
            arm(next.target.recipient, Task { next }, trace: context.diagnostics, until: deadline)
            return true
        }
        if savedInterruption {
            guard context.closed, context.finalAttempt?.waiting == true else { return false }
        } else if context.blockedEdit != nil {
            return false
        }
        let unchanged = context.liveOriginal == nil
        guard !unchanged || (context.closed && context.finalAttempt != nil),
              context.target.matches() else { return false }
        watcher?.cancel()
        glow.endLiveTracking()
        if unchanged {
            // A final wait or unchanged answer can be a misheard correction.
            // Offer the same verified range without reporting a new write.
            active = nil
            armNext(context, target: context.target)
            return true
        }
        let accepted = DropEditRequest.Result(action: .edit, text: context.target.previousDictation,
                                              chunk: nil, formatting: .plain)
        return complete(context, result: accepted, updated: context.target)
    }

    func apply(_ result: DropEditRequest.Result, to context: Context, using engine: AutoPasteEngine,
               isCurrent: @escaping @MainActor () -> Bool) async -> Bool {
        let token = revision
        let current = { [weak self] in
            guard let self else { return false }
            return !Task.isCancelled && self.revision == token && self.active === context && !context.closed && self.enabled() && isCurrent()
        }
        guard !Task.isCancelled, active === context, isCurrent(), !context.mayHavePosted,
              !context.closed, !context.writing, result.action != .noChange else { return false }
        context.writing = true
        defer { context.writing = false }
        context.pending = result
        guard current(), await prepare(context) == .ready, current() else { return false }
        watcher?.cancel()
        let append = result.action == .append
        let profile = append ? result.formatting : SmartFormattingProfile.plain
        guard let replacement = context.target.replacement(for: result) else { return false }
        let displayed = context.target.displayedReplacement(replacement, appendOnly: append, formatting: profile)
        let changed = !displayed.utf16.elementsEqual(context.target.text.utf16)
        guard !context.isNewDraft || append else { return false }
        if changed && !context.isNewDraft {
            await glow.prepareReplacement(context.target, replacement: displayed)
        }
        guard current(), let updated = await context.target.replace(
            with: replacement, using: engine, appendOnly: append, formatting: profile,
            willPost: { context.mayHavePosted = true }, stillCurrent: current
        ), current() else { return false }
        if changed && !context.isNewDraft {
            glow.finishReplacement(updated)
        } else { glow.hide() }
        return complete(context, result: result, updated: updated)
    }

    private func complete(_ context: Context, result: DropEditRequest.Result, updated: DropEditTarget) -> Bool {
        context.pending = nil
        active = nil
        let next = context.target.nextOffer(after: result, updated: updated)
        armNext(context, target: next)
        return true
    }

    private func armNext(_ context: Context, target: DropEditTarget) {
        let next = Context(target: target, route: context.route)
        // Never take words across a manual insertion or a narrowed range.
        // A long take stays in History under the usual policy, never clipped
        // into a misleading fragment for a subsequent request.
        let start = (context.liveOriginal ?? context.target).range.location
        if !context.isNewDraft, start == target.range.location,
           let attempt = context.finalAttempt?.speech, attempt.utf16.count <= 512 {
            next.priorAttempts = Array(context.priorAttempts.suffix(2)) + [attempt]
        }
        arm(target.recipient, Task { next }, trace: context.diagnostics)
    }

    /// Keep a failed repeat's speech until abandonment or a successful Retry,
    /// whether processing failed at the model or the paste preflight.
    func processingRetry(for take: DropProcessingRetry, recorder: DropHistoryRecorder?) -> DropTake.Retry {
        if let active { active.recordOnce(take, result: active.pending, recorder: recorder) }
        return .processing(take)
    }

    func pauseForRetry() {
        claimedDeadline = nil
        verifiedDuringRecording = false
        awaitingFirstCheck = false
        watcher?.cancel()
        watcher = nil
        if offersEdit { offersEdit = false }
        glow.hide()
        revision &+= 1
    }

    func reset() {
        pauseForRetry()
        stoppedAt = nil
        insertionAtStop = nil
        offer?.confirmation.cancel()
        offer = nil
        waiting?.cancel()
        waiting = nil
        active?.saveIfAbandoned()
        active = nil
    }
}
