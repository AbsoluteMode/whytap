import Foundation

/// Resolve a broken stream before closing the Edit. A manual Retry already
/// owns a closed context and can only recover words for History.
/// WHY: docs/decisions/2026-12-24-continuous-drop-edit.md
@MainActor
enum DropEditRecovery {
    case finished(String)
    case retry(Data, reason: String)
    case unavailable

    static let historyFailureMessage = "Couldn’t save to History"

    /// Only counts and a local row ID may reach the notification archive.
    static func partialNotice(historyID: Int64?, added: Int?, remaining: Int?) -> LocalNotificationEvent {
        func words(_ count: Int) -> String { count == 1 ? "1 word" : "\(count) words" }
        let last = added.flatMap { $0 > 0 ? "Last insertion added \(words($0)). " : nil } ?? ""
        var title = "Edit incomplete"
        let saved: String
        let compact: String
        if let remaining {
            let rest = remaining > 0 ? words(remaining) : "speech"
            if historyID != nil, remaining > 0 { title += " · \(rest) left" }
            saved = "Review the remaining \(rest) in History → Drop."
            compact = last.isEmpty ? "Open remaining speech in History" : last + "Open History"
        } else {
            saved = "Review the last verified draft in History → Drop."
            compact = last + "Review saved draft"
        }
        return LocalNotificationEvent(
            id: UUID().uuidString, source: "builtin.drop", sourceName: "Drop",
            title: title, body: historyID == nil ? "Check your draft before continuing." : last + saved,
            link: nil, timestamp: Date(), dropHistoryID: historyID, compactBody: historyID == nil ? nil : compact
        )
    }

    static func unavailableNotice() -> LocalNotificationEvent {
        LocalNotificationEvent(
            id: UUID().uuidString, source: "builtin.drop", sourceName: "Drop",
            title: "Couldn’t finish the edit", body: "Check your draft before continuing.",
            link: nil, timestamp: Date()
        )
    }

    static func needed(for result: StreamingSessionResult, stopped: Bool, hasAudio: Bool,
                       resilient: Bool) -> Bool {
        switch result {
        case .degraded: return true
        case .failed: return resilient && (stopped || hasAudio)
        case .transcript: return !stopped && hasAudio
        case .endpointDetected, .cancelled: return false
        }
    }

    static func resolve(
        result: StreamingSessionResult, pcm: Data, partial: String,
        session: DropEditSession, context: DropEditSession.Context, live: DropEditLive?,
        account: ProviderAccount?, available: Bool,
        deadline: AppDelegate.BatchRecoveryDeadline = .production,
        isCurrent: @escaping () -> Bool,
        noteFailure: @escaping (Error) -> Void,
        transcribe: @escaping (Data) async throws -> String
    ) async -> DropEditRecovery? {
        guard isCurrent(), !Task.isCancelled else { return nil }
        let retrying = context.closed
        // A key event may still be awaiting read-back. Only a settled,
        // unconfirmed write rules out recovery of the remaining speech.
        if !retrying {
            live?.stop()
            await live?.settleWrite()
            guard isCurrent(), !Task.isCancelled else { return nil }
        }
        // A premature transcript is just another partial. Never let the
        // ordinary salvage path paste it or run an edit from a clipped take.
        let terminal: StreamingSessionResult
        if case .transcript = result { terminal = .degraded } else { terminal = result }
        var raw = ""
        var retained: Data?
        var failure = ""
        if !context.mayHavePosted {
            await AppDelegate.resolveDelivery(
                result: terminal, capturedPCM: pcm, lastPartial: "",
                hasBatchTranscriber: available, deadline: deadline, transcribe: transcribe,
                sink: .init(
                    setPhase: { _ in }, deliver: { raw = $0; return true },
                    retainForRetry: { retained = $0 }, clearPendingRetry: {},
                    failTelemetry: { failure = $0 }, noteBatchFailure: noteFailure,
                    speechAccount: account, isCurrent: isCurrent
                )
            )
        }
        guard isCurrent(), !Task.isCancelled else { return nil }
        if !retrying {
            if retained != nil || context.mayHavePosted {
                await live?.cancelAndSettleWrite()
            } else if raw.isEmpty {
                await live?.finish(transcript: "")
            } else {
                await live?.finishRecovered(raw, in: context)
            }
            guard isCurrent(), !Task.isCancelled, await session.closeRecording() === context,
                  isCurrent(), !Task.isCancelled else { return nil }
        }
        // A possible post always needs inspection and cannot be replayed.
        if context.mayHavePosted { return .finished(raw) }
        if let retained {
            // Only the first attempt still has this take's complete preview.
            // The closed context travels with the PCM through repeated failures.
            if !retrying { context.retryPreview = partial }
            return .retry(retained, reason: failure)
        }
        if raw.isEmpty {
            // A complete preview is evidence for History only. A rolling
            // window missing its start must never be called a whole take.
            let preview = retrying ? context.retryPreview : partial
            raw = preview.isEmpty ? live?.interruptedSpeech ?? "" : preview
        }
        if pcm.isEmpty && AppDelegate.streamingTranscriptIsEmpty(raw) {
            // There is no speech to recover or retry. Do not report a
            // broken stream as a successful edit, even without a preview.
            return .unavailable
        }
        context.markInterrupted(raw, cached: context.blockedEdit?.cached ?? false)
        return .finished(raw)
    }
}
