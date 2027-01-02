import AppKit
import UniformTypeIdentifiers

struct MeetingAudioRecovery: Sendable {
    let chunks: [URL]
    let expires: Date

    var retentionMessage: String {
        if expires <= Date() { return "Temporary audio may be removed at the next cleanup. Save a copy now." }
        return "Temporary audio on this Mac until \(expires.formatted(date: .abbreviated, time: .shortened))."
    }

    /// Keep the destination intact if a chunk disappears or is corrupt.
    func write(to destination: URL) throws {
        let fm = FileManager.default
        guard !chunks.contains(destination) else { throw CocoaError(.fileWriteNoPermission) }
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).wav")
        defer { try? fm.removeItem(at: temp) }
        try MeetingAudioUpload.write(chunkURLs: chunks, to: temp)
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: temp)
        } else {
            try fm.moveItem(at: temp, to: destination)
        }
    }

    @MainActor func export(completion: @escaping @MainActor (Bool) -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = "Meeting.wav"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                let success = await Task.detached(priority: .userInitiated) {
                    (try? write(to: url)) != nil
                }.value
                completion(success)
            }
        }
    }
}
