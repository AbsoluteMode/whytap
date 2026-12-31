import Combine
import Foundation
import os.log

@MainActor
final class AskResponseStore: ObservableObject {
    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "agent.sse")

    @Published private(set) var status: AgentLocalStatus = .ready
    @Published private(set) var summary: String = ""
    @Published private(set) var streamingText: String = ""
    @Published private(set) var blocks: [UIBlock] = []
    @Published private(set) var sources: [Source] = []
    private(set) var currentToolLabel: String?
    /// The running request's plan, kept beside its answer.
    @Published private(set) var taskSteps: [AgentTaskStep] = []
    private(set) var answerTurnID: String?
    /// A local identity for pointer presses, including replies without a provider turn ID.
    private(set) var closeButtonID = UUID()
    @Published private(set) var liveCards: [LiveAnswerCard] = []
    /// The submitted request for this answer, copied with the card when a later turn starts.
    @Published private(set) var chatTitle: String?
    @Published private(set) var errorCode: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var isErrorRetryable: Bool = false
    @Published private(set) var streamCompleted: Bool = false

    /// The permission ask awaiting a response — always the HEAD of
    /// `permissionQueue`. Published so the UI re-renders when the head changes.
    /// Settable for backward compatibility, but writes should go through the
    /// queue mutators below; the UI only reads it.
    @Published var pendingPermission: PermissionPrompt?
    let approvalKeys = AgentApprovalKeys()
    var liveReviewID: String?
    // A reply can synchronously unblock the next request or finish the turn.
    // Keep the choice visible, but never let the hidden queue head accept input.
    @Published private(set) var approvalFeedback: ApprovalFeedback?
    private var feedbackTask: Task<Void, Never>?
    private(set) var actionCompleted = false
    private(set) var actionDetail: AgentActionDetail?
    private var declinedAction = false
    private var answeredPermission: PermissionPrompt?
    var displayedPermission: PermissionPrompt? { answeredPermission ?? pendingPermission }
    var actionablePermission: PermissionPrompt? { approvalFeedback == nil ? pendingPermission : nil }

    /// FIFO of un-answered `can_use_tool` asks. Claude batches parallel
    /// control_requests in ONE turn (e.g. several Bash calls), each with its
    /// own request_id, all awaiting a `control_response` on stdin. The old
    /// single-slot `pendingPermission` was overwritten by each new ask, so
    /// every request but the last was silently dropped — never answered — and
    /// claude blocked on stdin forever waiting for the missing responses.
    /// The queue surfaces them one at a time (head -> `pendingPermission`),
    /// answers in arrival order, and `reset()` / `denyAllPending()` write a
    /// deny `control_response` for EVERY queued id so the CLI is never wedged.
    private var permissionQueue: [PermissionPrompt] = []

    var onPermissionDecision: ((String, PermissionDecision) -> Void)?

    /// Answer buffers for the CLI event stream. A turn that streams its
    /// answer via `summaryDelta`/`blockComplete` leaves both empty and drives
    /// `streamingText` directly.
    /// `narrationBuffer` accumulates `.narrationDelta` (hidden fallback);
    /// `pendingFinalAnswer` holds the canonical `.finalAnswer`. Whichever is
    /// set is revealed into `streamingText` at `done` (final wins).
    private var showingPreview = false
    private var narrationBuffer = ""
    private var pendingFinalAnswer = ""

    // A label can retract a preview. Keep only the latest value for that
    // decision, with no per-character timer or visible activity card.
    private func recordActivity(_ text: String) {
        currentToolLabel = text.isEmpty ? nil : text
    }

    /// Keep the user's complete display text. The view bounds the header, so
    /// a correction near the end of a long request is still available.
    func showTitle(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        chatTitle = trimmed.isEmpty ? nil : trimmed
    }

    func consume(
        _ stream: AsyncStream<AgentSSEEvent>,
        onFirstBlock: @escaping () -> Void = {},
        onErrorEvent: @escaping () -> Void = {},
        onCompletionEvent: @escaping () -> Void = {},
        onToolEvent: @escaping (String) -> Void = { _ in },
        onVoiceTranscript: @escaping (String) -> Void = { _ in },
        /// Stage 0b: receives the provider-issued `turn_id` from the first
        /// event (`started`) so the controller can correlate its per-turn
        /// bookkeeping and log lines. Fires exactly once per stream when the
        /// provider honours its contract; absent if the stream errors before
        /// the first event lands.
        onStartedEvent: @escaping (_ turnId: String) -> Void = { _ in },
        onPermissionRequest: ((PermissionPrompt) -> Void)? = nil,
        onFirstResponse: (() -> Void)? = nil,
        onKeepListening: ((LiveSilence) -> Void)? = nil,
        isCurrentStream: () -> Bool = { true }
    ) async {
        var didCallFirstBlock = false
        // Error is terminal — once it fires, a trailing `done` must not wipe
        // the visible error state. Backends emit error+done as a paired
        // terminator; without this flag the user sees the streaming preview
        // disappear after a flicker of "thinking..." with no failure surfaced.
        var didFireError = false
        var pendingAction = false
        var pendingDetail: AgentActionDetail?
        var startResponse = onFirstResponse
        var pendingTurnID: String?
        for await event in stream {
            // A CLI may deliver buffered events after dismissal or a project
            // switch. Reject them before touching the shared response/history.
            guard !Task.isCancelled, isCurrentStream() else { return }
            // Live can still decide to stay silent after receiving a
            // provider turn ID. Preserve the previous answer and its Shot
            // until there is real work to show, including a genuine error.
            if let start = startResponse {
                switch event {
                case .started, .keepListening: break
                default:
                    startResponse = nil
                    start()
                    answerTurnID = pendingTurnID
                }
            }
            switch event {
            case .keepListening(let silence):
                onKeepListening?(silence)
                return
            case .answerPreview(let text):
                let preview = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !preview.isEmpty && AgentActionReceipt.marker.hasPrefix(preview) {
                    clearPreview()
                    continue
                }
                // Withhold fenced data until we know whether it contains actionable JSON.
                let visible = text.components(separatedBy: "```").first ?? ""
                if visible != streamingText {
                    streamingText = visible
                    showingPreview = true
                }
            case .toolExecuting(let tool, let label):
                pendingAction = false
                clearPreview()
                os_log(
                    "sse tool.executing tool=%{public}@ label_chars=%{public}d",
                    log: Self.log, type: .info,
                    tool, label.count
                )
                recordActivity(label)
                status = .thinking
                onToolEvent(tool)
            case .taskSteps(let steps):
                pendingAction = false
                clearPreview()
                status = .thinking
                if taskSteps != steps { taskSteps = steps }
            case .summaryDelta(let text):
                if !text.isEmpty, approvalFeedback?.inline == true { clearApprovalFeedback() }
                status = .thinking
                summary += text
                streamingText += text
            case .narrationDelta(let text):
                // Keep internal narration separate from the visible answer.
                // Only surfaced at `done` as a fallback if no finalAnswer landed.
                status = .thinking
                narrationBuffer += text
            case .actionDetail(let detail):
                pendingDetail = detail
            case .actionCompleted:
                clearPreview()
                // Codex exec can send several candidate messages. Only the last is final.
                pendingFinalAnswer = ""
                pendingAction = true
            case .finalAnswer(let text):
                pendingAction = false
                // Canonical final answer; replaces any prior candidate. Stays
                // hidden until `done` reveals it (steps now, clean final at end).
                status = .thinking
                pendingFinalAnswer = text
            case .blockComplete(let block):
                pendingAction = false
                status = .thinking
                if case .textAnswer(let answer) = block {
                    // Backfill the visible stream with the canonical body
                    // — guards against the rare case where deltas dropped
                    // or arrived out of order so the user still sees the
                    // full answer once the block lands. The block ALSO
                    // stays in `blocks` for history persistence; the
                    // response panel filters textAnswer out of the
                    // on-screen block list and renders Pill 2 from
                    // `streamingText`.
                    if streamingText.count < answer.body.count {
                        streamingText = answer.body
                    }
                } else if case .usefulLinks = block {
                    // The model emits useful_links as a trailing ```json
                    // fenced block at the end of its prose. By the time
                    // we see block.complete(useful_links), the event mapper
                    // has already extracted the JSON, but our locally
                    // accumulated `streamingText` still carries the
                    // fence. Strip it so Pill 2 reads as clean prose.
                    // If a textAnswer block lands later it'll backfill
                    // to the canonical body anyway, so this strip is
                    // best-effort and idempotent.
                    streamingText = Self.strippingTrailingJSONFence(from: streamingText)
                }
                // All other non-textAnswer blocks (entityCard, metricCard,
                // searchResults, entityList, state.*) leave streamingText
                // alone. Earlier we cleared it on every non-textAnswer
                // block, which deleted Sonnet's accumulated prose
                // whenever a sibling block landed first — visible as an
                // empty Pill 2 next to chips / cards when Sonnet didn't
                // emit a follow-up textAnswer.
                // Dedup back-to-back identical blocks. Some backends emit
                // a `block.complete` twice for the same payload during
                // fast turns (parse retry, stream restart, etc.) and the
                // user sees the same text twice on screen. Drop the
                // duplicate when it's adjacent to its twin — non-adjacent
                // repeats are still appended because a user could legit
                // ask "say it again" mid-turn.
                if blocks.last != block {
                    blocks.append(block)
                }
                if !didCallFirstBlock {
                    didCallFirstBlock = true
                    onFirstBlock()
                }
            case .done(let sources):
                clearPreview()
                self.sources = sources
                currentToolLabel = nil
                if !didFireError {
                    actionCompleted = pendingAction && !declinedAction && pendingPermission == nil
                        && pendingFinalAnswer.isEmpty && streamingText.isEmpty && blocks.isEmpty && sources.isEmpty
                    actionDetail = actionCompleted ? pendingDetail : nil
                    if actionCompleted {
                        clearApprovalFeedback()
                        narrationBuffer = ""
                    }
                    // Reveal the captured final answer (or the narration
                    // fallback) into the pill now. A turn that streamed its
                    // answer via summaryDelta leaves both buffers empty and
                    // owns streamingText itself, so this never clobbers a
                    // streamed answer.
                    let localFinal = !pendingFinalAnswer.isEmpty ? pendingFinalAnswer
                        : (!narrationBuffer.isEmpty ? narrationBuffer : nil)
                    if let localFinal {
                        if approvalFeedback?.inline == true { clearApprovalFeedback() }
                        streamingText = localFinal
                        summary = localFinal
                    }
                    errorCode = nil
                    errorMessage = nil
                    isErrorRetryable = false
                    status = .ready
                }
                // Declining one Google read can cancel sibling requests
                // while their cards are queued. Retire them after checking
                // for an outstanding approval above, before the UI completes.
                denyAllPending()
                streamCompleted = true
                onCompletionEvent()
            case .error(let code, let message, let retryable):
                // The native turn deadline can expire while a card is open.
                if code == "native_agent" { denyAllPending() }
                // A fast failure can arrive while the approval check is still
                // visible. It must not cover the result or suggest success.
                if approvalFeedback?.allow == true { clearApprovalFeedback() }
                didFireError = true
                currentToolLabel = nil
                // The plan stays and shows where the work stopped.
                taskSteps = taskSteps.map { $0.state == .active ? .init(title: $0.title, state: .failed) : $0 }
                errorCode = code
                errorMessage = message
                isErrorRetryable = retryable
                streamingText = ""
                streamCompleted = true
                status = .failed
                onErrorEvent()
                onCompletionEvent()
            case .voiceTranscript(let text):
                os_log(
                    "sse voice.transcript chars=%{public}d",
                    log: Self.log,
                    type: .info,
                    text.count
                )
                onVoiceTranscript(text)
            case .started(let turnId, _, _):
                // Only the exact turn can display its transient Shot.
                if startResponse == nil { answerTurnID = turnId }
                else { pendingTurnID = turnId }
                // The controller owns `turn_id` for per-turn correlation. Logs
                // turn_id at info level (PII-free random hex) so log lines
                // from the same turn can be matched up when the user
                // forwards a diagnostic.
                os_log(
                    "sse started turn_id=%{public}@",
                    log: Self.log, type: .info,
                    turnId
                )
                onStartedEvent(turnId)
            case .permissionRequest(let id, let toolName, let summary, let inputJSON):
                let prompt = PermissionPrompt(id: id, toolName: toolName, summary: summary, inputJSON: inputJSON)
                // Enqueue; head surfaces in the pill. A parallel batch lands as
                // several events back-to-back — all but the head wait their turn
                // instead of clobbering each other.
                permissionQueue.append(prompt)
                syncPendingPermissionHead()
                onPermissionRequest?(prompt)
            case .statusNarration(let text):
                os_log(
                    "sse status.narration label_chars=%{public}d",
                    log: Self.log, type: .info, text.count
                )
                recordActivity(text)
                status = .thinking
            }
        }
    }

    /// Answers the head ask, dequeues it, and surfaces the next (if any).
    /// Writing the decision back through `onPermissionDecision` is what frees
    /// the CLI: it forwards to the active provider's `respondToPermission`,
    /// which writes the `control_response` line to the child's stdin.
    func respond(to prompt: PermissionPrompt, allow: Bool) {
        guard approvalFeedback == nil, permissionQueue.first == prompt else { return }
        let feedback = ApprovalFeedback(allow: allow, inline: liveReviewID == prompt.id,
                                        voice: approvalKeys.spokenRequestID == prompt.id)
        answeredPermission = prompt
        approvalFeedback = feedback
        // A Live reply or the next question should never sit behind the
        // separate, long-lived result indicator used by a closed microphone.
        if feedback.inline {
            feedbackTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(360)) } catch { return }
                guard self?.approvalFeedback?.id == feedback.id else { return }
                self?.clearApprovalFeedback()
            }
        } else {
            feedbackTask = feedback.animate { [weak self, id = feedback.id] next in
                guard let self, self.approvalFeedback?.id == id else { return }
                if next == nil {
                    self.feedbackTask = nil
                    self.answeredPermission = nil
                }
                self.approvalFeedback = next
            }
        }
        decide(allow ? .allow(inputJSON: prompt.inputJSON) : .deny(message: "User declined in Whytap"))
    }

    func decide(_ decision: PermissionDecision) {
        guard !permissionQueue.isEmpty else { return }
        if case .deny = decision { declinedAction = true }
        let head = permissionQueue.removeFirst()
        syncPendingPermissionHead()
        onPermissionDecision?(head.id, decision)
    }

    /// Denies EVERY queued ask (head + backlog) and clears the queue. Used by
    /// `reset()` and by the controller's dismiss / cancel handlers: a turn torn
    /// down with un-answered permissions would leave the CLI blocked on stdin
    /// forever, so each pending id gets an explicit deny `control_response`.
    /// Idempotent — a no-op when the queue is already empty.
    func denyAllPending() {
        guard !permissionQueue.isEmpty else { return }
        let pending = permissionQueue
        permissionQueue.removeAll()
        syncPendingPermissionHead()
        for prompt in pending {
            onPermissionDecision?(prompt.id, .deny(message: "User declined in Whytap"))
        }
    }

    /// Mirrors the queue head into the published `pendingPermission` so the
    /// pill always shows exactly one ask (or none).
    private func syncPendingPermissionHead() {
        // An inline decision is transient. A different, independent
        // question must be able to arm at once, using its own ticket.
        if !permissionQueue.isEmpty, approvalFeedback?.inline == true { clearApprovalFeedback() }
        if pendingPermission != permissionQueue.first { approvalKeys.dismiss() }
        pendingPermission = permissionQueue.first
    }

    private func clearPreview() {
        if showingPreview { streamingText = ""; showingPreview = false }
    }

    private func clearApprovalFeedback() {
        feedbackTask?.cancel()
        feedbackTask = nil
        answeredPermission = nil
        approvalFeedback = nil
    }

    // WHY: .project-docs/decisions/2026-12-26-agent-live.md
    /// The question is the heading of a result. It never creates a card by
    /// itself. Internal tool names and action receipts are not user replies.
    var hasAnswerContent: Bool {
        !streamingText.isEmpty || !blocks.isEmpty || !taskSteps.isEmpty || errorMessage != nil
    }

    /// A real new result takes the lower slot immediately, even before the
    /// turn finishes. A tool call alone leaves both previous results intact.
    var showsPendingAnswer: Bool {
        currentLiveCard == nil && (hasAnswerContent || displayedPermission != nil)
    }

    /// Before the first tool the previous result still owns the main slot.
    /// After that it lives in a snapshot. Neither belongs to the running job.
    var showsOnlySavedLiveAnswers: Bool {
        !showsPendingAnswer && approvalFeedback == nil && !visibleLiveCards.isEmpty
    }

    var visibleLiveCards: [LiveAnswerCard] {
        guard displayedPermission == nil, status != .failed else { return [] }
        guard showsPendingAnswer else { return liveCards }
        return companion(among: liveCards).map { [$0] } ?? []
    }

    /// One earlier card can stay beside a new answer: the last one, or the
    /// one above it if the Agent chose it. Closing the last card alone
    /// never brings the older one back.
    private func companion(among cards: [LiveAnswerCard], closing: Set<String> = []) -> LiveAnswerCard? {
        cards.last { card in
            !closing.contains(card.id) && (card.stillNeeded == true || (card === cards.last && card.staysBesideNext))
        }
    }

    var currentLiveCard: LiveAnswerCard? {
        guard displayedPermission == nil, streamCompleted, status == .ready,
              let last = liveCards.last, last.turn == answerTurnID else { return nil }
        return last
    }

    // A new turn can have two saved results while its own tools are
    // running. Keep both interactive until a visible result displaces one.
    func isVisibleSnapshot(_ card: LiveAnswerCard) -> Bool {
        card !== currentLiveCard && visibleLiveCards.contains { $0 === card }
    }

    var previousLiveCard: LiveAnswerCard? {
        guard displayedPermission == nil, status != .failed else { return nil }
        return currentLiveCard == nil ? liveCards.last : liveCards.dropLast().last
    }

    /// Internal activity only. A tool cannot replace an answer.
    func showActivity(_ text: String) {
        guard !streamCompleted, status != .ready, status != .failed, streamingText.isEmpty else { return }
        recordActivity(text)
    }

    /// Only completed presentation data moves between slots. Never copy
    /// action authority, permission queues or a nested registry.
    private func showAnswer(from source: AskResponseStore) {
        answerTurnID = source.answerTurnID
        closeButtonID = source.closeButtonID
        summary = source.summary
        streamingText = source.streamingText
        blocks = source.blocks
        sources = source.sources
        taskSteps = source.taskSteps
        chatTitle = source.chatTitle
        streamCompleted = true
    }

    @discardableResult
    func saveLiveAnswer(session: String, closing: Set<String>, local: Bool = false) -> LiveAnswerCard? {
        guard streamCompleted, status == .ready, pendingPermission == nil, let turn = answerTurnID else { return nil }
        // A verified action adds a reply to the conversation without a
        // new card. Existing cards must still refer to their own replies.
        guard hasAnswerContent else {
            if actionCompleted, !local {
                if !closing.isEmpty { liveCards.removeAll { $0.session == session && closing.contains($0.id) } }
                for card in liveCards where card.session == session {
                    if let age = card.turnsAgo { card.turnsAgo = age + 1 }
                }
                // The first action often uses the answer above it. By the
                // second one plain text is history.
                liveCards.removeAll { card in
                    guard card.session == session, !card.staysBesideNext else { return false }
                    return card.content.taskSteps.first?.isLaunchReceipt == true || (card.turnsAgo ?? 0) > 1
                }
            }
            return nil
        }
        let shot = AgentWorkspace.installed?.preview.flatMap { $0.turn == turn ? $0.id : nil }
        let snapshot = AskResponseStore()
        snapshot.showAnswer(from: self)
        let next = LiveAnswerCard(session: session, turn: turn, shot: shot, content: snapshot, local: local)
        // A new answer replaces the last one, and a new revision replaces its
        // old Shot.
        // WHY: .project-docs/decisions/2026-12-28-agent-live-speed.md
        let earlier = liveCards.filter { $0.session == session && $0.turn != turn }
        let previous = companion(among: earlier, closing: closing).flatMap {
            (shot == nil || $0.shot != shot) && !$0.superseded(by: next) ? $0 : nil
        }
        if !local, let previous, let age = previous.turnsAgo { previous.turnsAgo = age + 1 }
        liveCards = [previous, next].compactMap { $0 }
        return next
    }

    func dismissLiveCards(_ ids: Set<String>) {
        guard !ids.isEmpty, displayedPermission == nil else { return }
        let removesCurrent = currentLiveCard.map { ids.contains($0.id) } == true
        liveCards.removeAll { ids.contains($0.id) }
        guard removesCurrent else { return }
        restoreLiveAnswers()
    }

    /// Completed text turns and errors can be visible without a saved Live card.
    var standaloneCloseID: UUID? {
        guard showsPendingAnswer, displayedPermission == nil, approvalFeedback == nil,
              streamCompleted || status == .failed else { return nil }
        return closeButtonID
    }

    /// Resolve the press again on release. A new answer, a streaming preview
    /// or a permission prompt may have taken the same space in the meantime.
    func dismissAnswer(_ id: UUID) {
        guard displayedPermission == nil, approvalFeedback == nil else { return }
        if let card = visibleLiveCards.first(where: { $0.content.closeButtonID == id }) {
            dismissLiveCards([card.id])
        } else if id == standaloneCloseID {
            liveCards = visibleLiveCards
            restoreLiveAnswers()
        }
    }

    func restoreLiveAnswers() {
        reset(keepingLiveCards: true)
        if let latest = liveCards.last { showAnswer(from: latest.content) }
    }

    func reset(keepingLiveCards: Bool = false) {
        closeButtonID = UUID()
        if !keepingLiveCards && !liveCards.isEmpty { liveCards = [] }
        answerTurnID = nil
        clearApprovalFeedback()
        clearPreview()
        // Deny any un-answered permission asks before tearing down so the CLI
        // is never left blocked on stdin (the single-slot version never
        // cleared pendingPermission here at all). denyAllPending() also clears
        // the published head.
        denyAllPending()
        actionCompleted = false
        actionDetail = nil
        declinedAction = false
        status = .ready
        summary = ""
        streamingText = ""
        narrationBuffer = ""
        pendingFinalAnswer = ""
        blocks = []
        sources = []
        if !taskSteps.isEmpty { taskSteps = [] }
        currentToolLabel = nil
        chatTitle = nil
        errorCode = nil
        errorMessage = nil
        isErrorRetryable = false
        streamCompleted = false
    }

    func markLocalStatus(_ status: AgentLocalStatus) {
        guard status != .ready && status != .failed else {
            self.status = status
            return
        }
        self.status = status
        streamingText = ""
        currentToolLabel = nil
        errorCode = nil
        errorMessage = nil
        isErrorRetryable = false
        streamCompleted = false
    }

    func markError(_ error: AgentClientError, code: String? = nil) {
        status = .failed
        streamingText = ""
        currentToolLabel = nil
        errorCode = code ?? error.code
        errorMessage = error.description
        isErrorRetryable = error.retryable
    }

    func markErrorBlock(_ block: StateErrorBlock) {
        status = .failed
        summary = ""
        streamingText = ""
        blocks = [.stateError(block)]
        sources = []
        currentToolLabel = nil
        errorCode = block.code
        errorMessage = block.message
        isErrorRetryable = block.retryable
        streamCompleted = true
    }

    /// Test hook — flips `streamCompleted` and `.ready` status so unit tests
    /// can simulate the "agent finished" state without driving a full
    /// `AsyncStream`. Equivalent to a `done` event with no sources.
    func markStreamCompletedForTesting() {
        status = .ready
        streamCompleted = true
    }

    /// Strips a trailing fenced JSON code block (`​```json …`​) from `text`,
    /// returning the prose that precedes it. Used when `block.complete`
    /// for `useful_links` lands — the event mapper has already extracted the
    /// JSON payload, but our locally accumulated `streamingText` still has
    /// the fence the model emitted in its answer.
    ///
    /// Match is best-effort by prefix: any of `​```json`, `​```\n{`, `​```{`
    /// starting somewhere in `text` is treated as the boundary. If no
    /// fence is found the input is returned unchanged.
    ///
    /// `internal` (not `private`) so the unit tests can pin the exact
    /// stripping behaviour without driving a full `consume(_:)` round.
    static func strippingTrailingJSONFence(from text: String) -> String {
        let patterns = ["```json", "```\n{", "```{"]
        for pattern in patterns {
            if let range = text.range(of: pattern) {
                return String(text[..<range.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }
}
