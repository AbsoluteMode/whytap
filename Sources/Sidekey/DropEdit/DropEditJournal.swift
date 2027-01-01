import Darwin
import Foundation

/// The unified log can rotate away before the next investigation. Keep a
/// small copy of the same metadata only in the maintainer's local build.
/// The serial queue owns lastDay. Disk errors never block a dictation.
final class DropEditJournal: @unchecked Sendable {
    static let owner: DropEditJournal? = {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              Bundle.main.bundleIdentifier == BuildConfig.bundleID,
              Bundle.main.object(forInfoDictionaryKey: "ExodiaLocalBuild") as? String == "arm64",
              Bundle.main.object(forInfoDictionaryKey: "ExodiaBuildComposition") != nil else { return nil }
        return DropEditJournal(directory: URL.cachesDirectory
            .appending(path: BuildConfig.bundleID).appending(path: "DropEdit"))
    }()

    private let directory: URL
    private let now: @Sendable () -> Date
    private let queue = DispatchQueue(label: "Whytap.EditDiagnostics", qos: .utility)
    private var lastDay: Int?
    static let dailyLimit = 512 * 1024

    init(directory: URL, now: @escaping @Sendable () -> Date = { .now }) {
        self.directory = directory
        self.now = now
    }

    func append(_ event: DropEditDiagnostics.Entry) {
        let date = now()
        queue.async { self.write(event, at: date) }
    }

    func flush() { queue.sync {} }

    private func write(_ event: DropEditDiagnostics.Entry, at date: Date) {
        let day = Int(date.timeIntervalSince1970 / 86_400)
        if lastDay != day {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard dir >= 0 else { return }
        defer { close(dir) }
        var info = stat()
        var volume = statfs()
        guard fstat(dir, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              fstatfs(dir, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { return }
        if lastDay != day {
            // Retain today and the two preceding UTC dates, even across
            // restarts. Never follow or remove unrelated cache entries.
            if let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
                for name in names {
                    guard let number = Int(name.dropFirst(5).dropLast(4)), name == "edit-\(number).log",
                          !(day - 2...day).contains(number) else { continue }
                    unlinkat(dir, name, 0)
                }
            }
            lastDay = day
        }
        let flags = O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY
        let fd = openat(dir, "edit-\(day).log", flags, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let stamp = date.ISO8601Format(.init(includingFractionalSeconds: true, timeZone: .gmt))
        let line = Data("\(stamp) \(event.line)\n".utf8)
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              info.st_size <= Self.dailyLimit - line.count else { return }
        try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: line)
    }
}
