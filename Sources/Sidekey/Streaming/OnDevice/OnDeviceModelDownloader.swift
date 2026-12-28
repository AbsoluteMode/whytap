import CryptoKit
import FluidAudio
import Foundation
import os.log

/// Downloads the on-device model's files with real byte progress.
///
/// FluidAudio's `ModelHub.download` reports progress only when a
/// whole file lands: it passes its progress delegate to the async
/// `URLSession.download(for:)`, which never calls `didWriteData`. Recorded on
/// 2026-11-28: 23 files, one encoder weight file of about 445 MB of 483 MB,
/// so the bar sat at 4.9% for the whole big file and then jumped to 97%.
/// Parakeet uses FluidAudio's public registry and file selection. GigaAM
/// uses a pinned manifest. Both skip files already in place and fetch the
/// rest with a delegate-based task so each received chunk moves the bar.
// WHY: .project-docs/decisions/2026-11-28-on-device-model-preparation.md
struct OnDeviceModelDownloader: Sendable {
    struct RemoteFile: Equatable, Sendable {
        let path: String
        let size: Int64
        let sha256: String?

        func hasExpectedSize(at url: URL) -> Bool {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let actual = values.fileSize else { return false }
            return Int64(actual) == size
        }

        func verify(at url: URL) throws {
            guard hasExpectedSize(at: url) else { throw OnDeviceModelDownloadError.invalidSize }
            guard let sha256 else { return }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hash = SHA256()
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                hash.update(data: chunk)
            }
            let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
            guard digest == sha256 else { throw OnDeviceModelDownloadError.invalidDigest }
        }
    }

    typealias Progress = @Sendable (_ bytesDone: Int64, _ totalBytes: Int64) -> Void

    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "on-device-speech")

    let model: OnDeviceSpeechModel

    /// A resumed update must use the same validated Core ML export as the
    /// first request, including the listing and the large encoder weights.
    var revision: String {
        switch model {
        case .parakeetUltra: "95eaa59a39d4394f047a4dc5cce480388a60d1b6"
        case .parakeetTdtV3: "main"
        case .gigaAMV4: GigaAMPackage.revision
        }
    }

    var remotePath: String {
        model == .gigaAMV4 ? GigaAMPackage.remotePath : model.repo.remotePath
    }

    /// Downloads into `parent/<repo folder>`; `progress` gets the bytes in
    /// place (files already on disk count from the first call) and the total.
    func download(to parent: URL, progress: @escaping Progress) async throws {
        let repoPath = parent.appendingPathComponent(model.directoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: repoPath, withIntermediateDirectories: true)
        let files = try await listFiles()
        let total = files.reduce(Int64(0)) { $0 + max(0, $1.size) }
        var done: Int64 = 0
        var missing: [RemoteFile] = []
        for file in files {
            try Task.checkCancellation()
            do {
                try file.verify(at: repoPath.appendingPathComponent(file.path))
                done += max(0, file.size)
            } catch {
                missing.append(file)
            }
        }
        os_log("on-device download: files=%{public}d missing=%{public}d total_mb=%{public}d cached_mb=%{public}d",
               log: Self.log, type: .info, files.count, missing.count, Int(total / 1_000_000), Int(done / 1_000_000))
        progress(done, total)
        for file in missing {
            try Task.checkCancellation()
            let destination = repoPath.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if file.size == 0 {
                // Hugging Face answers 500 for empty files, as FluidAudio notes.
                FileManager.default.createFile(atPath: destination.path, contents: Data())
                continue
            }
            let base = done
            try await ByteProgressDownload.run(
                request: try Self.request(Self.url("\(remotePath)/resolve/\(revision)/\(Self.encoded(file.path))")),
                file: file,
                destination: destination,
                onBytes: { written in progress(min(total, base + min(written, file.size)), total) }
            )
            guard file.hasExpectedSize(at: destination) else { throw OnDeviceModelDownloadError.invalidSize }
            done += file.size
            progress(done, total)
        }
    }

    /// GigaAM has a local manifest. For Parakeet use FluidAudio's required
    /// Core ML bundles and JSON and text files outside them.
    func listFiles() async throws -> [RemoteFile] {
        if model == .gigaAMV4 { return GigaAMPackage.files }
        let required = ModelNames.ASR.requiredModelsV3(precision: model.encoderPrecision)
        let patterns = required.map { "\($0)/" }
        var files: [RemoteFile] = []
        func list(_ path: String) async throws {
            let apiPath = path.isEmpty ? "tree/\(revision)" : "tree/\(revision)/\(path)"
            let url = try Self.url("api/models/\(remotePath)/\(apiPath)")
            let (data, response) = try await ModelHub.fetchWithAuth(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw OnDeviceModelDownloadError.httpStatus(http.statusCode)
            }
            guard let items = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                throw OnDeviceModelDownloadError.invalidListing
            }
            for item in items {
                guard let itemPath = item["path"] as? String, let type = item["type"] as? String else { continue }
                let prefix = path.isEmpty ? "" : path + "/"
                let name = itemPath.dropFirst(prefix.count)
                guard itemPath.hasPrefix(prefix), !name.isEmpty, !name.contains("/"),
                      name != ".", name != ".." else { throw OnDeviceModelDownloadError.invalidListing }
                if type == "directory" {
                    if patterns.contains(where: { itemPath.hasPrefix($0) || $0.hasPrefix(itemPath + "/") }) {
                        try await list(itemPath)
                    }
                } else if type == "file" {
                    let included = patterns.contains { itemPath.hasPrefix($0) }
                        || itemPath.hasSuffix(".json") || itemPath.hasSuffix(".txt")
                    if included {
                        guard let size = item["size"] as? Int, size >= 0 else {
                            throw OnDeviceModelDownloadError.invalidListing
                        }
                        files.append(RemoteFile(path: itemPath, size: Int64(size), sha256: nil))
                    }
                }
            }
        }
        try await list("")
        return files
    }

    /// FluidAudio's `ModelRegistry` URLs (its name is shadowed by ours):
    /// the same base, overridable by the same environment variables.
    private static func url(_ path: String) throws -> URL {
        let environment = ProcessInfo.processInfo.environment
        let base = environment["REGISTRY_URL"] ?? environment["MODEL_REGISTRY_URL"] ?? "https://huggingface.co"
        guard let url = URL(string: "\(base)/\(path)") else { throw OnDeviceModelDownloadError.invalidListing }
        return url
    }

    private static func encoded(_ path: String) -> String {
        path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
    }

    /// FluidAudio's request: its timeout and an optional Hugging Face token
    /// from the environment.
    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 1800)
        let environment = ProcessInfo.processInfo.environment
        if let token = environment["HF_TOKEN"] ?? environment["HUGGING_FACE_HUB_TOKEN"]
            ?? environment["HUGGINGFACEHUB_API_TOKEN"] {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }
}

enum OnDeviceModelDownloadError: Error, Equatable {
    case httpStatus(Int)
    case invalidListing
    case invalidSize
    case invalidDigest
}

/// One file over a delegate-based download task: `didWriteData` reports
/// every chunk, unlike the async convenience API.
private final class ByteProgressDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let file: OnDeviceModelDownloader.RemoteFile
    private let destination: URL
    private let onBytes: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var moveError: Error?
    private var lastReport: TimeInterval = 0

    private init(file: OnDeviceModelDownloader.RemoteFile, destination: URL, onBytes: @escaping @Sendable (Int64) -> Void) {
        self.file = file
        self.destination = destination
        self.onBytes = onBytes
    }

    static func run(request: URLRequest, file: OnDeviceModelDownloader.RemoteFile, destination: URL,
                    onBytes: @escaping @Sendable (Int64) -> Void) async throws {
        let download = ByteProgressDownload(file: file, destination: destination, onBytes: onBytes)
        let session = URLSession(configuration: ModelHub.session.configuration,
                                 delegate: download, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                download.lock.lock()
                download.continuation = continuation
                download.lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        // About ten reports a second are enough for a bar.
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let due = now - lastReport >= 0.1
        if due { lastReport = now }
        lock.unlock()
        if due { onBytes(totalBytesWritten) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file is gone once this returns.
        do {
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw OnDeviceModelDownloadError.httpStatus(http.statusCode)
            }
            // A cancelled download or a bad response must never publish
            // an unverified file under its final model name.
            try file.verify(at: location)
            guard downloadTask.state != .canceling else { throw CancellationError() }
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            lock.lock(); moveError = error; lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let failure = error ?? moveError
        lock.unlock()
        if let failure {
            continuation?.resume(throwing: (failure as? URLError)?.code == .cancelled ? CancellationError() : failure)
        } else {
            continuation?.resume()
        }
    }
}
