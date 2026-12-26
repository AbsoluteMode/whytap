import AppKit

/// Keep the bytes only for this busy interval. A queued Copy must publish the
/// exact crop and blur already saved, even if saving took several seconds.
// WHY: docs/decisions/2026-12-26-shot-capture.md
@MainActor
enum ScreenshotPNGExport {
    enum Result: Equatable {
        case copied, saved(URL, copyFailed: Bool), failed(String), discarded
    }

    static func perform(download: Bool, prepare: @escaping @Sendable () throws -> Data,
                        save: @escaping @Sendable (Data) throws -> URL = { bytes in
                            let directory = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                                         appropriateFor: nil, create: true)
                            return try ScreenshotDownload.write(bytes, directory: directory)
                        },
                        copyRequested: () -> Bool, isCurrent: () -> Bool,
                        publish: @MainActor (Data) -> Bool = { commit($0, to: .general) }) async -> Result {
        guard isCurrent(), !Task.isCancelled else { return .discarded }
        let worker = Task.detached(priority: .userInitiated) { () throws -> (Data, URL?) in
            try Task.checkCancellation()
            let bytes = try prepare()
            try Task.checkCancellation()
            return (bytes, try download ? save(bytes) : nil)
        }
        do {
            let (bytes, url) = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                     onCancel: { worker.cancel() })
            guard isCurrent(), !Task.isCancelled else { return .discarded }
            if let url, !copyRequested() { return .saved(url, copyFailed: false) }
            if publish(bytes) { return .copied }
            if let url { return .saved(url, copyFailed: true) }
            return .failed("Couldn’t copy the image. Try copying again.")
        } catch {
            guard isCurrent(), !Task.isCancelled else { return .discarded }
            return .failed(download ? "Couldn’t download to Downloads. Check folder access and free space, then try again."
                                    : error.localizedDescription)
        }
    }

    /// Stage PNG data before taking ownership. Avoid materializing a previous
    /// owner's large or remote payload just to copy a screenshot.
    static func commit(_ bytes: Data, to board: NSPasteboard,
                       stage: (NSPasteboardItem, Data) -> Bool = { $0.setData($1, forType: .png) }) -> Bool {
        let count = board.changeCount
        let item = NSPasteboardItem()
        guard !bytes.isEmpty, stage(item, bytes), board.changeCount == count, !Task.isCancelled else { return false }
        let ownedCount = board.clearContents()
        guard board.changeCount == ownedCount else { return false }
        return board.writeObjects([item])
    }
}
