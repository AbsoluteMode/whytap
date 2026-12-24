#if WHYTAP_OWNER_SWITCH_JOURNAL
import Darwin
import Foundation

/// Owner builds only. Keep the dataset outside app exports, settings and system logs.
final class OwnerSwitchLog: @unchecked Sendable {
    static let shared = OwnerSwitchLog(directory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".whytap-owner-local/switch-decisions", isDirectory: true))

    private let directory: URL
    private let queue = DispatchQueue(label: "Whytap.OwnerSwitchLog", qos: .utility)

    init(directory: URL) {
        self.directory = directory
    }

    var isEnabled: Bool {
        guard let dir = openDirectory() else { return false }
        close(dir)
        return true
    }

    func append<Row: Encodable & Sendable>(_ row: Row) {
        queue.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard var line = try? encoder.encode(row) else { return }
            line.append(0x0A)
            self.write(line)
        }
    }

    func flush() {
        queue.sync {}
    }

    private func openDirectory() -> Int32? {
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard dir >= 0 else { return nil }
        var info = stat()
        var volume = statfs()
        guard fstat(dir, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o7777 == 0o700,
              fstatfs(dir, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else {
            close(dir)
            return nil
        }
        return dir
    }

    private func write(_ line: Data) {
        // Recheck on every write. Removing the directory stops logging, even for queued rows.
        guard let dir = openDirectory() else { return }
        defer { close(dir) }
        let flags = O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY | O_CLOEXEC
        let fd = openat(dir, "events.jsonl", flags, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & 0o7777 == 0o600 else { return }
        try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: line)
    }
}
#endif
