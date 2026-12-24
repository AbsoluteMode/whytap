import Foundation

/// One repeat, from the first microphone frame to the final transcript. The
/// recognizer can correct earlier words even after an edit reached the field.
/// WHY: docs/decisions/2026-12-24-continuous-drop-edit.md
@MainActor
final class DropEditLive {
    typealias Context = DropEditSession.Context
    typealias Result = DropEditRequest.Result

    struct Input {
        let previous: String
        let speech: String
        let precedingCommand: String?
        let rebased: Bool

        func validated(_ answer: Result) throws -> Result {
            // A re-decoded command already changed this field. Treating the
            // entire take as a fresh continuation would paste that command.
            if rebased && answer.action == .append { throw DropEditRequest.Failure.invalid }
            return answer
        }
    }

    /// The cursor through speech advances only after reading back a write.
    /// Keep it with the context so audio recovery and manual Retry share it.
    static func input(for text: String, in context: Context, mode: TranscriptionMode) -> Input? {
        let switched = context.liveMode.map { $0 != mode } ?? false
        switch switched ? .revised : DropEditSpeechProgress.delta(applied: context.liveSpeech, current: text) {
        case .unchanged:
            return nil
        case .continuation(let suffix):
            return Input(previous: context.target.previousDictation, speech: suffix,
                         precedingCommand: context.liveSpeech.isEmpty ? nil : context.liveSpeech, rebased: false)
        case .revised:
            guard let original = context.liveOriginal else { return nil }
            return Input(previous: original.previousDictation, speech: text, precedingCommand: nil, rebased: true)
        }
    }

    private let session: DropEditSession
    private let engine: AutoPasteEngine
    private let turnID: String
    private let mode: () -> TranscriptionMode
    private let isCurrent: () -> Bool
    private let infer: (Input, Context, TranscriptionMode) async throws -> Result
    private var pause: DropAutoStopRule
    private var speech = ""
    private(set) var incompleteWindow = false
    private var unconfirmedSpeech: String?
    private var revision = 0
    private var stopped = false
    private var quiet = false
    private var monitor: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var writing = false
    private var attempted: (text: String, mode: TranscriptionMode)?
    private var ready: Swift.Result<Result, Error>?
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
        pause = DropAutoStopRule(now: now, quietAfterSpeech: 0.35)
    }

    func monitorMicrophone(onVerified: @escaping @MainActor () throws -> Void,
                           level: @escaping @MainActor () -> Float) {
        monitor = Task { [weak self] in
            guard let context = await self?.session.claim(turnID: self?.turnID),
                  self?.stopped == false, self?.isCurrent() == true, !Task.isCancelled,
                  !context.isNewDraft, context.target.matches() || context.target.withVerifiedSeparator() != nil
            else { return }
            do { try onVerified() } catch {
                // With no cancel gesture use the ordinary final-only path.
                self?.stop()
                return
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard let self, !self.stopped, self.isCurrent() else { return }
                self.sample(level: level(), now: ProcessInfo.processInfo.systemUptime)
            }
        }
    }

    func receive(_ text: String, shifted: Bool = false, now: TimeInterval) {
        // The on-device decoder can still publish its last preview after
        // Stop. That preview must never be salvaged as a complete command.
        if shifted { incompleteWindow = true }
        guard !stopped else { return }
        let current = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed: String
        if shifted {
            guard let joined = DropEditSpeechProgress.joined(speech, window: current) else {
                // Invalidate any older request while awaiting the full decode.
                supersede()
                stop()
                return
            }
            trimmed = joined
        } else {
            trimmed = current
        }
        guard trimmed != speech else { return }
        speech = trimmed
        pause.transcriptChanged(trimmed, now: now)
        supersede()
    }

    private func supersede() {
        revision &+= 1
        attempted = nil
        ready = nil
        // Never interrupt read-back of a key event that may have landed.
        if !writing {
            operation?.cancel()
            operation = nil
        }
    }

    @discardableResult
    func sample(level: Float, now: TimeInterval) -> Task<Void, Never>? {
        guard !stopped, isCurrent() else { return nil }
        pause.microphoneLevel(level, now: now)
        quiet = pause.hasSpeechPause(now: now)
        guard quiet, !speech.isEmpty, !writing else { return nil }
        let selected = mode()
        if let attempted, attempted.mode == selected { return nil }
        supersede()
        let token = revision
        let snapshot = speech
        attempted = (snapshot, selected)
        operation = Task { [weak self] in
            guard let self, let context = await self.session.claim(turnID: self.turnID),
                  self.canApply(token, selected), !context.mayHavePosted else { return }
            self.bound = context
            context.liveEnabled = true
            guard await self.session.prepare(context) == .ready, !context.isNewDraft,
                  self.canApply(token, selected), let input = Self.input(for: snapshot, in: context, mode: selected) else { return }
            // Keep a failure for the same final speech too. Only a new
            // instruction or an explicit Retry should repeat the request.
            let answer: Result
            do {
                answer = try await input.validated(self.infer(input, context, selected))
            } catch {
                guard self.revision == token, self.isCurrent(), !Task.isCancelled else { return }
                self.ready = .failure(error)
                return
            }
            guard self.revision == token, self.isCurrent(), !Task.isCancelled else { return }
            self.ready = .success(answer)
            guard self.canApply(token, selected), self.engine.canPostLiveEdit, answer.action != .append,
                  context.liveOriginal != nil || !answer.text.utf16.elementsEqual(context.target.previousDictation.utf16)
            else { return }
            self.writing = true
            defer { self.writing = false }
            let applied = await self.session.applyLive(answer, to: context, using: self.engine) { [weak self] in
                self?.canApply(token, selected) == true
            }
            if applied {
                context.liveMode = selected
                context.liveSpeech = snapshot
                self.ready = nil
            } else if context.mayHavePosted {
                self.unconfirmedSpeech = snapshot
                context.liveUnconfirmed = answer
                self.stop()
            }
        }
        return operation
    }

    private func canApply(_ token: Int, _ selected: TranscriptionMode) -> Bool {
        quiet && !stopped && revision == token && isCurrent() && mode() == selected && !Task.isCancelled
    }

    /// Release freezes live writes. Keep an in-flight answer for the exact
    /// same final speech, never for a corrected transcript or another mode.
    func stop() {
        stopped = true
        monitor?.cancel()
        monitor = nil
    }

    func finishWriting() async {
        stop()
        if writing { await operation?.value }
    }

    func matchingAnswer(for text: String, mode: TranscriptionMode) async throws -> Result? {
        guard attempted?.text == text.trimmingCharacters(in: .whitespacesAndNewlines),
              attempted?.mode == mode else {
            supersede()
            return nil
        }
        await operation?.value
        defer { ready = nil }
        return try ready?.get()
    }

    func discard() {
        stop()
        supersede()
    }

    /// Esc can arrive between posting and confirmation. Wait for just that
    /// write, never for the model. The session verifies the entire latest range.
    func cancelAndRestore(ifCurrent: @escaping @MainActor () -> Bool) async -> Bool {
        discard()
        await finishWriting()
        guard ifCurrent(), let context = bound else { return true }
        guard !context.mayHavePosted else { return false }
        guard context.liveOriginal != nil else { return true }
        return await session.rollbackLive(context, using: engine, isCurrent: ifCurrent)
    }
}
