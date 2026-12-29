import AppKit

/// Watches just the original editor. Only a send gesture paired with a
/// sustained clear can contribute an edit. Field text stays in memory.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
@MainActor
final class AdaptiveTakeWatcher {
    /// Reads between Accessibility notifications: apps that send none, a missed one.
    static let pollInterval: Double = 0.5
    /// The paste must show up in the field this soon, or it is not watched.
    static let alignSeconds: Double = 5
    static let focusRetryInterval = 0.05
    static let focusRetrySeconds = 0.6
    static let maxSeconds: Double = 120
    /// Accessibility can report the clear before the passive event arrives.
    static let eventGrace = 0.12
    static let blankInterval = 0.08
    static let sendWindow = 1.5
    /// Time to start typing after deleting the only word in the editor.
    static let retypeWindow = 1.5
    static let settlingPoll = 0.09
    /// Fields an app exposed for a take that was never pasted are hidden again
    /// (the longest take plus its delivery).
    static let leaseSeconds: Double = 660

    /// Why watching ended. Only the fixed names are ever logged.
    enum End: String {
        case submitted
        case cleared, focusLeft, removed, timeout, newTake, noMonitor
        case rewritten, notPasted, unreadable, switchedOff, ambiguous
        case noTarget, unconfirmedFocus, denied
    }

    struct Seen {
        let take: AdaptiveTake
        /// The field when the paste was first there: what it already showed is
        /// not an edit of this take.
        let first: String
        let last: String
        let context: AdaptiveEditDiff.Context
    }

    struct System {
        var fields: AdaptiveFieldAccess
        var sleep: (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
        /// Monotonic seconds.
        var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        var watchSend: @MainActor (pid_t, @escaping @MainActor (AdaptiveSendGesture) -> Void) -> (() -> Void)? =
            AdaptiveSendGesture.watch
    }

    /// nil when nothing can be learned from the take.
    var onEnd: (End, Seen?) -> Void = { _, _ in }

    private final class Watch {
        let take: AdaptiveTake
        let handle: AdaptiveFieldHandle
        let startedAt: TimeInterval
        var confirmed = false
        var first: String?
        var last: String?
        var context: AdaptiveEditDiff.Context?
        /// How many verbatim copies of the paste the field held when it was placed.
        var copies = 0
        var notifications: AdaptiveFieldWatch?
        var stopSend: (() -> Void)?
        var poll: Task<Void, Never>?
        var signal: (gesture: AdaptiveSendGesture, time: TimeInterval)?
        var gapStarted: TimeInterval?
        var partialGap = false
        /// Total token count with the single dictated word in place.
        var singleWordCount: Int?
        var retypedWord = false
        var countOnly = false
        var editingDraft = false

        init(take: AdaptiveTake, handle: AdaptiveFieldHandle, startedAt: TimeInterval) {
            self.take = take
            self.handle = handle
            self.startedAt = startedAt
        }
    }

    private let system: System
    private var watch: Watch?
    private var lease: AdaptiveAccessibilityLease?
    private var leaseTimer: Task<Void, Never>?

    init(system: System) { self.system = system }

    var isWatching: Bool { watch != nil }

    /// An accidental repeat can start Edit without changing the draft. Keep
    /// the same subscription, expiry and baseline only while it stays intact.
    /// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
    func pauseForEdit(targetPID: pid_t?) -> Bool {
        guard let watch, watch.handle.pid == targetPID, watch.first != nil,
              !watch.editingDraft, watch.signal == nil, watch.gapStarted == nil,
              !watch.countOnly else { return false }
        watch.editingDraft = true
        return true
    }

    func resumeAfterEdit() -> Bool {
        guard let watch, watch.editingDraft else { return false }
        // AX can omit value notifications. Recheck before manual edits count.
        read(watch)
        guard self.watch === watch else { return false }
        watch.editingDraft = false
        return true
    }

    /// A new take discards the previous draft. Ask Electron and web apps to
    /// expose their fields before the paste.
    func takeStarted(targetPID: pid_t?) {
        end(.newTake, keepLease: true)
        guard let pid = targetPID else { return releaseLease() }
        if lease?.pid != pid {
            releaseLease()
            lease = system.fields.exposeFields(pid: pid)
        }
        leaseTimer?.cancel()
        leaseTimer = nil
        guard lease != nil else { return }
        leaseTimer = Task { [weak self] in
            do { try await self?.system.sleep(Self.leaseSeconds) } catch { return }
            guard let self, !Task.isCancelled, self.watch == nil else { return }
            self.releaseLease()
        }
    }

    /// Right before the paste: the focused field of the take's app, if it may
    /// be read. Reads no text.
    func capture(pid: pid_t?) -> AdaptiveFieldHandle? { pid.flatMap { system.fields.capture(pid: $0) } }

    /// The take was pasted. The field captured before it must still have the
    /// focus: a field focused in between is never read.
    func delivered(_ take: AdaptiveTake, handle: AdaptiveFieldHandle?) {
        end(.newTake, keepLease: true)
        guard let handle else {
            releaseLease()
            return onEnd(.noTarget, nil)
        }
        let watch = Watch(take: take, handle: handle, startedAt: system.clock())
        self.watch = watch
        leaseTimer?.cancel()
        leaseTimer = nil
        watch.stopSend = system.watchSend(handle.pid) { [weak self, weak watch] gesture in
            guard let self, let watch, watch.first != nil else { return }
            self.read(watch, gesture: gesture)
        }
        guard watch.stopSend != nil else { return end(.noMonitor) }
        // The editor can be waiting for our main thread to provide the
        // promised pasteboard data. Synchronous AX registration here would
        // block that handoff until the focus deadline had already passed.
        // WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
        schedule(watch, after: Self.focusRetryInterval)
    }

    /// The take did not reach another app's field.
    func notDelivered() {
        end(.newTake, keepLease: true)
        releaseLease()
    }

    /// Stops without learning and undoes any exposure.
    func stop() {
        end(.switchedOff)
        releaseLease()
    }

    /// For tests: waits until the field is no longer watched.
    func waitUntilEnd() async {
        while let poll = watch?.poll {
            await poll.value
            if watch?.poll == poll { break }
        }
    }

    // MARK: - Reading

    /// Notifications and gestures both bring the next check forward while
    /// the editor is clearing. Keep only one pending read per take.
    private func schedule(_ watch: Watch, after delay: Double) {
        watch.poll?.cancel()
        watch.poll = Task { [weak self, weak watch] in
            guard let self, let watch, !Task.isCancelled else { return }
            if delay > 0 {
                do { try await self.system.sleep(delay) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self.read(watch)
        }
    }

    private func read(_ watch: Watch, gesture: AdaptiveSendGesture? = nil) {
        guard self.watch === watch else { return }
        let now = system.clock()
        let elapsed = max(0, now - watch.startedAt)
        if elapsed >= Self.maxSeconds { return end(.timeout) }
        if watch.last == nil, elapsed >= Self.alignSeconds { return end(.notPasted) }
        // No text or send evidence is kept until the original field is
        // confirmed. After confirmation a failed read always discards it.
        if !watch.confirmed {
            guard elapsed < Self.focusRetrySeconds else { return end(.unconfirmedFocus) }
            let focus = system.fields.pasteFocus(watch.handle)
            guard self.watch === watch else { return }
            guard system.clock() - watch.startedAt < Self.focusRetrySeconds else {
                return end(.unconfirmedFocus)
            }
            switch focus {
            case .lost: return end(.focusLeft)
            case .denied: return end(.denied)
            case .pending: return schedule(watch, after: Self.focusRetryInterval)
            case .confirmed: watch.confirmed = true
            }
        }
        if let signal = watch.signal, now - signal.time > Self.sendWindow {
            if watch.gapStarted != nil || watch.countOnly { return end(.cleared) }
            watch.signal = nil
        }
        defer {
            if self.watch === watch {
                let settling = watch.signal != nil || watch.gapStarted != nil
                let interval = settling ? Self.settlingPoll : Self.pollInterval
                schedule(watch, after: watch.first == nil ? Self.focusRetryInterval : interval)
            }
        }
        let reading = watch.countOnly ? AdaptiveFieldRead.focusLeft : system.fields.read(watch.handle)
        guard self.watch === watch else { return }
        if watch.editingDraft {
            guard gesture == nil, case .text(let text, _) = reading, let last = watch.last,
                  last.utf8.elementsEqual(text.utf8) else { return end(.newTake) }
            return
        }
        switch reading {
        case .unreadable: return end(.unreadable)
        case .focusLeft:
            // A chat can blur its editor on Return, before either the clear
            // or the passive key event reaches us. Never follow focus. Only
            // the original editor's count can complete the two blank reads.
            guard let last = watch.last, !watch.partialGap else { return end(.focusLeft) }
            let action = watch.signal?.gesture ?? gesture
            let count = system.fields.countAfterSend(watch.handle, gesture: action)
            guard self.watch === watch else { return }
            watch.countOnly = true
            if count == 0 { return gap(watch, at: now, gesture: gesture) }
            guard action != nil, watch.gapStarted == nil, count == last.utf16.count else {
                return end(.focusLeft)
            }
            if let gesture, watch.signal == nil { watch.signal = (gesture, now) }
        case .text(let text, let caret):
            if watch.last != nil, text.isEmpty || text == "\n" {
                if watch.partialGap && watch.singleWordCount != 1 { return end(.cleared) }
                return gap(watch, at: now, gesture: gesture)
            }
            // Deleting just the pasted word can leave punctuation or the
            // unchanged surrounding draft. Neither constitutes a send.
            if let count = watch.singleWordCount, let context = watch.context {
                let tokens = AdaptiveToken.tokenize(text)
                if tokens.count == count - 1,
                   tokens.map(\.key) == context.before + context.after,
                   !tokens.isEmpty || watch.last?.contains(text) == true {
                    if watch.gapStarted != nil, !watch.partialGap, count > 1 { return end(.cleared) }
                    watch.partialGap = true
                    return gap(watch, at: now, gesture: gesture)
                }
                if (watch.retypedWord || watch.gapStarted != nil) && tokens.count != count { return end(.rewritten) }
            }
            if let first = watch.gapStarted {
                guard canRetype(watch, elapsed: now - first) else { return end(.cleared) }
                // The final submit needs a fresh gesture and two new blank reads.
                watch.gapStarted = nil
                watch.partialGap = false
                watch.retypedWord = true
            }
            let pasted = watch.take.pasted
            if let context = watch.context {
                if AdaptiveEditDiff.exactPlaces(pasted: pasted, field: text).count > watch.copies {
                    return end(.ambiguous)
                }
                guard AdaptiveEditDiff.diff(pasted: pasted, field: text, context: context) != nil else {
                    return end(.rewritten)
                }
                if let last = watch.last, !last.utf8.elementsEqual(text.utf8) { watch.signal = nil }
            } else {
                // First establish where the paste landed. Ambiguous copies
                // require the caret directly after the new one.
                let places = AdaptiveEditDiff.exactPlaces(pasted: pasted, field: text)
                guard !places.isEmpty else { return }
                let atCaret = caret.flatMap {
                    AdaptiveEditDiff.placeAtCaret(pasted: pasted, field: text, caret: $0, places: places)
                }
                guard let place = places.count == 1 ? places.first : atCaret else { return end(.ambiguous) }
                watch.context = place.context
                if AdaptiveToken.ranges(pasted).count == 1 {
                    watch.singleWordCount = place.context.before.count + 1 + place.context.after.count
                }
                watch.copies = places.count
                watch.first = text
                watch.last = text
                return observeChanges(watch)
            }
            watch.last = text
            if let gesture { watch.signal = (gesture, now) }
        }
    }

    /// Subscribe only after the original field contains the paste.
    /// A missing observer leaves the regular poll in charge.
    private func observeChanges(_ watch: Watch) {
        let notifications = system.fields.watch(watch.handle) { [weak self, weak watch] change in
            guard let self, let watch, self.watch === watch else { return }
            switch change {
            case .value, .focusLeft: self.read(watch)
            case .removed: self.end(.removed)
            }
        }
        guard self.watch === watch else {
            notifications?.cancel()
            return
        }
        watch.notifications = notifications
    }

    /// Selecting and deleting a single word can briefly empty the field.
    /// Never cross a send, an older draft or a complete message rewrite.
    /// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
    private func canRetype(_ watch: Watch, elapsed: TimeInterval) -> Bool {
        guard elapsed < Self.retypeWindow, watch.signal == nil, !watch.countOnly,
              let count = watch.singleWordCount, let last = watch.last,
              AdaptiveToken.ranges(last).count == count else { return false }
        if watch.partialGap { return true }
        guard count == 1, let first = watch.first else { return false }
        return first.trimmingCharacters(in: .whitespacesAndNewlines)
            == watch.take.pasted.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func gap(_ watch: Watch, at now: TimeInterval, gesture: AdaptiveSendGesture?) {
        let first = watch.gapStarted ?? now
        watch.gapStarted = first
        if watch.partialGap {
            // Punctuation or the surrounding draft cannot prove a send.
            guard gesture == nil, canRetype(watch, elapsed: now - first) else { return end(.cleared) }
            return
        }
        if let gesture, watch.signal == nil {
            guard now - first <= Self.eventGrace else { return end(.cleared) }
            watch.signal = (gesture, now)
        }
        guard now - first >= Self.blankInterval else { return }
        if watch.signal != nil { return end(.submitted) }
        if now - first >= Self.eventGrace, !canRetype(watch, elapsed: now - first) { end(.cleared) }
    }

    private func releaseLease() {
        leaseTimer?.cancel()
        leaseTimer = nil
        lease?.release()
        lease = nil
    }

    private func end(_ reason: End, keepLease: Bool = false) {
        guard let watch else { return }
        self.watch = nil
        watch.notifications?.cancel()
        watch.stopSend?()
        watch.poll?.cancel()
        if !keepLease { releaseLease() }
        var seen: Seen?
        if reason == .submitted, let first = watch.first, let last = watch.last, let context = watch.context {
            seen = Seen(take: watch.take, first: first, last: last, context: context)
        }
        onEnd(reason, seen)
    }
}
