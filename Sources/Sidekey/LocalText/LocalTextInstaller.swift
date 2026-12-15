import Foundation

// Only explicit setup talks to the network. The pinned revision and digest
// belong to the app, never to a downloaded configuration or a synced route.
struct LocalTextInstaller: Sendable {
    var model = LocalTextModel.current

    private final class Progress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let report: @Sendable (Int64) -> Void
        // Accessed only by the session's serial delegate queue, one task per install.
        private var observation: NSKeyValueObservation?

        init(report: @escaping @Sendable (Int64) -> Void) { self.report = report }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            observation = task.observe(\.countOfBytesReceived, options: [.old, .new]) { [report] _, change in
                guard let bytes = change.newValue,
                      bytes / 4_000_000 > (change.oldValue ?? 0) / 4_000_000 else { return }
                report(bytes)
            }
        }
    }

    func install(report: @escaping @Sendable (Int64) -> Void) async throws {
        if FileManager.default.fileExists(atPath: model.file.path) {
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
        try FileManager.default.moveItem(at: temp, to: destination)
    }
}

@MainActor
final class LocalModeController: ObservableObject {
    static let shared = LocalModeController()
    private let installer = LocalTextInstaller()
    private var job: Task<Void, Never>?
    @Published private(set) var progress: Double?
    @Published private(set) var installed = FileManager.default.fileExists(atPath: LocalTextModel.current.file.path)
    @Published private(set) var message: String?
    @Published private(set) var preparingSpeech = false

    static func canSwitch(_ app: AppState) -> Bool {
        app.phase == .idle && app.agentPhase == .idle && !app.translationActive
    }

    func enable(speech: OnDeviceSpeechModelController) {
        guard job == nil else { return }
        message = nil
        progress = installed ? 1 : 0
        job = Task {
            defer {
                job = nil
                progress = nil
                preparingSpeech = false
                installed = FileManager.default.fileExists(atPath: installer.model.file.path)
            }
            do {
                let size = installer.model.size
                try await installer.install { [weak self] bytes in
                    Task { @MainActor in
                        guard let self, let current = self.progress else { return }
                        self.progress = max(current, min(1, Double(bytes) / Double(size)))
                    }
                }
                try Task.checkCancellation()
                preparingSpeech = true
                await speech.refresh()
                switch speech.status {
                case .ready: break
                case .loadFailed: await speech.prepare()
                default: await speech.download()
                }
                try Task.checkCancellation()
                guard speech.status == .ready else {
                    message = "Finish setting up speech below, then turn on local mode."
                    return
                }
                guard Self.canSwitch(.shared) else {
                    message = "Ready. Finish the current request or dismiss Retry, then turn on local mode."
                    return
                }
                AIRoutingStore.shared.setLocalMode(true)
            } catch {
                if !Task.isCancelled {
                    message = (error as? LocalTextError)?.localizedDescription ?? "Setup failed. Check your connection and try again."
                }
            }
        }
    }

    func cancel() { job?.cancel() }

    func disable() {
        guard job == nil, Self.canSwitch(.shared) else { return }
        AIRoutingStore.shared.setLocalMode(false)
        message = nil
        Task { await LocalTextEngine.shared.unload() }
    }

    func remove() {
        guard job == nil, !AIRoutingStore.shared.localMode else { return }
        do {
            try FileManager.default.removeItem(at: installer.model.file)
            message = nil
        } catch {
            message = "Could not remove the text model."
        }
        installed = FileManager.default.fileExists(atPath: installer.model.file.path)
    }
}
