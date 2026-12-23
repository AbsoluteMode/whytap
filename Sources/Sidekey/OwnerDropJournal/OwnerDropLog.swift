#if WHYTAP_OWNER_DROP_JOURNAL
import Darwin
import Foundation

/// Only the owner build includes this writer. Removing the private directory stops future writes.
final class OwnerDropLog: @unchecked Sendable {
    static let shared = OwnerDropLog(directory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".whytap-owner-local/drop-pairs", isDirectory: true))

    private let directory: URL
    private let queue = DispatchQueue(label: "Whytap.OwnerDropLog", qos: .utility)

    init(directory: URL) {
        self.directory = directory
    }

    func submit(id: UUID, bundleID: String, before: String, after: String, trigger: String, at: Date) {
        queue.async {
            let row = Row(id: id, at: at, app: bundleID, trigger: trigger, before: before,
                          after: after, delta: Delta(before: before, after: after))
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard var line = try? encoder.encode(row) else { return }
            line.append(0x0A)
            self.append(line)
        }
    }

    func flush() {
        queue.sync {}
    }

    var isEnabled: Bool {
        guard let dir = openDirectory() else { return false }
        close(dir)
        return true
    }

    private func openDirectory() -> Int32? {
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard dir >= 0 else { return nil }
        var info = stat()
        var volume = statfs()
        guard fstat(dir, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              fstatfs(dir, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else {
            close(dir)
            return nil
        }
        return dir
    }

    private func append(_ line: Data) {
        guard let dir = openDirectory() else { return }
        defer { close(dir) }
        var info = stat()
        // Pin the checked directory and reject links, shared files and non-regular destinations.
        let flags = O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY | O_CLOEXEC
        let fd = openat(dir, "pairs.jsonl", flags, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & 0o777 == 0o600 else { return }
        try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: line)
    }

    private struct Row: Encodable {
        let schemaVersion = 1
        let id: UUID
        let at: Date
        let app, trigger, before, after: String
        let delta: Delta
    }

    private struct Delta: Encodable {
        let startUTF16: Int
        let removed, inserted: String

        init(before: String, after: String) {
            var old = before[...]
            var new = after[...]
            // Swift Character equality folds canonical equivalents. Compare their original bytes.
            while !old.isEmpty, !new.isEmpty, old.prefix(1).utf8.elementsEqual(new.prefix(1).utf8) {
                old.removeFirst()
                new.removeFirst()
            }
            startUTF16 = old.startIndex.utf16Offset(in: before)
            while !old.isEmpty, !new.isEmpty, old.suffix(1).utf8.elementsEqual(new.suffix(1).utf8) {
                old.removeLast()
                new.removeLast()
            }
            removed = String(old)
            inserted = String(new)
        }
    }
}
#endif
