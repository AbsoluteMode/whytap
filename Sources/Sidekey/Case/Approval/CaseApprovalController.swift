import Foundation

/// Queue of Case Approve prompts shown in the island, one at a time (FIFO).
///
/// Each prompt ignores keys and clicks until the keyboard has been quiet for
/// `armingDelay`: every key press seen while it is unarmed starts the wait
/// again, so a person typing in another app cannot answer it by accident. It is
/// denied as `.timedOut` after `timeout`. A prompt whose client went away (the
/// broker task is cancelled) is withdrawn and denied, never granted. After a
/// timed answer, waiting prompts of the same app and project are allowed by
/// that grant instead of being shown. The key tap exists only while the queue
/// is non-empty; without it (no Accessibility) the prompt is answered by click.
@MainActor
final class CaseApprovalController: ObservableObject, CaseApprovalPresenting {
    static let armingDelay: TimeInterval = 0.3
    static let timeout: TimeInterval = 60
    // Allow time to scroll through a large list before the 120s socket timeout.
    static let deletionTimeout: TimeInterval = 100

    typealias Schedule = (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void

    /// The prompt on screen.
    @Published private(set) var current: CaseApprovalRequest?
    /// Whether the visible prompt accepts answers yet.
    @Published private(set) var isArmed = false
    /// Prompts waiting behind the visible one.
    @Published private(set) var pendingCount = 0
    /// When the visible prompt is denied without an answer.
    @Published private(set) var deadline: Date?
    /// False when the key tap could not be installed; the prompt then works by click.
    @Published private(set) var keysAvailable = true
    /// Changes with every prompt shown, so the view starts each one fresh.
    @Published private(set) var promptSerial = 0
    @Published private(set) var isEditingMinutes = false
    @Published private(set) var selectedAgentIDs: Set<UUID> = []
    @Published private(set) var selectedTimedMinutes = CaseVaultPayload.defaultTimedApprovalMinutes
    /// The harness the user just allowed, shown for `connectedDuration` when
    /// no other prompt is waiting.
    @Published private(set) var connected: HarnessClient?
    static let connectedDuration: TimeInterval = 1.9

    @Published private(set) var keyDecision: ApprovalFeedback?
    private var feedbackTask: Task<Void, Never>?

    private struct Entry {
        let id: UUID
        let request: CaseApprovalRequest
        let continuation: CheckedContinuation<CaseApprovalOutcome, Never>
    }

    private let keyTap: CaseApprovalKeyIntercepting
    private let now: () -> Date
    private let schedule: Schedule
    private var active: Entry?
    private var queue: [Entry] = []
    private var cancelArming: (() -> Void)?
    private var cancelTimeout: (() -> Void)?
    private var cancelConnected: (() -> Void)?
    private var tapRunning = false

    init(keyTap: CaseApprovalKeyIntercepting? = nil,
         now: @escaping () -> Date = Date.init,
         schedule: Schedule? = nil) {
        self.keyTap = keyTap ?? CaseApprovalKeyTap()
        self.now = now
        self.schedule = schedule ?? { delay, work in
            let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            return { item.cancel() }
        }
    }

    /// Visible plus waiting prompts.
    var queuedCount: Int { (active == nil ? 0 : 1) + queue.count }

    var offersTimed: Bool {
        guard let current, current.harness == nil, current.projectsToDelete == nil, current.allowlist == nil else { return false }
        return CaseViewModel.timedApprovalRange.contains(current.timedMinutes)
    }

    private var recordingShortcut = false
    private var keysArmed: Bool {
        isArmed && !isEditingMinutes && (current?.harness != nil || !recordingShortcut)
    }

    var optionHeld: Bool { keysArmed && keyTap.optionHeld }

    func setRecordingShortcut(_ recording: Bool) {
        guard recordingShortcut != recording else { return }
        recordingShortcut = recording
        if let current, current.harness == nil { updateTap() }
    }

    private var answerMode: CaseApprovalKeyMode {
        if current?.harness != nil { return .connection }
        if current?.allowlist != nil || current?.projectsToDelete != nil { return .confirmation }
        return .keys(timed: offersTimed)
    }

    private func updateTap() {
        keyTap.setArmed(keysArmed, mode: answerMode)
    }

    func requestApproval(_ r: CaseApprovalRequest) async -> CaseApprovalOutcome {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // A client that left before its prompt was queued is never asked about.
                if Task.isCancelled {
                    continuation.resume(returning: .deny)
                    return
                }
                queue.append(Entry(id: id, request: r, continuation: continuation))
                if active == nil {
                    showNext()
                } else {
                    pendingCount = queue.count
                }
            }
        } onCancel: {
            // Runs after the entry is queued: both hop through the main actor in order.
            Task { @MainActor [weak self] in self?.withdraw(id) }
        }
    }

    /// The requester stays selected. Late actions from an earlier card cannot
    /// alter the next one, even if the same agent appears in both.
    func toggleAllowlistAgent(_ id: UUID, serial: Int) {
        guard acceptsAnswer, serial == promptSerial, let review = current?.allowlist,
              id != review.requesterID, review.agents.contains(where: { $0.id == id }) else { return }
        if !selectedAgentIDs.insert(id).inserted { selectedAgentIDs.remove(id) }
    }

    /// A click on one of the prompt's buttons. Ignored until the prompt is armed.
    func choose(_ outcome: CaseApprovalOutcome) {
        guard acceptsAnswer else { return }
        if case .allowTimed(let minutes) = outcome {
            guard offersTimed, CaseViewModel.timedApprovalRange.contains(minutes) else { return }
        }
        let isKeyRequest = active?.request.harness == nil
        resolve(outcome)
        // Only a person's choice reaches this path. Resolve first so a
        // queued prompt can take precedence, including after a timed grant.
        guard isKeyRequest, active == nil else { return }
        switch outcome {
        case .allow, .allowTimed: showDecision(allow: true)
        case .allowlist: break // The broker still needs to recheck scope and save.
        case .deny: showDecision(allow: false)
        case .timedOut: break
        }
    }

    func allowlistFinished(saved: Bool) {
        guard active == nil, connected == nil else { return }
        showDecision(allow: saved)
    }

    private func showDecision(allow: Bool) {
        let feedback = ApprovalFeedback(allow: allow)
        keyDecision = feedback
        feedbackTask = feedback.animate { [weak self, id = feedback.id] next in
            guard let self, self.keyDecision?.id == id else { return }
            if next == nil {
                self.feedbackTask = nil
            }
            self.keyDecision = next
        }
    }

    private func clearDecision() {
        guard keyDecision != nil else { return }
        feedbackTask?.cancel()
        feedbackTask = nil
        keyDecision = nil
    }

    func setTimedMinutes(_ minutes: Int) {
        guard active != nil, CaseViewModel.timedApprovalRange.contains(minutes) else { return }
        selectedTimedMinutes = minutes
    }

    /// Editing the duration suspends approval shortcuts, including Escape.
    func setEditingMinutes(_ editing: Bool) {
        guard active != nil, offersTimed, editing != isEditingMinutes else { return }
        isEditingMinutes = editing
        updateTap()
    }

    /// Answers the visible prompt and shows the next one.
    func resolve(_ outcome: CaseApprovalOutcome) {
        guard let entry = active else { return }
        switch outcome {
        case .allowlist(let ids):
            guard let review = entry.request.allowlist, ids == selectedAgentIDs,
                  ids.contains(review.requesterID), ids.isSubset(of: Set(review.agents.map(\.id))) else { return }
        case .allow, .allowTimed:
            guard entry.request.allowlist == nil else { return }
        case .deny, .timedOut: break
        }
        clearTimers()
        active = nil
        isEditingMinutes = false
        entry.continuation.resume(returning: outcome)
        if case .allowTimed(let minutes) = outcome, CaseViewModel.timedApprovalRange.contains(minutes) {
            allowWaiting(coveredBy: entry.request)
        }
        if queue.isEmpty {
            selectedAgentIDs = []
            if outcome == .allow, let harness = entry.request.harness { showConnected(harness) }
            current = nil
            isArmed = false
            deadline = nil
            pendingCount = 0
            stopTap()
        } else {
            showNext()
        }
    }

    private func showConnected(_ harness: HarnessClient) {
        cancelConnected?()
        connected = harness
        cancelConnected = schedule(Self.connectedDuration) { [weak self] in
            self?.connected = nil
            self?.cancelConnected = nil
        }
    }

    /// Denies every prompt, visible and waiting (app quit).
    func cancelAll() {
        clearDecision()
        let waiting = queue
        queue.removeAll()
        resolve(.deny)
        for entry in waiting { entry.continuation.resume(returning: .deny) }
    }

    /// A key press seen by the tap while the prompt is not armed yet: the person
    /// is typing, so the quiet period starts over.
    func noteTyping() {
        guard active != nil, !isArmed else { return }
        scheduleArming()
    }

    // MARK: - Private

    /// The prompt's client disconnected: deny it without showing or granting anything.
    private func withdraw(_ id: UUID) {
        if active?.id == id {
            resolve(.deny)
        } else if let index = queue.firstIndex(where: { $0.id == id }) {
            let entry = queue.remove(at: index)
            pendingCount = queue.count
            entry.continuation.resume(returning: .deny)
        }
    }

    /// Waiting prompts of the app and project that just got a timed grant are
    /// covered by it, so they are allowed instead of asking again.
    private func allowWaiting(coveredBy granted: CaseApprovalRequest) {
        guard let appID = granted.appID, let projectID = granted.projectID else { return }
        func isCovered(_ entry: Entry) -> Bool {
            entry.request.projectsToDelete == nil && entry.request.allowlist == nil
                && entry.request.appID == appID && entry.request.projectID == projectID
        }
        let covered = queue.filter(isCovered)
        guard !covered.isEmpty else { return }
        queue.removeAll(where: isCovered)
        pendingCount = queue.count
        for entry in covered { entry.continuation.resume(returning: .allow) }
    }

    /// Armed only by the arming timer, which fires after `armingDelay` without key presses.
    private var acceptsAnswer: Bool { active != nil && isArmed }

    private func handleKey(_ key: CaseApprovalKey) {
        guard keysArmed else { return }
        switch key {
        case .yes: choose(current?.allowlist == nil ? .allow : .allowlist(selectedAgentIDs))
        case .no: choose(.deny)
        case .escape:
            if answerMode.accepts(.escape, flags: []) { choose(.deny) }
        case .timed: choose(.allowTimed(minutes: selectedTimedMinutes))
        }
    }

    private func showNext() {
        guard !queue.isEmpty else { return }
        let entry = queue.removeFirst()
        // A new question replaces the confirmation of the previous answer.
        clearDecision()
        cancelConnected?()
        cancelConnected = nil
        connected = nil
        active = entry
        let shown = now()
        isArmed = false
        isEditingMinutes = false
        pendingCount = queue.count
        let longReview = entry.request.projectsToDelete != nil || entry.request.allowlist != nil
        let duration = longReview ? Self.deletionTimeout : Self.timeout
        deadline = shown.addingTimeInterval(duration)
        promptSerial += 1
        selectedAgentIDs = entry.request.allowlist.map { [$0.requesterID] } ?? []
        current = entry.request
        selectedTimedMinutes = entry.request.timedMinutes
        startTapIfNeeded()
        updateTap()
        // Timers carry their prompt's serial, so a late one never touches the next prompt.
        let serial = promptSerial
        cancelTimeout = schedule(duration) { [weak self] in
            guard let self, self.promptSerial == serial else { return }
            self.resolve(.timedOut)
        }
        scheduleArming()
    }

    /// (Re)starts the quiet period after which the visible prompt accepts answers.
    private func scheduleArming() {
        cancelArming?()
        let serial = promptSerial
        cancelArming = schedule(Self.armingDelay) { [weak self] in
            guard let self, self.active != nil, self.promptSerial == serial else { return }
            self.isArmed = true
            self.updateTap()
        }
    }

    private func startTapIfNeeded() {
        guard !tapRunning else { return }
        do {
            try keyTap.start(
                onKey: { [weak self] key in self?.handleKey(key) },
                onUnarmedKeyDown: { [weak self] in self?.noteTyping() })
            tapRunning = true
            keysAvailable = true
        } catch {
            keysAvailable = false
        }
    }

    private func stopTap() {
        updateTap()
        guard tapRunning else { return }
        keyTap.stop()
        tapRunning = false
    }

    private func clearTimers() {
        cancelArming?()
        cancelTimeout?()
        cancelArming = nil
        cancelTimeout = nil
    }
}

/// The same island prompt and queue ask whether a coding harness may use
/// Whytap: one prompt at a time, the same quiet-keyboard arming and timeout.
// WHY: .project-docs/decisions/2026-11-20-harness-access.md
extension CaseApprovalController: HarnessAccessPresenting {
    func requestAccess(for client: HarnessClient) async -> HarnessAccessOutcome {
        var request = CaseApprovalRequest(
            appName: client.name, projectName: "", keyNames: [], command: "", timedMinutes: 0)
        request.harness = client
        switch await requestApproval(request) {
        case .allow, .allowTimed: return .allow
        case .deny, .allowlist: return .deny
        case .timedOut: return .timedOut
        }
    }
}
