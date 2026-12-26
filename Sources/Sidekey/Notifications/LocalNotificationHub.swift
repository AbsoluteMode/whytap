import AppKit
import Combine
import Foundation

actor NotifyArchive {
    private let url: URL
    private var events: [LocalNotificationEvent]?
    private var revision = 0
    init(url: URL) { self.url = url }

    func load() throws -> (Int, [LocalNotificationEvent]) {
        if events == nil {
            if FileManager.default.fileExists(atPath: url.path) {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 8 * 1024 * 1024 else { throw NotifyError.historyUnavailable }
                events = Array(try JSONDecoder().decode([LocalNotificationEvent].self, from: Data(contentsOf: url)).prefix(500))
            } else { events = [] }
        }
        return (revision, events!)
    }

    func insert(_ event: LocalNotificationEvent) throws -> (Int, [LocalNotificationEvent])? {
        var next = try load().1
        guard !next.contains(where: { $0.id == event.id }) else { return nil }
        next.insert(event, at: 0)
        return try save(Array(next.prefix(500)))
    }
    func markRead() throws -> (Int, [LocalNotificationEvent]) {
        try save(load().1.map { var item = $0; item.read = true; return item })
    }
    func clear(source: String?) throws -> (Int, [LocalNotificationEvent]) {
        let history = try load().1 // Never overwrite an unreadable existing history.
        guard let source else { return try save([]) }
        return try save(history.filter { $0.source != source })
    }
    private func save(_ next: [LocalNotificationEvent]) throws -> (Int, [LocalNotificationEvent]) {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(next).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        events = next; revision += 1
        return (revision, next)
    }
}

/// One queue and durable events shared by the pill and Notify history.
@MainActor
final class LocalNotificationHub: ObservableObject {
    static let shared = LocalNotificationHub(directory: NotifyPaths.root, caseCheck: CaseVaultService.shared.historyCheck, onArrival: {
        NotificationSoundPlayer.shared.play(NotificationSoundSettings.shared.sound(for: $0.source))
    })
    @Published private(set) var history: [LocalNotificationEvent] = []
    @Published private(set) var current: LocalNotificationEvent?
    @Published private(set) var deadline: Date?
    @Published private(set) var error: String?
    // Only the in-memory Notify surface receives these names. Keep Case
    // out of NotifyArchive, script events, sound and the regular popup.
    private let caseCheck: CaseHistoryCheck?
    @Published private(set) var caseEntries: [CaseHistoryNotice] = []
    var isHistoryEmpty: Bool { history.isEmpty && caseEntries.isEmpty }
    var unreadCount: Int { history.filter { !$0.read }.count + caseEntries.filter { !$0.read }.count }
    var openMeeting: ((UUID) -> Void)?
    var openDropHistory: ((Int64) -> Void)?
    var setInputLanguage: ((String) -> Void)?
    private var currentTaskBanner: TaskStatusNotifications.Banner?
    var showingTask: Bool { currentTaskBanner != nil }
    let clearPresentations = PassthroughSubject<String?, Never>()
    private let archive: NotifyArchive
    private let onArrival: (LocalNotificationEvent) -> Void
    private var historyRevision = -1
    private var queue: [(event: LocalNotificationEvent, task: TaskStatusNotifications.Banner?)] = []
    private var dismissTask: Task<Void, Never>?
    private var remaining: TimeInterval?
    private var suspended = false
    private var hovered = false
    private var timerGeneration = UUID()

    init(directory: URL, caseCheck: CaseHistoryCheck? = nil, onArrival: @escaping (LocalNotificationEvent) -> Void = { _ in }) {
        archive = NotifyArchive(url: directory.appendingPathComponent("history.json"))
        self.onArrival = onArrival
        self.caseCheck = caseCheck
        caseCheck?.$notifications.assign(to: &$caseEntries)
    }
    func load() async {
        do { updateHistory(try await archive.load()) }
        catch { self.error = "Couldn’t read notification history. Its file has been preserved." }
    }
    @discardableResult
    func receive(_ event: LocalNotificationEvent, taskBanner: TaskStatusNotifications.Banner? = nil) async -> Bool {
        do {
            guard let snapshot = try await archive.insert(event) else { return false }
            updateHistory(snapshot)
            // A clear may have completed while this disk operation was in
            // flight. An older receipt must not replay an already-cleared item.
            guard history.contains(where: { $0.id == event.id }) else { return true }
            guard !suspended, taskBanner?.isCurrent() != false else { return true }
            let presentedCount = current == nil ? 0 : 1
            if presentedCount + queue.count < 33 {
                queue.append((taskBanner?.event ?? event, taskBanner))
                if current == nil { advance() }
                onArrival(event)
            }
            return true
        } catch { self.error = "Couldn’t save notification history."; return false }
    }
    func markCaseRead() { caseCheck?.markNotificationsRead() }
    func markRead() async {
        markCaseRead()
        do { updateHistory(try await archive.markRead()) }
        catch { self.error = "Couldn’t update notification history." }
    }
    func clearCaseNotifications() { caseCheck?.clearNotifications() }

    func clear(source: String? = nil) async {
        clearPresentations.send(source)
        if source == nil { clearCaseNotifications() }
        do {
            updateHistory(try await archive.clear(source: source))
            // A newer arrival can overtake this continuation. An unrelated
            // queued card can also outlive the 500-event archive.
            let retainedIDs = Set(history.map(\.id))
            let cleared: (LocalNotificationEvent) -> Bool = { event in
                (source == nil || event.source == source) && !retainedIDs.contains(event.id)
            }
            queue.removeAll { cleared($0.event) }
            if current.map(cleared) ?? true { advance() }
        }
        catch { self.error = "Couldn’t clear notification history." }
    }
    /// Drop only live popups that left the collapsed scope. Preserve the
    /// history and any unrelated source's deadline and hover state.
    func removeStaleTaskBanners() {
        queue.removeAll { $0.task?.isCurrent() == false }
        if currentTaskBanner?.isCurrent() == false { advance() }
    }
    func setSuspended(_ value: Bool) {
        suspended = value
        if value { clearPresentations.send(nil); queue.removeAll(); advance() }
    }
    func isPresented(_ id: String) -> Bool {
        current?.id == id
    }
    func activate(_ event: LocalNotificationEvent,
                  openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        if isPresented(event.id), let banner = currentTaskBanner {
            if banner.isCurrent() { banner.open() }
            return
        }
        if let id = event.meetingID { openMeeting?(id) }
        else if let id = event.dropHistoryID { openDropHistory?(id) }
        else if let code = event.inputLanguageCode { setInputLanguage?(code) }
        else if let link = event.link { openLink(link) }
    }
    func dismiss() {
        guard let id = current?.id else { return }
        dismiss(id: id)
    }
    func dismiss(id: String) {
        guard isPresented(id) else { return }
        advance()
    }
    func setHovered(_ value: Bool) {
        guard current != nil else { return }
        guard hovered != value else { return }
        hovered = value
        if value {
            remaining = max(0, deadline?.timeIntervalSinceNow ?? 0)
            dismissTask?.cancel()
        } else if let seconds = remaining {
            remaining = nil; schedule(after: seconds)
        }
    }
    private func updateHistory(_ snapshot: (Int, [LocalNotificationEvent])) {
        guard snapshot.0 >= historyRevision else { return }
        historyRevision = snapshot.0; history = snapshot.1; error = nil
    }
    private func advance() {
        dismissTask?.cancel(); remaining = nil; hovered = false
        timerGeneration = UUID()
        guard !queue.isEmpty else {
            currentTaskBanner = nil
            current = nil
            deadline = nil
            return
        }
        let next = queue.removeFirst()
        currentTaskBanner = next.task
        current = next.event
        schedule(after: next.event.resolvedDuration)
    }
    private func schedule(after seconds: TimeInterval) {
        dismissTask?.cancel()
        let generation = UUID()
        timerGeneration = generation
        deadline = Date().addingTimeInterval(seconds)
        if hovered { remaining = seconds; return }
        dismissTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) }
            catch { return }
            guard let self, self.timerGeneration == generation else { return }
            self.advance()
        }
    }
}
