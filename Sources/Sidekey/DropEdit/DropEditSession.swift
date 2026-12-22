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
        // A later Retry must not reinterpret a failed edit as new dictation.
        fileprivate(set) var checkedDraft = false
        fileprivate(set) var pending: DropEditRequest.Result?
        fileprivate(set) var mayHavePosted = false
        var isNewDraft: Bool { target.text.isEmpty }

        private var saved = false
        private var abandoned: (DropProcessingRetry, DropHistoryRecorder)?

        /// Keep unprocessed speech until Retry resolves or the user moves on.
        /// Otherwise History could show the instruction instead of the result.
        @discardableResult
        func recordOnce(_ take: DropProcessingRetry, result: DropEditRequest.Result?, recorder: DropHistoryRecorder?) -> Bool {
            guard !saved else { return true }
            guard let recorder else { return false }
            guard let result else {
                abandoned = (take, recorder)
                return false
            }
            abandoned = nil
            let output = result.action == .append ? result.chunk ?? result.text : result.text
            saved = recorder.record(rawTranscript: take.rawText, formattedText: output, targetApp: take.targetApp)
            return saved
        }

        fileprivate func saveIfAbandoned() {
            if let (take, recorder) = abandoned, !saved {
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
    private var waiting: Task<Context?, Never>?
    private var active: Context?
    private var watcher: Task<Void, Never>?
    private var revision: UInt64 = 0

    init(enabled: @escaping @MainActor () -> Bool = { DropEditPreferences.shared.isEnabled },
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.enabled = enabled
        self.now = now
    }

    var hasRepeat: Bool { waiting != nil || active != nil }

    enum Verification: String { case noRoute, unconfirmed, confirmed }

    /// The paste event and the AX update can finish on different turns of
    /// the editor's run loop. Don't block the next microphone start on either.
    func offer(_ target: DropEditTarget, verification: @escaping (Verification) -> Void = { _ in },
               route: @escaping () async -> Route?) {
        reset()
        guard enabled() else { return }
        let confirmation = Task<Context?, Never> {
            guard let route = await route() else {
                if !Task.isCancelled { verification(.noRoute) }
                return nil
            }
            guard let verified = await target.confirmed(), !Task.isCancelled else {
                if !Task.isCancelled { verification(.unconfirmed) }
                return nil
            }
            verification(.confirmed)
            return Context(target: verified, route: route)
        }
        arm(target.recipient, confirmation)
    }

    private func arm(_ recipient: AutoPasteEngine.RememberedTarget, _ confirmation: Task<Context?, Never>) {
        let deadline = now().advanced(by: .seconds(10))
        offer = Offer(recipient: recipient, expires: deadline, confirmation: confirmation)
        watcher = Task { [weak self] in
            guard let context = await confirmation.value else {
                if !Task.isCancelled { self?.reset() }
                return
            }
            guard !Task.isCancelled else { return }
            let retryUntil = ContinuousClock.now.advanced(by: .milliseconds(700))
            while !Task.isCancelled {
                guard let self, self.now() <= deadline, self.enabled() else {
                    self?.reset()
                    return
                }
                let check = context.target.check()
                guard check != .focus else {
                    self.reset()
                    return
                }
                // Bare Space briefly inserts a character before hold recognition.
                // Hide the hint during a mismatch but allow begin() to recheck.
                let matches = check == .ready
                if self.offersEdit != matches { self.offersEdit = matches }
                if matches, ContinuousClock.now < retryUntil { context.target.rememberContinuation() }
                if self.glow.isTracking {
                    if matches { self.glow.refreshIfMoved(context.target) }
                    else { self.glow.hide() }
                }
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            }
        }
    }

    func begin(recipient: AutoPasteEngine.RememberedTarget?, at start: ContinuousClock.Instant) {
        guard let candidate = offer, start <= candidate.expires, enabled(),
              candidate.recipient.pid == recipient?.pid else { reset(); return }
        offer = nil
        reset()
        let token = revision
        waiting = Task { [weak self] in
            guard let context = await candidate.confirmation.value, !Task.isCancelled,
                  context.target.field.focused() else { return nil }
            // Backspace for hold-Space has been posted, but some editors
            // publish their restored caret on the next run loop.
            for delay in [0, 20, 40, 60] {
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return nil }
                }
                if context.target.matches() {
                    // Start the full underline during speech. A very short
                    // take can finish before this asynchronous check does.
                    if let self, self.revision == token, self.enabled() {
                        self.active = context
                        self.track(context)
                    }
                    return context
                }
            }
            return nil
        }
    }

    /// nil means this was a normal new dictation. A claimed repeat that
    /// becomes unsafe later must never fall through and paste its command.
    func claim() async -> Context? {
        if let waiting {
            let token = revision
            let value = await waiting.value
            guard token == revision else { return nil }
            self.waiting = nil
            active = value
        }
        return active
    }

    /// AX can temporarily report a missing selection, a stale length or
    /// the pre-send draft. Recheck the captured field without changing it.
    /// A blank field needs repeated observations and must be the same editor
    /// that previously held only this Drop. Never follow focus to a new one.
    func prepare(_ context: Context) async -> DropEditTarget.Check {
        let token = revision
        let canStartFresh = !context.checkedDraft && context.pending == nil && !context.isNewDraft
        context.checkedDraft = true
        var last = DropEditTarget.Check.unreadable
        var blankSince: ContinuousClock.Instant?
        for delay in [0, 30, 60, 90, 120] {
            if delay > 0 {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return .unreadable }
            }
            guard !Task.isCancelled, revision == token, active === context, enabled(),
                  !context.mayHavePosted else { return .unreadable }
            last = context.target.check()
            if last == .ready {
                if !context.isNewDraft && !glow.isTracking { track(context) }
                return .ready
            }
            if last == .empty, canStartFresh {
                if let blankSince, blankSince.duration(to: .now) >= .milliseconds(150),
                   let insertion = context.target.blankInsertion() {
                    watcher?.cancel()
                    glow.hide()
                    context.target = insertion
                    return .ready
                }
                if blankSince == nil { blankSince = .now }
            } else {
                blankSince = nil
            }
        }
        return last
    }

    private func track(_ context: Context) {
        watcher?.cancel()
        glow.show(context.target)
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard self.enabled(), context.target.matches() else {
                    self.glow.hide()
                    return
                }
                self.glow.refreshIfMoved(context.target)
            }
        }
    }

    func apply(_ result: DropEditRequest.Result, to context: Context, using engine: AutoPasteEngine,
               isCurrent: @escaping @MainActor () -> Bool) async -> Bool {
        let token = revision
        let current = { [weak self] in
            guard let self else { return false }
            return !Task.isCancelled && self.revision == token && self.active === context && self.enabled() && isCurrent()
        }
        guard !Task.isCancelled, active === context, isCurrent(), !context.mayHavePosted else { return false }
        context.pending = result
        guard current(), await prepare(context) == .ready, current() else { return false }
        watcher?.cancel()
        let append = result.action == .append
        let profile = append ? result.formatting : SmartFormattingProfile.plain
        let displayed = context.target.displayedReplacement(result.text, appendOnly: append, formatting: profile)
        let changed = !displayed.utf16.elementsEqual(context.target.text.utf16)
        guard !context.isNewDraft || append else { return false }
        if changed && !context.isNewDraft {
            await glow.prepareReplacement(context.target, replacement: displayed)
        }
        guard current(), let updated = await context.target.replace(
            with: result.text, using: engine, appendOnly: append, formatting: profile,
            willPost: { context.mayHavePosted = true }, stillCurrent: current
        ), current() else { return false }
        if changed && !context.isNewDraft { glow.finishReplacement(updated) } else { glow.hide() }
        context.pending = nil
        active = nil
        arm(updated.recipient, Task { Context(target: updated, route: context.route) })
        return true
    }

    /// Keep a failed repeat's speech until abandonment or a successful Retry,
    /// whether processing failed at the model or the paste preflight.
    func processingRetry(for take: DropProcessingRetry, recorder: DropHistoryRecorder?) -> DropTake.Retry {
        if let active { active.recordOnce(take, result: active.pending, recorder: recorder) }
        return .processing(take)
    }

    func pauseForRetry() {
        watcher?.cancel()
        watcher = nil
        if offersEdit { offersEdit = false }
        glow.hide()
        revision &+= 1
    }

    func reset() {
        pauseForRetry()
        offer?.confirmation.cancel()
        offer = nil
        waiting?.cancel()
        waiting = nil
        active?.saveIfAbandoned()
        active = nil
    }
}
