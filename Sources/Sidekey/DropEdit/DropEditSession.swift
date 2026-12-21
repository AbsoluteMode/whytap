import Foundation

/// A verified paste is available to the next take for ten seconds. Once
/// claimed, it belongs to that take (including its Retry), however long the
/// speaker talks. No editor prefix or provider credentials are retained.
/// WHY: docs/decisions/2026-12-19-drop-edit.md
@MainActor
final class DropEditSession {
    typealias Route = DropEditRequest.Route
    final class Context {
        let target: DropEditTarget
        let route: Route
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

    /// The paste event and the AX update can finish on different turns of
    /// the editor's run loop. Don't block the next microphone start on either.
    func offer(_ target: DropEditTarget, route: @escaping () async -> Route?) {
        reset()
        guard enabled() else { return }
        let confirmation = Task<Context?, Never> {
            guard let route = await route(), let verified = await target.confirmed(),
                  !Task.isCancelled else { return nil }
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
            context.target.rememberContinuation()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard self.now() <= deadline, self.enabled(), context.target.field.focused() else {
                    self.reset()
                    return
                }
                if ContinuousClock.now < retryUntil { context.target.rememberContinuation() }
                // Bare Space briefly inserts a character before hold recognition.
                // A caret mismatch invalidates the drawing, not the next press.
                if self.glow.isTracking {
                    if context.target.matches() { self.glow.refreshIfMoved(context.target) }
                    else { self.glow.hide() }
                }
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

    func show(_ context: Context) -> Bool {
        guard active === context, enabled(), context.target.matches() else { return false }
        if !glow.isTracking { track(context) }
        return true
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
        guard current(), context.target.matches() else { return false }
        watcher?.cancel()
        let append = result.action == .append
        let profile = append ? result.formatting : SmartFormattingProfile.plain
        let displayed = context.target.displayedReplacement(result.text, appendOnly: append, formatting: profile)
        let changed = !displayed.utf16.elementsEqual(context.target.text.utf16)
        if changed {
            await glow.prepareReplacement(context.target, replacement: displayed)
        }
        guard current(), let updated = await context.target.replace(
            with: result.text, using: engine, appendOnly: append, formatting: profile, stillCurrent: current
        ), current() else { return false }
        if changed { glow.finishReplacement(updated) } else { glow.hide() }
        active = nil
        arm(updated.recipient, Task { Context(target: updated, route: context.route) })
        return true
    }

    func pauseForRetry() {
        watcher?.cancel()
        watcher = nil
        glow.hide()
        revision &+= 1
    }

    func reset() {
        pauseForRetry()
        offer?.confirmation.cancel()
        offer = nil
        waiting?.cancel()
        waiting = nil
        active = nil
    }
}
