import Foundation
import Combine

@MainActor
final class MonitorStore: ObservableObject {
    @Published private(set) var dashboards: [MonitorDashboard] = []
    @Published private(set) var readings: [MonitorServerReading] = []
    @Published private(set) var dashboardError: String?
    @Published private(set) var serverError: String?
    @Published private(set) var refreshSeconds: Double = 15
    /// Server status was deleted like any other board: it is not listed and
    /// Whytap does not connect to the servers in servers.json.
    @Published private(set) var serverStatusRemoved = false
    /// Server status is a board only for a user who set servers up: it is
    /// listed while servers.json names at least one server (or cannot be
    /// read, so the mistake is visible) and the board was not deleted.
    /// WHY: .project-docs/decisions/2026-11-23-monitor-server-status-optional.md
    @Published private(set) var serverStatusListed = false
    /// Saved dashboards plus a usable Server status board, after each reload.
    // WHY: .project-docs/decisions/2026-11-25-settings-features-refresh.md
    @Published private(set) var availableDashboardCount = 0

    /// Server status's ID in the deleted list; never a snapshot's ID.
    static let serverStatusID = "server-status"

    let root: URL
    private let collector: (MonitorServer) async throws -> MonitorServerMetrics
    /// The servers being polled. A poll belongs to the configuration it
    /// started with: once that is removed, emptied, unreadable or replaced,
    /// the poll in flight is cancelled before it can reach SSH.
    /// WHY: .project-docs/decisions/2026-11-23-monitor-server-status-optional.md
    private var configuration: MonitorServerConfiguration? {
        didSet { if configuration != oldValue { refreshTask?.cancel() } }
    }
    private var task: Task<Void, Never>?
    private var lastServerRefresh: Date?
    private var refreshRequested = false
    private var generation: UInt64 = 0
    /// Monotonic within this store. Ignore late reads after a close, a
    /// deletion on either surface, or a more recent completed reload.
    private var startedRead: UInt64 = 0
    private var appliedRead: UInt64 = 0
    /// The server poll in flight; cancelled as soon as polling is no longer
    /// allowed, so a poll still preparing its connection never reaches SSH.
    private var refreshTask: Task<Void, Never>?
    /// Island and Toolbox each have a store; a Delete on one reaches the
    /// others at once through this notification (object: the Monitor root),
    /// so their polls in flight are cancelled too, not on their next loop.
    static let removedDashboardsChanged = Notification.Name("Whytap.Monitor.removedDashboardsChanged")
    private var removedListObserver: AnyCancellable?
    /// How long Delete waits for an installer holding the deleted list.
    var removedListLockTimeout: TimeInterval = 2

    init(root: URL = MonitorPaths.root,
         collector: @escaping (MonitorServer) async throws -> MonitorServerMetrics = {
             try await MonitorServerCollector().collect($0)
         }) {
        self.root = root
        self.collector = collector
        // The first store may predate the directory. Standardizing its URL
        // after creation can add a trailing slash without changing the path.
        let ownRootPath = root.standardizedFileURL.path
        // Posted synchronously on the main thread by deleteDashboard.
        removedListObserver = NotificationCenter.default.publisher(for: Self.removedDashboardsChanged)
            .filter { ($0.object as? URL)?.standardizedFileURL.path == ownRootPath }
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.applyRemoval() }
            }
    }

    var dashboardsDirectory: URL { root.appendingPathComponent("dashboards", isDirectory: true) }

    func start(pollServers: Bool = true) {
        guard task == nil else { return }
        try? FileManager.default.createDirectory(at: dashboardsDirectory, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        generation &+= 1
        let runGeneration = generation
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.generation == runGeneration else { break }
                await self.reloadFiles()
                guard !Task.isCancelled, self.generation == runGeneration else { break }
                let due = self.lastServerRefresh.map { Date().timeIntervalSince($0) >= self.refreshSeconds } ?? true
                if pollServers && (due || self.refreshRequested) {
                    self.refreshRequested = false
                    let finished = await self.refreshServers(generation: runGeneration)
                    guard !Task.isCancelled, self.generation == runGeneration else { break }
                    // A poll cancelled for a replaced configuration leaves the
                    // new one due at once instead of a whole interval later.
                    if finished { self.lastServerRefresh = Date() }
                }
                do { try await Task.sleep(nanoseconds: 2_000_000_000) }
                catch { break }
            }
        }
    }

    func stop() {
        appliedRead = startedRead
        generation &+= 1
        task?.cancel()
        task = nil
        lastServerRefresh = nil
        readings = readings.map { value in
            var reading = value
            reading.refreshing = false
            return reading
        }
    }

    func requestRefresh() {
        refreshRequested = true
    }

    private struct DashboardFiles: Sendable {
        let dashboards: [MonitorDashboard]
        let filesByID: [String: [URL]]
        let error: String?
    }

    /// Include duplicates so Delete can remove every file with the same ID.
    private nonisolated static func readDashboards(in dashboardsDirectory: URL,
                                                  removed: MonitorRemovedDashboards?) -> DashboardFiles {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: dashboardsDirectory,
                                                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                                                options: [.skipsHiddenFiles])) ?? []
        var decoded: [MonitorDashboard] = []
        var rejected = 0
        var ids = Set<String>()
        var filesByID: [String: [URL]] = [:]
        // WHY: .project-docs/decisions/2026-11-21-monitor-dashboard-delete.md
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "json" {
            if Task.isCancelled { break }
            do {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      (values.fileSize ?? Int.max) <= 2_000_000 else {
                    throw MonitorValidationError.invalidDashboard
                }
                let dashboard = try MonitorDashboard.decode(Data(contentsOf: file))
                filesByID[dashboard.id, default: []].append(file)
                // A deleted board stays hidden while its collector rewrites it.
                if removed?.contains(dashboard.id) == true { continue }
                guard ids.insert(dashboard.id).inserted else { throw MonitorValidationError.invalidDashboard }
                decoded.append(dashboard)
            } catch { rejected += 1 }
        }
        decoded.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let error: String?
        if removed == nil {
            error = "The list of deleted dashboards could not be read. Ask your agent to validate removed-dashboards.json."
        } else {
            error = rejected > 0 ? "\(rejected) dashboard file(s) could not be loaded. Ask your agent to validate them." : nil
        }
        return DashboardFiles(dashboards: decoded, filesByID: filesByID, error: error)
    }

    /// Decoding and comparing large arrays of points must both happen off
    /// the main actor. Only return changed arrays for publication.
    @concurrent
    private nonisolated static func readChanges(in directory: URL, removed: MonitorRemovedDashboards?,
                                               previous: [MonitorDashboard]) async -> ([MonitorDashboard]?, String?) {
        let files = readDashboards(in: directory, removed: removed)
        return (files.dashboards == previous ? nil : files.dashboards, files.error)
    }

    func reloadFiles() async {
        startedRead &+= 1
        let request = startedRead
        let comparedTo = appliedRead
        let removed = try? MonitorRemovedDashboards.load(root: root)
        let previous = dashboards
        let (changed, error) = await Self.readChanges(in: dashboardsDirectory, removed: removed, previous: previous)
        guard !Task.isCancelled, request > appliedRead else { return }
        // A concurrent earlier read may have published during our comparison.
        let overlapped = comparedTo != appliedRead
        appliedRead = request
        if overlapped {
            let latest = changed ?? previous
            if dashboards != latest { dashboards = latest }
        } else if let changed {
            dashboards = changed
        }
        if dashboardError != error { dashboardError = error }
        // Check the small polling controls after the asynchronous chart read,
        // immediately before the caller can start a server refresh.
        reloadServers(removed: try? MonitorRemovedDashboards.load(root: root))
        updateCount()
    }

    /// Deletion is synchronous across surfaces. Revoke a preparing SSH poll
    /// and invalidate older snapshots before returning to the event loop.
    private func applyRemoval() {
        appliedRead = startedRead
        let removed = try? MonitorRemovedDashboards.load(root: root)
        if let removed, dashboards.contains(where: { removed.contains($0.id) }) {
            dashboards.removeAll { removed.contains($0.id) }
        }
        reloadServers(removed: removed)
        updateCount()
    }

    private func updateCount() {
        let count = dashboards.count + (serverStatusListed && serverError == nil ? 1 : 0)
        if count != availableDashboardCount { availableDashboardCount = count }
    }

    private func reloadServers(removed: MonitorRemovedDashboards?) {
        let fm = FileManager.default
        // WHY: .project-docs/decisions/2026-11-21-monitor-dashboard-delete.md
        let hidden = removed?.contains(Self.serverStatusID) == true
        if serverStatusRemoved != hidden { serverStatusRemoved = hidden }
        // Servers are polled only while the list is readable and does not
        // hold server-status: an unreadable list may hide a deletion, so it
        // pauses polling instead of resuming it.
        let pollingAllowed = removed != nil && !serverStatusRemoved
        if !pollingAllowed { refreshTask?.cancel() }
        let configFile = root.appendingPathComponent("servers.json")
        // A deleted Server status reads no configuration, so refreshServers
        // has nothing to connect to; servers.json itself stays as it is.
        guard !serverStatusRemoved, fm.fileExists(atPath: configFile.path) else {
            if serverStatusListed { serverStatusListed = false }
            configuration = nil
            if !readings.isEmpty { readings = [] }
            if serverError != nil { serverError = nil }
            return
        }
        do {
            let values = try configFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  (values.fileSize ?? Int.max) <= 128_000 else {
                throw MonitorValidationError.invalidServers
            }
            let newConfiguration = try MonitorServerConfiguration.decode(Data(contentsOf: configFile))
            // No servers named: nothing was set up, so there is no board.
            guard !newConfiguration.servers.isEmpty else {
                if serverStatusListed { serverStatusListed = false }
                configuration = nil
                if !readings.isEmpty { readings = [] }
                if serverError != nil { serverError = nil }
                return
            }
            if !serverStatusListed { serverStatusListed = true }
            guard pollingAllowed else {
                configuration = nil
                if !readings.isEmpty { readings = [] }
                let message = "Server status is paused until the list of deleted dashboards can be read. Ask your agent to validate removed-dashboards.json."
                if serverError != message { serverError = message }
                return
            }
            if newConfiguration != configuration {
                let previous = Dictionary(uniqueKeysWithValues: readings.map { ($0.id, $0) })
                readings = newConfiguration.servers.map { server in
                    if let reading = previous[server.id], reading.server == server { return reading }
                    return MonitorServerReading(server: server)
                }
                configuration = newConfiguration
                refreshSeconds = newConfiguration.refreshSeconds
                lastServerRefresh = nil
            }
            if serverError != nil { serverError = nil }
        } catch {
            // A file that is there but unreadable is a setup attempt: the
            // board stays listed and says what is wrong.
            if !serverStatusListed { serverStatusListed = true }
            configuration = nil
            let message = "Server configuration could not be loaded. Ask your agent to validate servers.json."
            if serverError != message { serverError = message }
            guard readings.contains(where: { !$0.refreshFailed }) else { return }
            readings = readings.map { reading in
                var stale = reading
                stale.refreshFailed = true
                return stale
            }
        }
    }

    /// Deletes one dashboard: records its ID as removed first (so a collector
    /// that rewrites the snapshot cannot bring it back), then removes every
    /// snapshot file with that ID. Server status is deleted the same way; it
    /// has no snapshot, and once listed Whytap stops polling its servers.
    /// Collectors, servers.json and other files in Monitor are never touched.
    /// Returns false when the board was no longer listed (another surface
    /// deleted it); its ID is still recorded.
    /// WHY: .project-docs/decisions/2026-11-21-monitor-dashboard-delete.md
    @discardableResult
    func deleteDashboard(id: String) async throws -> Bool {
        guard MonitorDashboard.validID(id) else {
            throw MonitorValidationError.invalidDashboard
        }
        let wasListed: Bool
        if id == Self.serverStatusID {
            // No dashboard can use this reserved ID. Do not delay cancellation
            // of a preparing server poll behind a large chart decode.
            wasListed = try MonitorRemovedDashboards.withLock(root: root, timeout: removedListLockTimeout) {
                var removed = try MonitorRemovedDashboards.load(root: root)
                reloadServers(removed: removed)
                if !removed.contains(id) {
                    removed.insert(id)
                    try removed.save(root: root)
                }
                return serverStatusListed
            }
        } else {
            wasListed = try await Self.deleteFiles(id: id, root: root, directory: dashboardsDirectory,
                                                   timeout: removedListLockTimeout)
        }
        NotificationCenter.default.post(name: Self.removedDashboardsChanged, object: root.standardizedFileURL)
        await reloadFiles()
        return wasListed
    }

    /// Keep discovery and unlinking together under the same lock as
    /// install-dashboard, even when the user dismisses the initiating view.
    private nonisolated static func deleteFiles(id: String, root: URL, directory: URL,
                                               timeout: TimeInterval) async throws -> Bool {
        try await Task.detached {
            try MonitorRemovedDashboards.withLock(root: root, timeout: timeout) {
                var removed = try MonitorRemovedDashboards.load(root: root)
                let files = readDashboards(in: directory, removed: removed)
                if !removed.contains(id) {
                    removed.insert(id)
                    try removed.save(root: root)
                }
                for file in files.filesByID[id] ?? [] {
                    guard file.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL
                    else { continue }
                    try? FileManager.default.removeItem(at: file)
                }
                return files.dashboards.contains { $0.id == id }
            }
        }.value
    }

    /// Returns false when the poll was cancelled before it finished.
    @discardableResult
    func refreshServers(generation refreshGeneration: UInt64? = nil) async -> Bool {
        guard let configuration else { return true }
        readings = readings.map { reading in
            var pending = reading
            pending.refreshing = true
            return pending
        }
        // Its own task, so reloadFiles can cancel it the moment Server status
        // is deleted (here or on another surface), the list turns unreadable
        // or the configuration it started with is no longer the current one.
        let poll = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.collect(configuration, generation: refreshGeneration)
        }
        refreshTask = poll
        await withTaskCancellationHandler { await poll.value } onCancel: { poll.cancel() }
        if refreshTask == poll { refreshTask = nil }
        if poll.isCancelled {
            readings = readings.map { reading in
                var idle = reading
                idle.refreshing = false
                return idle
            }
        }
        return !poll.isCancelled
    }

    private func collect(_ configuration: MonitorServerConfiguration, generation refreshGeneration: UInt64?) async {
        let collector = self.collector
        await withTaskGroup(of: (MonitorServer, MonitorServerMetrics?).self) { group in
            for server in configuration.servers {
                group.addTask {
                    do { return (server, try await collector(server)) }
                    catch { return (server, nil) }
                }
            }
            for await (server, metrics) in group {
                guard !Task.isCancelled,
                      refreshGeneration == nil || refreshGeneration == generation,
                      self.configuration?.servers.contains(server) == true,
                      let index = readings.firstIndex(where: { $0.server == server }) else { continue }
                readings[index].refreshing = false
                readings[index].refreshFailed = metrics == nil
                if let metrics {
                    readings[index].metrics = metrics
                    readings[index].observedAt = Date()
                }
            }
        }
    }
}
