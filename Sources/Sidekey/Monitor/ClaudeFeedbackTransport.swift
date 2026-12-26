import Darwin
import Foundation
import Security

/// One explicit send to a running Claude Code inbox. The protocol has no read receipt.
// WHY: docs/decisions/2026-12-26-file-feedback.md
struct ClaudeFeedbackTransport: Sendable {
    private let home: URL
    private let temporaryDirectory: URL
    private let isClaude: @Sendable (audit_token_t) -> Bool
    private let timeout: DispatchTimeInterval

    init() {
        self.init(home: FileManager.default.homeDirectoryForCurrentUser,
                  temporaryDirectory: URL(fileURLWithPath: "/tmp", isDirectory: true))
    }

    init(home: URL, temporaryDirectory: URL, timeout: DispatchTimeInterval = .seconds(5),
         isClaude: @escaping @Sendable (audit_token_t) -> Bool = { signedByClaudeCode($0) }) {
        self.home = home
        self.temporaryDirectory = temporaryDirectory
        self.timeout = timeout
        self.isClaude = isClaude
    }

    @concurrent
    func deliver(sessionID: UUID, batchID: UUID, text: String) async -> FeedbackReceipt {
        // The caller already includes the batch ID in text. Leave the inbox envelope unchanged.
        guard !Task.isCancelled, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let inbox = resolve(sessionID),
              var line = try? JSONSerialization.data(withJSONObject: [
                "type": "user", "session_id": inbox.sessionID,
                "message": ["role": "user", "content": text]
              ]) else { return .unavailable }
        line.append(0x0A)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .unavailable }
        defer { close(fd) }
        let deadline = DispatchTime.now() + timeout
        var one: Int32 = 1
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one))) == 0,
              connect(fd, to: inbox.path, deadline: deadline),
              let peer = CaseSystemProcessInspector().peer(of: fd),
              peer.pid == inbox.pid, peer.auditToken.val.1 == getuid(), // euid
              isClaude(peer.auditToken),
              resolve(sessionID) == inbox,
              !Task.isCancelled else { return .unavailable }

        // Complete partial writes on this connection only. Never reconnect after a possible write.
        return line.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                guard DispatchTime.now() < deadline, !Task.isCancelled else {
                    return offset == 0 ? .unavailable : .uncertain
                }
                let n = send(fd, bytes.baseAddress! + offset, bytes.count - offset, 0)
                if n > 0 { offset += n }
                else if n < 0, errno == EWOULDBLOCK, writable(fd, deadline: deadline) { continue }
                else { return .uncertain }
            }
            return .accepted
        }
    }

    private struct Session: Decodable {
        let pid: pid_t
        let sessionId: String
        let messagingSocketPath: String?
    }

    private struct Inbox: Equatable {
        let pid: pid_t
        let sessionID: String
        let path: String
    }

    /// Registry metadata only. A path in JSON can narrow the standard locations, never add one.
    private func resolve(_ id: UUID) -> Inbox? {
        let claude = home.appendingPathComponent(".claude", isDirectory: true)
        let sessions = claude.appendingPathComponent("sessions", isDirectory: true)
        guard getuid() == geteuid(), owned(claude, type: S_IFDIR), owned(sessions, type: S_IFDIR),
              let names = try? FileManager.default.contentsOfDirectory(atPath: sessions.path)
        else { return nil }

        let directories = ["cc-socks", "cc-socks-\(getuid())"]
            .map { temporaryDirectory.appendingPathComponent($0, isDirectory: true) }
            .filter { owned($0, type: S_IFDIR) }
        var match: Inbox?
        for name in names {
            guard name.hasSuffix(".json"), let pid = pid_t(name.dropLast(5)), pid > 1,
                  name == "\(pid).json",
                  let session = metadata(sessions.appendingPathComponent(name)),
                  session.pid == pid, session.sessionId.lowercased() == id.uuidString.lowercased(),
                  kill(pid, 0) == 0 else { continue }
            for directory in directories {
                let socket = directory.appendingPathComponent("\(pid).sock")
                if let path = session.messagingSocketPath,
                   path != socket.path && path != "/private" + socket.path { continue }
                guard owned(socket, type: S_IFSOCK) else { continue }
                guard match == nil else { return nil } // Ambiguous live destination.
                match = Inbox(pid: pid, sessionID: session.sessionId, path: socket.path)
            }
        }
        return match
    }

    private func owned(_ url: URL, type: mode_t) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_uid == getuid()
            && info.st_mode & S_IFMT == type && info.st_mode & 0o022 == 0
    }

    private func metadata(_ url: URL) -> Session? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o022 == 0, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= 1_048_576,
              let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                .read(upToCount: Int(info.st_size)), data.count == info.st_size else { return nil }
        return try? JSONDecoder().decode(Session.self, from: data)
    }

    /// The audit token binds the Developer ID check to this peer even if its PID is reused.
    private static func signedByClaudeCode(_ token: audit_token_t) -> Bool {
        guard case let .developerID(team, identifier) = CaseKnownClient.claudeCode.identity else { return false }
        let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(identifier)\""
        let attributes = [kSecGuestAttributeAudit: withUnsafeBytes(of: token) { Data($0) }] as CFDictionary
        var code: SecCode?
        var rule: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule
        else { return false }
        return SecCodeCheckValidity(code, [], rule) == errSecSuccess
    }

    private func connect(_ fd: Int32, to path: String, deadline: DispatchTime) -> Bool {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8) }
        let status = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if status == 0 { return true }
        guard errno == EINPROGRESS, writable(fd, deadline: deadline) else { return false }
        var error: Int32 = 0
        var length = socklen_t(MemoryLayout.size(ofValue: error))
        return getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 && error == 0
    }

    private func writable(_ fd: Int32, deadline: DispatchTime) -> Bool {
        let now = DispatchTime.now()
        guard now < deadline else { return false }
        let milliseconds = (deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        return poll(&descriptor, 1, Int32(clamping: milliseconds)) == 1
            && descriptor.revents == Int16(POLLOUT)
    }
}
