import Darwin
import Foundation

/// Single writer for history.json. Encoding, file checks and atomic commits
/// all run off the main actor.
actor NotifyArchive {
    static let eventLimit = 500
    // The source name can occur twice (also the default title), with slash
    // escaping. The payload can expand up to 3x through URL percent encoding.
    // Leave 1 KiB for keys, generated fields, delimiters and defaults per row.
    // A character count alone cannot bound UTF-8 with combining characters.
    static let byteLimit = eventLimit * (4 * NotifyRegistry.maxManifestBytes
        + 3 * NotifyLineDecoder.maxLineBytes + 1024)

    private struct Version: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: Int
        let seconds: Int
        let nanos: Int

        init(_ info: stat) throws {
            guard info.st_mode & S_IFMT == S_IFREG else { throw NotifyError.historyUnavailable }
            device = info.st_dev
            inode = info.st_ino
            size = Int(info.st_size)
            seconds = info.st_mtimespec.tv_sec
            nanos = info.st_mtimespec.tv_nsec
        }

        static func read(_ file: URL) throws -> Self? {
            var info = stat()
            if lstat(file.path, &info) == 0 { return try Self(info) }
            if errno == ENOENT { return nil }
            throw NotifyError.historyUnavailable
        }
    }

    private struct Contents: Decodable {
        var events: [LocalNotificationEvent] = []
        init(from decoder: Decoder) throws {
            var rows = try decoder.unkeyedContainer()
            guard let count = rows.count, count <= eventLimit else { throw NotifyError.historyUnavailable }
            while !rows.isAtEnd { events.append(try rows.decode(LocalNotificationEvent.self)) }
        }
    }

    private let url: URL
    private let maxBytes: Int
    private var version: Version?
    private var events: [LocalNotificationEvent]?
    private var revision = 0

    init(url: URL, maxBytes: Int = NotifyArchive.byteLimit) {
        self.url = url
        self.maxBytes = maxBytes
    }

    func load() throws -> (Int, [LocalNotificationEvent]) {
        let disk = try Version.read(url)
        if let events, disk == version { return (revision, events) }
        let loaded = try disk.map(read) ?? []
        if events != nil { revision += 1 }
        events = loaded
        version = disk
        return (revision, loaded)
    }

    private func read(_ expected: Version) throws -> [LocalNotificationEvent] {
        guard expected.size <= maxBytes else { throw NotifyError.historyUnavailable }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw NotifyError.historyUnavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, try Version(info) == expected,
              let data = try file.read(upToCount: expected.size + 1), data.count == expected.size
        else { throw NotifyError.historyUnavailable }
        return try JSONDecoder().decode(Contents.self, from: data).events
    }

    func insert(_ event: LocalNotificationEvent, lifetime: NotifySourceLifetime? = nil) throws -> (Int, [LocalNotificationEvent])? {
        guard lifetime?.isCancelled != true else { return nil }
        var next = try load().1
        let id = MeetingReadyNotifications.deduplicationID(event)
        guard !next.contains(where: { MeetingReadyNotifications.deduplicationID($0) == id }) else { return nil }
        next.insert(event, at: 0)
        return try save(Array(next.prefix(Self.eventLimit)), lifetime: lifetime)
    }

    func markRead() throws -> (Int, [LocalNotificationEvent]) {
        try save(load().1.map { var item = $0; item.read = true; return item })
    }

    func clear(source: String?) throws -> (Int, [LocalNotificationEvent]) {
        let history = try load().1
        guard let source else { return try save([]) }
        return try save(history.filter { $0.source != source })
    }

    private func save(_ next: [LocalNotificationEvent], lifetime: NotifySourceLifetime? = nil) throws -> (Int, [LocalNotificationEvent]) {
        try Task.checkCancellation()
        let data = try JSONEncoder().encode(next)
        guard data.count <= maxBytes else { throw NotifyError.historyUnavailable }
        let directory = url.deletingLastPathComponent()
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(".history-\(UUID().uuidString).tmp")
        defer { try? files.removeItem(at: temporary) }
        guard files.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]),
              let saved = try Version.read(temporary), saved.size == data.count,
              try Version.read(url) == version else { throw NotifyError.historyUnavailable }
        // A stop or source edit during a large write invalidates pending output.
        guard lifetime?.isCancelled != true else { throw CancellationError() }
        try Task.checkCancellation()
        guard rename(temporary.path, url.path) == 0 else { throw NotifyError.historyUnavailable }
        version = saved
        events = next
        revision += 1
        return (revision, next)
    }
}
