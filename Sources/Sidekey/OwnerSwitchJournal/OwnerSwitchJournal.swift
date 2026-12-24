#if WHYTAP_OWNER_SWITCH_JOURNAL
import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Match Switch decisions to an original composer only. All AX work runs
/// outside the keyboard tap lock. No new input tap or keyboard monitor.
/// WHY: docs/decisions/2026-12-24-owner-switch-decisions.md
@MainActor
final class OwnerSwitchJournal {
    static let shared = OwnerSwitchJournal()
    private let log: OwnerSwitchLog
    private init() { log = .shared }

    #if DEBUG
    init(testing context: OwnerSwitchContext, log: OwnerSwitchLog) {
        self.run = context.run
        self.log = log
    }
    #endif

    private struct Start: Encodable, Sendable {
        let event = "start"
        let schemaVersion = 1
        let at = Date()
        let run: UUID
        let build: String
    }

    private struct External {
        let pid: pid_t
        let app: String
        let field: DropEditTarget.Field
        var send = OwnerSwitchSend()
        var pending: [OwnerSwitchDecision] = []
    }

    private var run: UUID?
    private var active: External?
    private var poll: Task<Void, Never>?
    private var observer: AXObserver?
    private weak var composer: NSTextView?
    private var draft = OwnerSwitchDraft()
    private var bound: [UUID: OwnerSwitchDecision] = [:]
    private var lastValue = ""

    func begin(language: String) -> OwnerSwitchContext? {
        stop()
        guard Bundle.main.object(forInfoDictionaryKey: "ExodiaLocalBuild") as? String == "arm64",
              Bundle.main.object(forInfoDictionaryKey: "ExodiaBuildComposition") != nil,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              log.isEnabled else { return nil }
        let context = OwnerSwitchContext(language: language)
        run = context.run
        log.append(Start(run: context.run, build: build))
        return context
    }

    func stop() {
        run = nil
        composer = nil
        discard()
    }

    private func discard() {
        poll?.cancel()
        poll = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            if let node = active?.field.element {
                AXObserverRemoveNotification(observer, node, kAXValueChangedNotification as CFString)
            }
        }
        observer = nil
        active = nil
        draft = OwnerSwitchDraft()
        bound.removeAll()
        lastValue = ""
    }

    func focusChanged(destination: SwitchSession.Destination, pid: pid_t?) {
        if let active, destination != .external || active.pid != pid { discard() }
        if destination != .local, composer != nil { composer = nil; discard() }
    }

    private func record(_ decision: OwnerSwitchDecision) -> Bool {
        guard decision.metadata.run == run, log.isEnabled else { return false }
        log.append(decision.metadata)
        return !decision.expected.isEmpty && !IsSecureEventInputEnabled()
    }

    private func bind(_ decision: OwnerSwitchDecision, caret: Int) -> Bool {
        let id = decision.metadata.id
        guard draft.bind(id: id, expected: decision.expected, caret: caret) else { return false }
        bound[id] = decision
        return true
    }

    private func submit(app: String, trigger: String) {
        let message = UUID()
        let at = Date()
        for result in draft.results {
            guard let decision = bound[result.id] else { continue }
            log.append(OwnerSwitchSubmission(decision: decision, final: result.final,
                message: message, at: at, app: app, trigger: trigger))
        }
        discard()
    }

    // Only the Agent composer has a known local submission. Google shares
    // the same AppKit panel and explicitly stays out of word attribution.
    func showComposer(_ view: NSTextView, google: Bool) {
        guard run != nil else { return }
        discard()
        composer = google ? nil : view
    }

    func dismissComposer(_ view: NSTextView) {
        guard composer === view else { return }
        composer = nil
        discard()
    }

    func local(_ decision: OwnerSwitchDecision, view: NSTextView) {
        guard record(decision), view === composer, view.window?.firstResponder === view else { return }
        draft.observe(view.string)
        _ = bind(decision, caret: view.selectedRange().location)
    }

    func submitComposer(_ view: NSTextView, text: String) {
        guard view === composer, !bound.isEmpty, !IsSecureEventInputEnabled(),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        draft.observe(text)
        submit(app: Bundle.main.bundleIdentifier ?? "Whytap", trigger: "composer")
    }

    func external(_ decision: OwnerSwitchDecision) {
        guard record(decision), composer == nil, let pid = decision.pid,
              let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == pid,
              let bundleID = front.bundleIdentifier, !LayoutSwitchController.quietApps.contains(bundleID)
        else { return }
        if active?.pid != pid || active?.field.focused() != true || active?.send.settling == true {
            discard()
            guard let field = DropEditTarget.Field.focusedField(pid: pid), let node = field.element,
                  OwnerSwitchSend.safe(field), OwnerSwitchSend.isComposer(node, bundleID: bundleID)
            else { return }
            active = External(pid: pid, app: bundleID, field: field)
            observe(node, pid: pid)
        }
        active?.pending.append(decision)
        // The target may still be consuming the synthetic replacement.
        schedule(milliseconds: 25)
    }

    func returned(_ context: OwnerSwitchContext) {
        guard context.run == run, let active, context.pid == active.pid else { return }
        sample(trigger: "return")
    }

    func clicked(_ point: CGPoint, context: OwnerSwitchContext) {
        guard context.run == run, let active, context.pid == active.pid,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == active.pid,
              let editor = active.field.element,
              OwnerSwitchSend.clickedSend(point, pid: active.pid, editor: editor) else { return }
        sample(trigger: "sendButton")
    }

    /// Keep a last-moment edit even when the editor clears before Return
    /// reaches the main queue. Coalesce the events from a retyped run.
    private func observe(_ node: AXUIElement, pid: pid_t) {
        var candidate: AXObserver?
        let callback: AXObserverCallback = { _, element, _, _ in
            MainActor.assumeIsolated {
                let journal = OwnerSwitchJournal.shared
                guard let field = journal.active?.field.element, CFEqual(field, element),
                      journal.active?.send.settling != true, journal.active?.pending.isEmpty == true else { return }
                journal.schedule(milliseconds: 45)
            }
        }
        guard AXObserverCreate(pid, callback, &candidate) == .success, let candidate,
              AXObserverAddNotification(candidate, node, kAXValueChangedNotification as CFString, nil) == .success
        else { return }
        observer = candidate
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(candidate), .commonModes)
    }

    private func schedule(milliseconds: Int) {
        poll?.cancel()
        poll = Task {
            do { try await Task.sleep(for: .milliseconds(milliseconds)) } catch { return }
            sample()
        }
    }

    private func sample(trigger: String? = nil) {
        guard var current = active else { return }
        let field = current.field
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == current.pid,
              OwnerSwitchSend.safe(field), log.isEnabled,
              let n = field.count(), (0...32_000).contains(n) else { discard(); return }
        let value: String
        var caret: Int?
        if field.focused() {
            if n == 0 { value = "" }
            else if let read = field.text(NSRange(location: 0, length: n)), read.utf16.count == n {
                value = read
            } else { discard(); return }
            if !current.pending.isEmpty, let selection = field.selection(), selection.length == 0 {
                caret = selection.location
            }
        } else if (trigger == "sendButton" || current.send.clicked), n == 0 || n == lastValue.utf16.count {
            // A button can take focus. Never read a different field's text.
            value = n == 0 ? "" : lastValue
        } else { discard(); return }

        let empty = value.isEmpty || value == "\n"
        let result = current.send.inspect(empty: empty, changed: value != lastValue, trigger: trigger,
                                          now: ProcessInfo.processInfo.systemUptime)
        if !empty {
            if value != lastValue {
                draft.observe(value)
                lastValue = value
            }
            if let caret {
                current.pending.removeAll { bind($0, caret: caret) }
            }
            current.pending.removeAll { Date().timeIntervalSince($0.metadata.at) > 0.35 }
        }
        switch result {
        case .submit(let action):
            submit(app: current.app, trigger: action)
        case .discard:
            discard()
        case .observe:
            guard !bound.isEmpty || !current.pending.isEmpty else { discard(); return }
            active = current
            let cadence = observer == nil ? 250 : 700
            schedule(milliseconds: current.send.settling ? 90 : (current.pending.isEmpty ? cadence : 45))
        }
    }
}
#endif
