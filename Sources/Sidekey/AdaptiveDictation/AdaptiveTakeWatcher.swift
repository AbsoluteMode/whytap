import AppKit

/// After a take is pasted, watches that one field until the user sends or
/// clears it, leaves it, starts another take, or 2 minutes pass, and hands
/// over the last text that still held the take. Field text stays in memory;
/// no keystrokes are recorded.
/// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
@MainActor
final class AdaptiveTakeWatcher {
    /// Reads between Accessibility notifications: apps that send none, a missed one.
    static let pollInterval: Double = 0.5
    /// The paste must show up in the field this soon, or it is not watched.
    static let alignSeconds: Double = 5
    static let maxSeconds: Double = 120
    /// Return may send the message: the field is read again this soon after.
    static let returnSettleSeconds: Double = 0.15
    /// Fields an app exposed for a take that was never pasted are hidden again
    /// (the longest take plus its delivery).
    static let leaseSeconds: Double = 660

    /// Why watching ended. Only the fixed names are ever logged.
    enum End: String {
        /// Sent or emptied, focus left, the field went away, time is up or
        /// another take starts: the last text counts.
        case cleared, focusLeft, removed, timeout, newTake
        /// The text no longer holds the take, the paste never showed up, the
        /// field cannot be read, the feature was switched off, or two copies of
        /// the paste cannot be told apart: nothing is learned.
        case rewritten, notPasted, unreadable, switchedOff, ambiguous

        var counts: Bool {
            switch self {
            case .cleared, .focusLeft, .removed, .timeout, .newTake: return true
            case .rewritten, .notPasted, .unreadable, .switchedOff, .ambiguous: return false
            }
        }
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
        /// Calls back on Return or Enter while a field is watched; carries no
        /// key data. Returns the stop.
        var watchReturn: @MainActor (@escaping @MainActor () -> Void) -> () -> Void = AdaptiveReturnKey.watch
    }

    /// nil when nothing can be learned from the take.
    var onEnd: (End, Seen?) -> Void = { _, _ in }

    private final class Watch {
        let take: AdaptiveTake
        let handle: AdaptiveFieldHandle
        let startedAt: TimeInterval
        var first: String?
        var last: String?
        var context: AdaptiveEditDiff.Context?
        /// How many verbatim copies of the paste the field held when it was placed.
        var copies = 0
        var notifications: AdaptiveFieldWatch?
        var stopReturn: (() -> Void)?
        var poll: Task<Void, Never>?
        var returnRead: Task<Void, Never>?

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

    /// A new take begins: the watched field counts with the text it holds
    /// now, before the new paste lands in it. An Electron or web app is asked
    /// to expose its fields, so the field is there at the paste.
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
        guard let handle, system.fields.isStillFocused(handle) else { return releaseLease() }
        let watch = Watch(take: take, handle: handle, startedAt: system.clock())
        self.watch = watch
        leaseTimer?.cancel()
        leaseTimer = nil
        watch.notifications = system.fields.watch(handle) { [weak self, weak watch] change in
            guard let self, let watch else { return }
            switch change {
            case .value, .focusLeft: self.read(watch)
            case .removed: if self.watch === watch { self.end(.removed) }
            }
        }
        watch.stopReturn = system.watchReturn { [weak self, weak watch] in
            guard let self, let watch else { return }
            self.returnPressed(watch)
        }
        watch.poll = Task { [weak self, weak watch] in
            guard let watch else { return }
            await self?.poll(watch)
        }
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

    /// The message may be on its way: the text is read now and a moment later.
    /// Return itself is never held or changed.
    private func returnPressed(_ watch: Watch) {
        read(watch)
        guard self.watch === watch else { return }
        watch.returnRead?.cancel()
        watch.returnRead = Task { [weak self, weak watch] in
            do { try await self?.system.sleep(Self.returnSettleSeconds) } catch { return }
            guard let self, let watch, !Task.isCancelled else { return }
            self.read(watch)
        }
    }

    private func poll(_ watch: Watch) async {
        while self.watch === watch {
            read(watch)
            guard self.watch === watch else { return }
            do { try await system.sleep(Self.pollInterval) } catch {
                if self.watch === watch { end(.unreadable) }
                return
            }
            guard !Task.isCancelled else { return }
        }
    }

    /// One bounded read; the deadlines come first.
    private func read(_ watch: Watch) {
        guard self.watch === watch else { return }
        let elapsed = max(0, system.clock() - watch.startedAt)
        if elapsed >= Self.maxSeconds { return end(.timeout) }
        if watch.last == nil, elapsed >= Self.alignSeconds { return end(.notPasted) }
        let text: String, caret: Int?
        switch system.fields.read(watch.handle) {
        case .text(let value, let at): text = value; caret = at
        case .focusLeft: return end(.focusLeft)
        case .unreadable: return end(.unreadable)
        }
        let pasted = watch.take.pasted
        if let context = watch.context {
            // Another verbatim copy appeared after the paste was placed: the
            // placed one may be an older draft.
            if AdaptiveEditDiff.exactPlaces(pasted: pasted, field: text).count > watch.copies { return end(.ambiguous) }
            if AdaptiveEditDiff.diff(pasted: pasted, field: text, context: context) != nil {
                watch.last = text
                return
            }
        } else {
            // The paste is there once it appears verbatim. Two identical
            // copies are told apart only by the caret right after the new one.
            let places = AdaptiveEditDiff.exactPlaces(pasted: pasted, field: text)
            if !places.isEmpty {
                let atCaret = caret.flatMap {
                    AdaptiveEditDiff.placeAtCaret(pasted: pasted, field: text, caret: $0, places: places)
                }
                guard let place = places.count == 1 ? places.first : atCaret else { return end(.ambiguous) }
                watch.context = place.context
                watch.copies = places.count
                watch.first = text
                watch.last = text
                return
            }
        }
        // Until the paste lands the field may still hold its old text.
        guard watch.last != nil else { return }
        end(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .cleared : .rewritten)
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
        watch.stopReturn?()
        watch.poll?.cancel()
        watch.returnRead?.cancel()
        if !keepLease { releaseLease() }
        var seen: Seen?
        if reason.counts, let first = watch.first, let last = watch.last, let context = watch.context {
            seen = Seen(take: watch.take, first: first, last: last, context: context)
        }
        onEnd(reason, seen)
    }
}

/// Return and Enter while a field is watched: a listen-only monitor that looks
/// only at the key code and keeps nothing. Installed for one watch.
enum AdaptiveReturnKey {
    static let keyCodes: Set<UInt16> = [36, 76] // kVK_Return, kVK_ANSI_KeypadEnter

    @MainActor
    static func watch(_ onReturn: @escaping @MainActor () -> Void) -> () -> Void {
        let monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            guard keyCodes.contains(event.keyCode) else { return }
            MainActor.assumeIsolated { onReturn() }
        }
        return { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
