import Darwin
import Foundation

/// A checkpoint contains filesystem metadata only. It advances the same
/// way whether the file had a match or not. Never store paths or line data.
struct CaseHistoryCursor: Codable, Equatable, Sendable {
    let size: Int64
    let offset: Int64
}

struct CaseHistoryReader {
    typealias Positions = [String: CaseHistoryCursor]

    enum Status: Equatable {
        case noKeys, unavailable, waiting, watching, limited
    }

    struct Result {
        var positions: Positions
        var events: CaseHistoryEvents
        var matches: Set<UUID> = []
        var status: Status = .watching
    }

    let home: URL
    let source: CaseHistorySource
    let matcher: CaseHistoryMatcher
    let launchedAt: Date

    static let catchUp = 4 * 1024 * 1024
    private static let maxFiles = 64
    private static let maxBytesPerPass = 8 * 1024 * 1024
    private static let maxEntries = 20_000
    private static let window: TimeInterval = 24 * 60 * 60
    private static let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK

    private struct File {
        var path: String
        var info: stat

        var modified: Date {
            Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) +
                 TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
        }

        var identity: String {
            "\(info.st_dev)-\(info.st_ino)-\(info.st_birthtimespec.tv_sec)-\(info.st_birthtimespec.tv_nsec)"
        }
    }

    func scan(from positions: Positions, events: CaseHistoryEvents = .init(), now: Date = Date()) -> Result {
        var result = Result(positions: positions, events: events)
        guard !matcher.isEmpty else { result.status = .noKeys; return result }
        let root = home.appendingPathComponent(source.folder, isDirectory: true).path
        let cutoff = max(launchedAt, now.addingTimeInterval(-Self.window))
        var files: [File] = []
        var remaining = Self.maxEntries
        var partial = false
        let depth = source == .codex ? 3 : 1

        // Codex stores rollouts under YYYY/MM/DD. Claude Code writes
        // sessions directly in each project. Do not descend into other trees.
        func collect(_ path: String, level: Int) {
            guard !Task.isCancelled, remaining > 0 else { return }
            let fd = open(path, Self.flags | O_DIRECTORY)
            guard fd >= 0 else {
                if level == 0 { result.status = .unavailable } else { partial = true }
                return
            }
            var volume = statfs()
            guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
                  let directory = fdopendir(fd) else {
                close(fd)
                if level == 0 { result.status = .unavailable } else { partial = true }
                return
            }
            defer { closedir(directory) }
            while !Task.isCancelled, remaining > 0, let entry = readdir(directory) {
                remaining -= 1
                let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                    pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                        String(validatingUTF8: $0)
                    }
                }
                guard let name, !name.hasPrefix(".") else { continue }
                if level < depth {
                    if source == .codex {
                        guard name.utf8.count == (level == 0 ? 4 : 2),
                              name.utf8.allSatisfy({ (48...57).contains($0) }) else { continue }
                    }
                    guard entry.pointee.d_type == DT_DIR else { continue }
                    collect(path + "/" + name, level: level + 1)
                    continue
                }
                guard name.hasSuffix(".jsonl"), source != .codex || name.hasPrefix("rollout-") else { continue }
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1 else { continue }
                let file = File(path: path + "/" + name, info: info)
                guard file.modified >= cutoff else { continue }
                files.append(file)
            }
        }

        collect(root, level: 0)
        guard result.status != .unavailable, !Task.isCancelled else { return result }
        files.sort {
            $0.modified == $1.modified ? $0.info.st_ino > $1.info.st_ino : $0.modified > $1.modified
        }
        let recent = files.prefix(Self.maxFiles)
        var budget = Self.maxBytesPerPass
        for file in recent {
            guard !Task.isCancelled else { return result }
            let cursor = positions[file.identity]
            // JSONL writers append. A timestamp change alone must not
            // replay a consumed record in an otherwise unchanged file.
            if cursor?.size == file.info.st_size { continue }
            // Read the whole new portion, within a hard limit. A chat that
            // just started may already have a long tool result after a key.
            let previous = cursor.flatMap {
                $0.size >= 0 && $0.size < file.info.st_size && (0...$0.size).contains($0.offset) ? $0.offset : nil
            } ?? 0
            let start = max(previous, file.info.st_size - Int64(Self.catchUp + 1))
            let count = Int(file.info.st_size - start)
            if count > budget { partial = true; continue }
            budget -= count
            guard let next = read(file, from: start, previous: previous, result: &result) else {
                partial = true
                continue
            }
            result.positions[file.identity] = next
        }
        if result.positions.count > Self.maxFiles * 2 {
            let current = Set(recent.map(\.identity))
            result.positions = result.positions.filter { current.contains($0.key) }
        }
        if partial || remaining == 0 || files.count > Self.maxFiles { result.status = .limited }
        else if files.isEmpty { result.status = .waiting }
        return result
    }

    private func read(_ file: File, from start: Int64, previous: Int64, result: inout Result) -> CaseHistoryCursor? {
        let fd = open(file.path, Self.flags)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var actual = stat()
        guard fstat(fd, &actual) == 0, actual.st_dev == file.info.st_dev,
              actual.st_ino == file.info.st_ino, actual.st_nlink == 1,
              actual.st_mode & S_IFMT == S_IFREG, !Task.isCancelled else { return nil }
        let size = file.info.st_size
        // Start one byte early when clipping the tail. Discard the partial
        // first line, but keep a record that starts exactly at the boundary.
        var bytes = Data(count: Int(size - start))
        if !bytes.isEmpty {
            let count = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, start) }
            guard count == bytes.count else { return nil }
        }
        let identity = file.identity
        var begin = 0
        var next = previous
        var clipped = start > previous
        while !Task.isCancelled, let end = bytes[begin...].firstIndex(of: 10) {
            if !clipped, end > begin {
                autoreleasepool {
                    guard let record = try? JSONSerialization.jsonObject(with: bytes[begin..<end]) as? [String: Any],
                          let time = CaseHistoryEvents.time(of: record), time >= launchedAt else { return }
                    matcher.inspect(record, from: source) { key, text in
                        if result.events.insert(record, at: time, source: source, file: identity, key: key, text: text) {
                            result.matches.insert(key)
                        }
                    }
                }
            }
            clipped = false
            begin = end + 1
            next = start + Int64(begin)
        }
        // A writer may have flushed half a JSON record. Re-read only that
        // unfinished suffix when the file grows.
        return CaseHistoryCursor(size: size, offset: next)
    }
}
