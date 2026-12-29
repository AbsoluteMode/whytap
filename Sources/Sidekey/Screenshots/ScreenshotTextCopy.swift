import AppKit
import os.log
import WhytapShotText

/// The coordinator's asynchronous commit boundary, isolated from capture/windows
/// so cancellation, stale sessions and pasteboard failures use deterministic tests.
@MainActor
enum ScreenshotTextCopy {
    enum Outcome: Equatable { case copied, empty, failed, discarded }

    static func perform(source: CGImage, size: CGSize, annotations: [ScreenshotAnnotation], crop: CGRect,
                        pasteboard: NSPasteboard = .general,
                        recognize: @escaping @Sendable (CGImage) async throws -> String = { image in
                            try await ScreenshotTextCopy.read(image, after: ScreenshotTextDetector.warmUp()) {
                                try await ScreenshotTextCopy.recognizeWithRecovery($0)
                            }
                        },
                        write: ((String, NSPasteboard) -> Bool)? = nil,
                        isCurrent: () -> Bool) async -> Outcome {
        guard !Task.isCancelled, isCurrent() else { return .discarded }
        do {
            let worker = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                // Recognize only the flattened crop, including Blur, never hidden source pixels.
                // WHY: .project-docs/decisions/2026-10-20-screenshot-toolbar.md
                let image = try ScreenshotRenderer.image(source: source, size: size, annotations: annotations, crop: crop)
                try Task.checkCancellation()
                return try await recognize(image)
            }
            let text = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled, isCurrent() else { return .discarded }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty }
            return commit(text, to: pasteboard, write: write) ? .copied : .failed
        } catch {
            return Task.isCancelled || !isCurrent() ? .discarded : .failed
        }
    }

    /// Vision can keep failing on fresh requests in this process after a successful
    /// warmup. Retry the edited crop once in a fresh process, before clipboard access.
    // WHY: docs/decisions/2026-12-29-shot-ocr-recovery.md
    nonisolated static func recognizeWithRecovery(
        _ crop: CGImage,
        primary: @Sendable (CGImage) async throws -> String = { try await ScreenshotTextDetector.text($0) },
        isolated: @Sendable (CGImage) async throws -> String = { image in
            let input = try ScreenshotTextDetector.recognitionImage(image)
            return try await AgentShotRecognition.isolated(input).map(\.text).joined(separator: "\n")
        }
    ) async throws -> String {
        try Task.checkCancellation()
        do {
            return try await primary(crop)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Vision may report its own error when Escape cancels a request.
            try Task.checkCancellation()
            let log = OSLog(subsystem: "com.rootwise.sidekey", category: "Screenshot")
            os_log("screenshot_ocr phase=recovery begin", log: log, type: .info)
            do {
                let text = try await isolated(crop)
                try Task.checkCancellation()
                os_log("screenshot_ocr phase=recovery completed", log: log, type: .info)
                return text
            } catch {
                try Task.checkCancellation()
                os_log("screenshot_ocr phase=recovery failed", log: log, type: .error)
                throw error
            }
        }
    }

    /// Copy text started while the launch preparation still runs waits for it
    /// instead of compiling Vision's recognizer a second time; the copy's
    /// "Reading text on this Mac…" state stays up meanwhile.
    // WHY: .project-docs/decisions/2026-11-28-shot-ocr-warmup.md
    nonisolated static func read(_ image: CGImage, after preparation: Task<Void, Never>,
                                 with recognize: @Sendable (CGImage) async throws -> String) async throws -> String {
        await preparation.value
        try Task.checkCancellation()
        return try await recognize(image)
    }

    /// Preserve every readable type/item on failure. Never restore over a newer
    /// owner, or clear a clipboard whose advertised data could not be snapshotted.
    // WHY: .project-docs/decisions/2026-10-20-screenshot-toolbar.md
    private static func commit(_ text: String, to board: NSPasteboard,
                               write: ((String, NSPasteboard) -> Bool)?) -> Bool {
        let originalCount = board.changeCount
        let items = board.pasteboardItems ?? []
        guard let snapshot = Pasteboard.snapshot(of: board),
              snapshot.items.count == items.count,
              (board.types ?? []).isEmpty || !items.isEmpty,
              zip(items, snapshot.items).allSatisfy({ item, data in
                  Set(item.types.map(\.rawValue)) == Set(data.keys)
              }), board.changeCount == originalCount, !Task.isCancelled else { return false }
        let ownedCount = board.clearContents()
        let written = write?(text, board) ?? board.setString(text, forType: .string)
        guard !written else { return true }
        if board.changeCount == ownedCount { Pasteboard.restore(snapshot, into: board) }
        return false
    }
}
