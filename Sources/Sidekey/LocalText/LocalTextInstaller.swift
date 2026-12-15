import Foundation

// Only explicit setup talks to the network. The pinned revision and digest
// belong to the app, never to a downloaded configuration or a synced route.
struct LocalTextInstaller: Sendable {
    var model = LocalTextModel.current

    private final class Progress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let report: @Sendable (Int64) -> Void
        // KVO can deliver on the thread writing the byte count. Sample by
        // time so slow links also supply enough readings for Parakeet's ETA.
        private let lock = NSLock()
        private var lastReport: TimeInterval = 0
        private var observation: NSKeyValueObservation?

        init(report: @escaping @Sendable (Int64) -> Void) { self.report = report }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            observation = task.observe(\.countOfBytesReceived, options: [.new]) { [weak self] _, change in
                guard let self, let bytes = change.newValue, bytes > 0 else { return }
                let shouldReport = self.lock.withLock {
                    let now = ProcessInfo.processInfo.systemUptime
                    guard now - self.lastReport >= 0.1 else { return false }
                    self.lastReport = now
                    return true
                }
                if shouldReport { self.report(bytes) }
            }
        }
    }

    func install(report: @escaping @Sendable (Int64) -> Void) async throws {
        if model.isInstalled {
            try model.verify(model.file)
            return
        }
        let directory = model.file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let available = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, available < model.size + 1_500_000_000 {
            throw LocalTextError.diskSpace
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var root = directory
        try root.setResourceValues(values)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 3600
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: Progress(report: report), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (temp, response) = try await session.download(from: model.downloadURL)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LocalTextError.invalidFile }
        report(model.size)
        try publish(temp, to: model.file)
    }

    func publish(_ temp: URL, to destination: URL) throws {
        try model.verify(temp)
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: destination)
        }
    }
}

/// Downloading is independent of every provider choice. The LLM picker
/// observes availability and writes routes only on an explicit selection.
// WHY: .project-docs/decisions/2026-12-15-local-text.md
@MainActor
final class LocalTextDownload: ObservableObject {
    // A real download on the developer's Mac must not populate test stores.
    private static let isTestRun = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || NSClassFromString("XCTestCase") != nil
    static let shared = LocalTextDownload(installed: !isTestRun && LocalTextModel.current.isInstalled)
    private let installer = LocalTextInstaller()
    private var job: Task<Void, Never>?
    private var rate = OnDeviceDownloadRateEstimator()
    @Published private(set) var timeLeft = OnDeviceSpeechTimeLeft.estimating
    @Published private(set) var progress: Double?
    @Published private(set) var installed: Bool

    init(installed: Bool) { self.installed = installed }
    @Published private(set) var message: String?

    func download() {
        guard job == nil, !installed, LocalTextModel.supported else { return }
        message = nil
        rate = OnDeviceDownloadRateEstimator()
        timeLeft = .estimating
        progress = 0
        job = Task {
            let ticker = Task {
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(1))
                    timeLeft = rate.timeLeft(at: ProcessInfo.processInfo.systemUptime)
                }
            }
            defer {
                ticker.cancel()
                job = nil
                progress = nil
            }
            do {
                let size = installer.model.size
                try await installer.install { [weak self] bytes in
                    Task { @MainActor in
                        guard let self, let current = self.progress else { return }
                        let fraction = min(1, Double(bytes) / Double(size))
                        guard fraction > current else { return }
                        self.rate.record(fraction: fraction, at: ProcessInfo.processInfo.systemUptime)
                        self.progress = fraction
                    }
                }
                installed = installer.model.isInstalled
            } catch {
                if !Task.isCancelled {
                    message = (error as? LocalTextError)?.localizedDescription ?? "Download failed. Check your connection and try again."
                }
            }
        }
    }

    func cancel() { job?.cancel() }

    func remove() {
        guard job == nil else { return }
        do {
            try FileManager.default.removeItem(at: installer.model.file)
            Task { await LocalTextEngine.shared.unload() }
            message = nil
        } catch {
            message = "Could not remove the text model."
        }
        installed = installer.model.isInstalled
    }
}
