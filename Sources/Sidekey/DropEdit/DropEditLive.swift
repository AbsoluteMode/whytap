import Foundation

/// Only a rejected Edit response may request a constrained reply. This flag
/// follows one inference task, never another feature using the same server.
enum DropEditRepair {
    @TaskLocal static var active = false
}

/// Stop ends capture. Settle pending work, then review the complete
/// instruction against the confirmed draft before closing the editor.
/// WHY: docs/decisions/2026-12-24-continuous-drop-edit.md
@MainActor
final class DropEditLive {
    typealias Context = DropEditSession.Context
    typealias Result = DropEditRequest.Result

    /// A failed local check can resume the same operation while recording.
    /// A provider failure never authorizes replay of that operation.
    struct FieldUnavailable: Error {
        let check: DropEditTarget.Check
    }

    struct Input {
        let previous: String
        let speech: String
        let precedingCommand: String?
        let rebased: Bool
        var continuationOnly = false
        var original: String?
        var recordingEnded: Bool { original != nil }

        func validated(_ answer: Result) throws -> Result {
            // A re-decoded command already changed this field. Treating the
            // entire take as a fresh continuation would paste that command.
            if rebased && answer.action == .append {
                guard continuationOnly, answer.text.utf16.starts(with: previous.utf16) else {
                    throw DropEditRequest.Failure.invalid(.rebase)
                }
                // The recognizer corrected an earlier continuation. Replace
                // its already visible version instead of adding it twice.
                return Result(action: .edit, text: answer.text, chunk: nil, formatting: .plain)
            }
            return answer
        }
    }

    /// The cursor through speech advances only after reading back a write.
    static func input(for text: String, in context: Context, mode: TranscriptionMode) -> Input? {
        let switched = context.liveMode.map { $0 != mode } ?? false
        switch switched ? .revised : DropEditSpeechProgress.delta(applied: context.liveSpeech, current: text) {
        case .unchanged:
            return nil
        case .continuation(let suffix):
            return Input(previous: context.target.previousDictation, speech: suffix,
                         precedingCommand: context.liveSpeech.isEmpty ? nil : context.liveSpeech, rebased: false)
        case .revised:
            let original = context.liveOriginal ?? context.target
            guard original.range.location == context.target.range.location else { return nil }
            return Input(previous: original.previousDictation, speech: text, precedingCommand: nil,
                         rebased: context.liveOriginal != nil || !context.liveSpeech.isEmpty,
                         continuationOnly: context.continuationOnly)
        }
    }

    private let session: DropEditSession
    private let engine: AutoPasteEngine
    private let turnID: String
    private let mode: () -> TranscriptionMode
    private let isCurrent: () -> Bool
    private let infer: (Input, Context, TranscriptionMode) async throws -> Result
    private static let pauseSeconds: TimeInterval = 0.35
    private var pause: DropAutoStopRule
    private var wordsChangedAt: TimeInterval?
    private var lastLevel: Float?
    private var levelChangedAt: TimeInterval?
    private var settled = false
    private var repairUsed = false
    private var heardWords = false
    private(set) var didFinishSilently = false
    private var sentence: (words: String, since: TimeInterval)?
    private var speech = ""
    private(set) var incompleteWindow = false
    private var needsOverlap = false
    private var unconfirmedSpeech: String?
    private(set) var interruptedSpeech: String?
    private enum Phase { case recording, stopped, finishing, retired }
    private var phase = Phase.recording
    private var stoppedMode: TranscriptionMode?
    private var selectedMode: TranscriptionMode { stoppedMode ?? mode() }
    private var completion: Task<Void, Never>?
    private var quiet = false
    private var monitor: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var writing = false

    /// Only one phrase can own the verified draft. The recognizer keeps
    /// updating speech while this request runs. Never queue a second edit
    /// against a draft whose first replacement has not been read back.
    private final class Phrase {
        let words: String
        let mode: TranscriptionMode
        var answer: Result?
        var running = false
        var hasFollowingWords = false
        var matchesSpeech = true
        var writeRefused = false
        var unanswered = false
        var repairable = false
        var provisionalAppend = false
        var finalReview = false
        // A failed field read consumes neither the request nor a cached
        // answer. Limit subsequent probes to the normal pause cadence.
        var nextFieldProbe: TimeInterval?

        init(_ words: String, _ mode: TranscriptionMode) {
            self.words = words
            self.mode = mode
        }
    }
    private var phrase: Phrase?
    private var bound: Context?

    /// With an empty final, account for any possible write so an
    /// unconfirmed insertion still gets its warning and cannot be replayed.
    var appliedSpeech: String? {
        if let unconfirmedSpeech { return unconfirmedSpeech }
        guard let bound, !bound.liveSpeech.isEmpty else { return nil }
        return bound.liveSpeech
    }

    init(session: DropEditSession, engine: AutoPasteEngine, turnID: String, now: TimeInterval,
         mode: @escaping () -> TranscriptionMode, isCurrent: @escaping () -> Bool,
         infer: @escaping (Input, Context, TranscriptionMode) async throws -> Result) {
        self.session = session
        self.engine = engine
        self.turnID = turnID
        self.mode = mode
        self.isCurrent = isCurrent
        self.infer = infer
        pause = DropAutoStopRule(now: now, quietAfterSpeech: Self.pauseSeconds)
    }

    func monitorMicrophone(onVerified: @escaping @MainActor () throws -> Void,
                           level: @escaping @MainActor () -> Float) {
        monitor = Task { [weak self] in
            guard let context = await self?.session.claim(turnID: self?.turnID),
                  self?.phase == .recording, self?.isCurrent() == true, !Task.isCancelled,
                  !context.isNewDraft, await context.target.readyForMonitoring(),
                  self?.phase == .recording, self?.isCurrent() == true, !Task.isCancelled
            else { return }
            do { try onVerified() } catch {
                // Without a cancel gesture, leave the original draft alone.
                self?.cancel()
                return
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard let self, self.phase == .recording, self.isCurrent() else { return }
                self.sample(level: level(), now: ProcessInfo.processInfo.systemUptime)
            }
        }
    }

    func receive(_ text: String, shifted: Bool = false, now: TimeInterval) {
        // The on-device decoder can still publish its last preview after
        // Stop. That preview must never be salvaged as a complete command.
        if shifted { incompleteWindow = true }
        if !heardWords && text.contains(where: { !$0.isWhitespace }) { heardWords = true }
        guard phase == .recording else { return }
        let current = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed: String
        if shifted {
            guard let joined = DropEditSpeechProgress.joined(speech, window: current) else {
                // One clipped preview can be followed by a usable window.
                // Keep listening, but do not replay part of an old command.
                needsOverlap = true
                supersede()
                return
            }
            trimmed = joined
        } else {
            trimmed = current
        }
        needsOverlap = false
        guard updateSpeech(trimmed) else { return }
        pause.transcriptChanged(trimmed, now: now)
        wordsChangedAt = now
        settled = false
        quiet = false
        // Track the end of a sentence independently of its still-changing
        // successor. The prefix must survive the same stability interval.
        let prefix = DropEditSpeechProgress.completedPrefix(in: trimmed)
        if prefix != sentence?.words {
            sentence = prefix.map { ($0, now) }
        }
    }

    /// The last recognition result follows the same prefix rules as a
    /// live preview. Punctuation alone never invalidates a request.
    @discardableResult
    private func updateSpeech(_ trimmed: String) -> Bool {
        guard trimmed != speech else { return false }
        // A provider can keep adjusting case or trailing punctuation
        // during silence, even before there is a first request.
        if !speech.isEmpty, !trimmed.isEmpty,
           DropEditSpeechProgress.delta(applied: speech, current: trimmed) == .unchanged {
            speech = trimmed
            return false
        }
        speech = trimmed
        guard let phrase else { return true }
        phrase.matchesSpeech = false
        phrase.hasFollowingWords = false
        guard phrase.mode == selectedMode, !trimmed.isEmpty else { return true }
        switch DropEditSpeechProgress.delta(applied: phrase.words, current: trimmed) {
        case .unchanged:
            phrase.matchesSpeech = true
        case .continuation(let suffix):
            // A comma can join a correction to its first clause. Reassess
            // both together if that wording survives the next samples.
            let boundary = trimmed.dropLast(suffix.count).last(where: { !$0.isWhitespace })
            if boundary != "," && boundary != "，" {
                phrase.matchesSpeech = true
                phrase.hasFollowingWords = true
            }
        case .revised: break
        }
        // A partial can retract words and restore them on the next frame.
        // Freeze this answer immediately, retire it only for a stable
        // replacement or a superseding final transcript.
        return true
    }

    private func supersede() {
        if phase != .retired, let phrase, !writing, phrase.running || phrase.answer != nil {
            bound?.diagnostics.live(.superseded)
        }
        phrase = nil
        // Never interrupt read-back of a key event that may have landed.
        if !writing {
            operation?.cancel()
            operation = nil
        }
    }

    @discardableResult
    func sample(level: Float, now: TimeInterval) -> Task<Void, Never>? {
        guard phase == .recording, isCurrent() else { return nil }
        pause.microphoneLevel(level, now: now)
        // A recognizer may withhold words mid-sentence. A stable transcript
        // can bridge steady background noise, not a changing voice level.
        // WHY: docs/decisions/2026-12-31-edit-reliability.md
        if level > 0 {
            if let lastLevel, abs(lastLevel - level) > DropAutoStopRule.voiceMargin / 2 { levelChangedAt = now }
            lastLevel = level
        }
        let steady = levelChangedAt.map { now - $0 >= 2 * Self.pauseSeconds } ?? true
        let age = wordsChangedAt.map { now - $0 } ?? 0
        quiet = pause.hasSpeechPause(now: now) || (steady && age >= 2 * Self.pauseSeconds)
        settled = quiet && age >= 3 * Self.pauseSeconds
        guard !needsOverlap, !speech.isEmpty, !writing else { return nil }

        let candidate: String?
        if quiet { candidate = speech }
        else if let sentence, now - sentence.since >= Self.pauseSeconds { candidate = sentence.words }
        else { candidate = nil }

        let selected = mode()
        if let phrase, phrase.mode != selected { supersede() }
        if let phrase {
            if !phrase.matchesSpeech {
                // A shortened prefix is not a new instruction. Keep the
                // pending decision available, without posting its result.
                guard quiet else { return nil }
                if case .continuation = DropEditSpeechProgress.delta(applied: speech, current: phrase.words) {
                    return nil
                }
            } else {
                guard !phrase.running else { return nil }
                if let next = phrase.nextFieldProbe {
                    guard now >= next, candidate != nil || phrase.answer != nil else { return nil }
                    phrase.nextFieldProbe = now + Self.pauseSeconds
                    guard bound?.target.matches() == true else { return nil }
                }
                if phrase.repairable, !repairUsed, settled, !phrase.hasFollowingWords {
                    return start(phrase)
                }
                if phrase.provisionalAppend && phrase.hasFollowingWords {
                    // The rest arrived before a Smart fragment was posted.
                    // Ask about the whole sentence without consuming its prefix.
                    guard let candidate,
                          case .continuation = DropEditSpeechProgress.delta(applied: phrase.words, current: candidate)
                    else { return nil }
                    supersede()
                    let next = Phrase(candidate, selected)
                    next.hasFollowingWords = candidate != speech
                    return start(next)
                }
                if phrase.answer != nil {
                    return canWrite(phrase) ? start(phrase) : nil
                }
                // A wait, failure, acknowledgement or confirmed write has
                // already consumed this attempt. Only advance on new words.
                if phrase.nextFieldProbe == nil {
                    guard phrase.hasFollowingWords, let candidate,
                          case .continuation = DropEditSpeechProgress.delta(applied: phrase.words, current: candidate)
                    else { return nil }
                }
            }
            supersede()
        }
        guard let candidate else { return nil }
        let next = Phrase(candidate, selected)
        next.hasFollowingWords = candidate != speech
        return start(next)
    }

    private func verifyField(for command: Phrase, in context: Context) async throws {
        var check = await session.prepare(context)
        // A cached continuation can outlive the recording's field watcher.
        // Allow one last AX update at Stop, with no new request or paste.
        if check == .length, phase == .finishing, context.lastLiveAction != nil,
           command.answer?.action == .append, !context.closed, !context.mayHavePosted,
           await context.target.waitForAppendLength(while: {
               self.isActive(command) && command.matchesSpeech && !context.closed && !context.mayHavePosted
           }) {
            check = await session.prepare(context)
        }
        guard isActive(command), !context.isNewDraft else { throw CancellationError() }
        guard check == .ready else { throw FieldUnavailable(check: check) }
        command.nextFieldProbe = nil
    }

    private func start(_ command: Phrase) -> Task<Void, Never> {
        let selected = command.mode
        phrase = command
        command.running = true
        let snapshot = command.words
        let task = Task { [weak self] in
            defer { command.running = false }
            guard let self, let context = await self.session.claim(turnID: self.turnID),
                  self.isActive(command), !context.mayHavePosted else { return }
            self.bound = context
            let input: Input
            do {
                try await self.verifyField(for: command, in: context)
                if command.finalReview {
                    let previous = context.target.previousDictation
                    input = Input(previous: previous, speech: snapshot,
                                  precedingCommand: context.liveSpeech.isEmpty ? nil : context.liveSpeech,
                                  rebased: false, original: context.reviewOriginal ?? previous)
                } else {
                    // Stop can race an unsent preview during the field check.
                    // Let finish own the only new request after release.
                    guard command.answer != nil || self.phase == .recording,
                          let current = Self.input(for: snapshot, in: context, mode: selected) else { return }
                    input = current
                }
                if command.answer == nil {
                    // A correction can arrive during the field check. No
                    // request exists to preserve at this point.
                    guard command.matchesSpeech else { self.phrase = nil; return }
                    let repair = command.repairable
                    if repair {
                        guard !self.repairUsed, command.finalReview ||
                                (self.settled && !command.hasFollowingWords) else { return }
                        self.repairUsed = true
                        command.repairable = false
                        context.diagnostics.live(.retry)
                    }
                    command.unanswered = false
                    let proposed: Result
                    do {
                        proposed = try await DropEditRepair.$active.withValue(repair) {
                            try await self.infer(input, context, selected)
                        }
                        if command.finalReview { context.failedReview = nil }
                    } catch {
                        if command.finalReview, self.isActive(command), !(error is CancellationError),
                           !(error is FieldUnavailable), !(error is DropEditRequest.Failure) {
                            context.failedReview = (ModelFailure(error: error), input, selected)
                        }
                        throw error
                    }
                    command.answer = try input.validated(proposed)
                    // A generated continuation can invent punctuation on a
                    // partial sentence. Give the speaker another moment to
                    // finish. Direct corrections retain the short pause.
                    if proposed.action == .append || proposed.action == .both, selected == .smart, !command.finalReview,
                       input.speech.last.map({ !".!?。！？".contains($0) }) == true {
                        command.provisionalAppend = true
                        if !self.settled { context.diagnostics.live(.deferred) }
                    }
                    // The editor may have stopped publishing its selection
                    // during inference. Keep the answer until a verified
                    // write can start, without replaying a paste attempt.
                    if command.answer?.action != .noChange, self.isActive(command), self.canWrite(command) {
                        try await self.verifyField(for: command, in: context)
                    }
                }
            } catch let failure as FieldUnavailable {
                guard self.isActive(command) else { return }
                // The composer may have cleared after the verified live
                // change. There is nothing left to deliver for identical
                // speech. Never infer that a message was actually sent.
                if failure.check == .empty, command.finalReview, command.answer == nil,
                   !command.unanswered, context.verifiedResult != nil, context.liveMode == selected,
                   DropEditSpeechProgress.delta(applied: context.liveSpeech, current: snapshot) == .unchanged {
                    context.diagnostics.live(.alreadyApplied)
                    return
                }
                command.nextFieldProbe = 0
                context.diagnostics.fieldBlocked(failure.check, cached: command.answer != nil)
                return
            } catch {
                // Only a deliberate final wait invites another clarification.
                // A timeout or invalid reply must never revive a failed edit.
                guard self.isActive(command) else { return }
                command.unanswered = true
                // One additional inference per recording, and only for
                // response-shape errors before any attempted write. A wait,
                // unsafe quote, provider error or timeout never qualifies.
                if !self.repairUsed, case DropEditRequest.Failure.invalid(let reason) = error {
                    command.repairable = [.envelope, .patchShape, .unexpectedAddition].contains(reason)
                }
                if command.finalReview, case DropEditRequest.Failure.waiting = error {
                    context.finalAttempt = (snapshot, true)
                }
                return
            }
            guard let answer = command.answer, self.isActive(command), command.matchesSpeech, !context.closed else { return }
            // An acknowledgement is complete. Consume it once, without
            // writing, and never prepend it to the next dictated sentence.
            if answer.action == .noChange ||
                (answer.action == .edit && answer.text.utf16.elementsEqual(context.target.previousDictation.utf16)) {
                command.answer = nil
                context.liveMode = selected
                context.liveSpeech = snapshot
                if command.finalReview { context.finalAttempt = (snapshot, false) }
                context.continuationOnly = false
                return
            }
            // Hold the answer across a brief noise or modifier. If the
            // recognizer revises this phrase, freeze the answer immediately.
            guard self.canWrite(command) else { return }
            command.answer = nil
            self.writing = true
            defer { self.writing = false }
            let applied = await self.session.applyLive(answer, to: context, using: self.engine) { [weak self] in
                guard let self, self.isActive(command), command.matchesSpeech else { return false }
                if command.provisionalAppend { return self.canPostContinuation(command) }
                return self.phase != .recording || self.quiet || command.hasFollowingWords
            }
            if applied {
                command.provisionalAppend = false
                context.diagnostics.live(.confirmed)
                if !input.rebased && answer.action != .append { context.continuationOnly = false }
                context.liveMode = selected
                context.liveSpeech = snapshot
                if command.finalReview { context.finalAttempt = (snapshot, false) }
            } else if context.mayHavePosted {
                context.diagnostics.live(.unconfirmed)
                self.unconfirmedSpeech = snapshot
                context.liveUnconfirmed = answer
                self.cancel()
            } else if self.isActive(command), !self.canWrite(command) {
                command.answer = answer
            } else if self.isActive(command), command.matchesSpeech {
                context.diagnostics.live(.blocked)
                command.writeRefused = true
            }
        }
        operation = task
        return task
    }

    private func isActive(_ command: Phrase) -> Bool {
        phase != .retired && phrase === command && isCurrent() && selectedMode == command.mode && !Task.isCancelled
    }

    // Recheck at the actual delivery boundary. Speech or Stop can arrive
    // between selecting the draft and posting the paste.
    private func canPostContinuation(_ command: Phrase) -> Bool {
        phase == .recording && settled && !command.hasFollowingWords
    }

    private func canWrite(_ command: Phrase) -> Bool {
        // Once the recognizer has confirmed the earlier phrase and begun
        // another, the speaker need not fall silent a second time.
        // While final recognition drains, keep a ready answer but do not
        // select text until the final words confirm its prefix.
        guard command.matchesSpeech, engine.canPostLiveEdit else { return false }
        if command.provisionalAppend { return canPostContinuation(command) }
        return phase == .finishing || (phase == .recording && (quiet || command.hasFollowingWords))
    }

    func stop() {
        guard phase == .recording else { return }
        stoppedMode = mode()
        phase = .stopped
        monitor?.cancel()
        monitor = nil
        session.markStopped()
    }

    /// A batch recognizer can segment the recording differently. A changed
    /// prefix must never rebase the draft or send a previous command again.
    func finishRecovered(_ transcript: String, in context: Context) async {
        stop()
        guard phase == .stopped, isCurrent(), !Task.isCancelled, !context.mayHavePosted else { return }
        let words = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches: (String) -> Bool = {
            DropEditSpeechProgress.delta(applied: $0, current: words) != .revised
        }
        guard matches(context.liveSpeech), context.liveMode.map({ $0 == selectedMode }) != false,
              phrase.map({ matches($0.words) && $0.mode == selectedMode }) != false else {
            cancel()
            context.markInterrupted(words)
            return
        }
        await finish(transcript: words)
    }

    /// Share a single completion across repeated Stop and terminal callbacks.
    /// An empty final can still confirm a request already sent, but never
    /// authorizes a fresh request from a partial or clipped rolling window.
    func finish(transcript: String) async {
        if let completion { return await completion.value }
        stop()
        guard phase == .stopped, isCurrent(), !Task.isCancelled else { return }
        let final = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !final.isEmpty {
            updateSpeech(final)
        }
        if let phrase, phrase.mode != selectedMode || !phrase.matchesSpeech { supersede() }
        phase = .finishing
        didFinishSilently = final.isEmpty && !heardWords && !incompleteWindow
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.captureBlockedEdit(final: final)
                self.cancel()
            }
            await self.operation?.value
            guard self.phase == .finishing, self.isCurrent() else { return }
            if self.phrase?.provisionalAppend == true, self.phrase?.answer != nil, !final.isEmpty {
                // No write has started. The complete final supersedes the
                // provisional suffix, including when Stop raced its request.
                self.supersede()
            }
            if let phrase = self.phrase, phrase.answer != nil, self.canWrite(phrase) {
                await self.start(phrase).value
            }
            // A matching live request only knew a preview. Review once,
            // even for the same words, after any write has been read back.
            // A cached or refused write still owns the draft.
            guard self.phase == .finishing, self.isCurrent(), !final.isEmpty,
                  self.phrase?.answer == nil, self.phrase?.writeRefused != true else { return }
            let review = Phrase(final, self.selectedMode)
            review.finalReview = true
            await self.start(review).value
            if self.isActive(review), review.repairable, !self.repairUsed {
                await self.start(review).value
            }
        }
        completion = task
        await task.value
    }

    /// A blocked answer may cover only one sentence. Use the entire final
    /// transcript to find the remainder after the last verified change.
    private func captureBlockedEdit(final: String) {
        // A cached answer includes a write paused by Shot. Once Stop
        // seals this Edit, closing Shot must never post that answer.
        guard let phrase, isActive(phrase), phrase.matchesSpeech,
              phrase.nextFieldProbe != nil || phrase.writeRefused || phrase.unanswered || phrase.answer != nil,
              let context = bound, !context.mayHavePosted else { return }
        let words = final.isEmpty ? phrase.words : final
        interruptedSpeech = words
        context.markInterrupted(words, cached: phrase.answer != nil)
        // Even with no remaining suffix, a failed final review must not
        // silently report success or throw away the verified live draft.
        if phrase.finalReview, !context.liveSpeech.isEmpty, context.blockedEdit == nil {
            context.blockedEdit = (nil, phrase.answer != nil)
        }
    }

    func cancel() {
        phase = .retired
        monitor?.cancel()
        monitor = nil
        supersede()
    }

    func settleWrite() async {
        if writing { await operation?.value }
    }

    func cancelAndSettleWrite() async {
        bound?.diagnostics.live(.cancelled)
        cancel()
        await settleWrite()
    }

    /// Esc can arrive between posting and confirmation. Wait for just that
    /// write, never for the model. The session verifies the entire latest range.
    func cancelAndRestore(ifCurrent: @escaping @MainActor () -> Bool) async -> Bool {
        await cancelAndSettleWrite()
        guard ifCurrent(), let context = bound else { return true }
        guard !context.mayHavePosted else { return false }
        guard context.liveOriginal != nil else { return true }
        return await session.rollbackLive(context, using: engine, isCurrent: ifCurrent)
    }
}
