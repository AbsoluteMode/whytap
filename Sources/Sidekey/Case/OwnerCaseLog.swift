#if WHYTAP_OWNER_CASE_JOURNAL
import Darwin
import Foundation

/// Only typed Case Protect metadata can enter this private, local journal.
final class OwnerCaseLog: @unchecked Sendable {
    static let shared = OwnerCaseLog(directory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".whytap-owner-local/case-protect", isDirectory: true))

    private let directory: URL
    private let queue = DispatchQueue(label: "Whytap.OwnerCaseLog", qos: .utility)

    init(directory: URL) {
        self.directory = directory
    }

    var isEnabled: Bool {
        guard let dir = openDirectory() else { return false }
        close(dir)
        return true
    }

    func append(_ event: OwnerCaseEvent) {
        queue.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .custom { date, encoder in
                var field = encoder.singleValueContainer()
                try field.encode(date.ISO8601Format(.init(includingFractionalSeconds: true, timeZone: .gmt)))
            }
            guard var line = try? encoder.encode(event) else { return }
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
        // The directory is the opt-in. Recheck it even for previously queued events.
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
