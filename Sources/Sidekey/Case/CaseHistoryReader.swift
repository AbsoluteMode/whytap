import Darwin
import Foundation

/// A checkpoint contains filesystem metadata only. It advances the same
/// way whether the file had a match or not. Never store paths or line data.
struct CaseHistoryCursor: Codable, Equatable, Sendable {
    let size: Int64
    let offset: Int64
    var modified: Int64?
    // Undated appends need a baseline from this enabled period. Never
    // restore that authority from preferences after a restart.
    var epoch: Date?
    enum CodingKeys: String, CodingKey { case size, offset, modified }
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
        #if WHYTAP_OWNER_CASE_JOURNAL
        var origins: [UUID: OwnerCaseOrigin] = [:]
        #endif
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
    static let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK

    private struct File {
        var path: String
        var info: stat

        var modified: Date {
            Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) +
                 TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
        }

        var modification: Int64 {
            Int64(info.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_mtimespec.tv_nsec)
        }

        var identity: String {
            "\(info.st_dev)-\(info.st_ino)-\(info.st_birthtimespec.tv_sec)-\(info.st_birthtimespec.tv_nsec)"
        }
    }

    func scan(from positions: Positions, events: CaseHistoryEvents = .init(), now: Date = Date()) -> Result {
        var result = Result(positions: positions, events: events)
        guard !matcher.isEmpty else { result.status = .noKeys; return result }
        let cutoff = max(launchedAt, now.addingTimeInterval(-Self.window))
        if source == .opencode {
            return scanOpenCode(from: result, cutoff: cutoff, budget: Self.maxBytesPerPass)
        }
        var files: [File] = []
        var remaining = Self.maxEntries
        var partial = false
        var available = false

        func collect(_ path: String, _ pattern: ArraySlice<Substring>, cursorChild: Bool = false) {
            guard !Task.isCancelled, remaining > 0 else { return }
            if let next = pattern.first, next != "*", source != .codex {
                collect(path + "/" + next, pattern.dropFirst())
                return
            }
            let fd = open(path, Self.flags | O_DIRECTORY)
            guard fd >= 0 else { return }
            var volume = statfs()
            guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
                  let directory = fdopendir(fd) else {
                close(fd)
                return
            }
            available = true
            defer { closedir(directory) }
            func consider(_ name: String) {
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1 else { return }
                let file = File(path: path + "/" + name, info: info)
                if file.modified >= cutoff || source == .cursor { files.append(file) }
            }
            if pattern.isEmpty, let names = source.fixedNames {
                for name in names where remaining > 0 {
                    remaining -= 1
                    consider(name)
                }
                return
            }
            while !Task.isCancelled, remaining > 0, let entry = readdir(directory) {
                remaining -= 1
                let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                    pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                        String(validatingUTF8: $0)
                    }
                }
                guard let name, !name.hasPrefix(".") else { continue }
                if entry.pointee.d_type == DT_DIR {
                    if let next = pattern.first {
                        if source == .codex {
                            guard name.utf8.count == next.count,
                                  name.utf8.allSatisfy({ (48...57).contains($0) }) else { continue }
                        }
                        collect(path + "/" + name, pattern.dropFirst())
                    } else if source == .cursor, !cursorChild {
                        // Cursor writes either <id>.jsonl or <id>/<id>.jsonl.
                        collect(path + "/" + name, [], cursorChild: true)
                    }
                    continue
                }
                guard pattern.isEmpty, source.accepts(name) else { continue }
                consider(name)
            }
        }

        for path in source.directories {
            let parts = path.split(separator: "/")
            let root = parts.prefix { $0 != "*" && $0 != "YYYY" }
            collect(home.appendingPathComponent(root.joined(separator: "/")).path, parts.dropFirst(root.count))
        }
        guard available else { result.status = .unavailable; return result }
        files.sort {
            $0.modified == $1.modified ? $0.info.st_ino > $1.info.st_ino : $0.modified > $1.modified
        }
        let recent = files.prefix(Self.maxFiles)
        var budget = Self.maxBytesPerPass
        for file in recent {
            guard !Task.isCancelled else { return result }
            let cursor = positions[file.identity]
            let size = file.info.st_size
            let snapshot = file.path.hasSuffix(".json") || source == .vscode
            let rewrite = snapshot || source == .antigravity
            if source == .cursor, file.modified < cutoff {
                // Capture EOF, without reading an old chat. Touching it later
                // does not turn its existing undated lines into new messages.
                result.positions[file.identity] = CaseHistoryCursor(size: size, offset: size, epoch: launchedAt)
                continue
            }
            if cursor?.size == size, !rewrite || cursor?.modified == file.modification {
                if source == .cursor { result.positions[file.identity]?.epoch = launchedAt }
                continue
            }
            if snapshot, size > Self.catchUp { partial = true; continue }
            let previous = cursor.flatMap {
                !rewrite && $0.size >= 0 && $0.size < size && (0...$0.size).contains($0.offset) ? $0.offset : nil
            } ?? 0
            let born = file.info.st_birthtimespec
            let created = Date(timeIntervalSince1970: Double(born.tv_sec) + Double(born.tv_nsec) / 1e9)
            let undated = source == .cursor && (cursor == nil ? created >= launchedAt :
                (cursor?.epoch == launchedAt && size > (cursor?.size ?? 0)))
            let start = max(previous, file.info.st_size - Int64(Self.catchUp + 1))
            let count = Int(file.info.st_size - start)
            if count > budget { partial = true; continue }
            budget -= count
            guard var next = read(file, from: start, previous: previous, undated: undated, result: &result) else {
                partial = true
                continue
            }
            if rewrite { next.modified = file.modification }
            if source == .cursor { next.epoch = launchedAt }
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

    private func read(_ file: File, from start: Int64, previous: Int64, undated: Bool, result: inout Result) -> CaseHistoryCursor? {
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
        var editor = CaseEditorHistory()
        if file.path.hasSuffix(".json") {
            guard let object = try? JSONSerialization.jsonObject(with: bytes) else { return nil }
            let document = object as? [String: Any]
            let rows: [[String: Any]]?
            switch source {
            case .vscode: rows = document?["requests"] as? [[String: Any]]
            case .gemini: rows = document?["messages"] as? [[String: Any]]
            case .cline, .roo: rows = object as? [[String: Any]]
            default: return nil
            }
            guard let rows else { return nil }
            for record in rows {
                guard !Task.isCancelled else { return nil }
                inspect(record, file: identity, result: &result)
            }
            return CaseHistoryCursor(size: size, offset: size)
        }
        var begin = 0
        var next = previous
        var clipped = start > previous
        while !Task.isCancelled, let end = bytes[begin...].firstIndex(of: 10) {
            if !clipped, end > begin {
                autoreleasepool {
                    guard let record = try? JSONSerialization.jsonObject(with: bytes[begin..<end]) as? [String: Any] else { return }
                    if source == .vscode {
                        editor.visit(record) { request in inspect(request, file: identity, result: &result) }
                    } else {
                        let fallback = undated && record["timestamp"] == nil ? file.modified : nil
                        inspect(record, file: identity, fallback: fallback, result: &result)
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

    func inspect(_ record: [String: Any], file: String, fallback: Date? = nil, result: inout Result) {
        guard let time = fallback ?? CaseHistoryEvents.time(of: record, source: source),
              time >= launchedAt else { return }
        matcher.inspectFields(record, from: source) { key, text, field in
            if result.events.insert(record, at: time, source: source, file: file, key: key, text: text) {
                guard result.matches.insert(key).inserted else { return }
                #if WHYTAP_OWNER_CASE_JOURNAL
                // The first accepted record for this key, in reader order.
                let clock: OwnerCaseOrigin.Clock = fallback == nil ? .record : (source == .cursor ? .fileModified : .database)
                result.origins[key] = OwnerCaseOrigin(at: time, clock: clock, field: field)
                #endif
            }
        }
    }
}
