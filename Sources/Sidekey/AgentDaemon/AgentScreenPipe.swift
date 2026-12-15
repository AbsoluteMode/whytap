import Darwin
import Foundation

/// Codex accepts an image path but stdin is already carrying the prompt. A
/// private FIFO lets it read the JPEG once, without a screenshot file.
// WHY: .project-docs/decisions/2026-12-15-interactive-harness.md
struct AgentScreenPipe: Sendable {
    let path: String
    let writer: Task<Void, Never>

    init(_ jpeg: Data) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("screen.jpg").path
        guard mkfifo(file, 0o600) == 0 else {
            rmdir(folder.path)
            throw CocoaError(.fileWriteUnknown)
        }
        path = file
        writer = Task.detached {
            defer { unlink(file); rmdir(folder.path) }
            let deadline = ContinuousClock.now + .seconds(30)
            var fd: Int32 = -1
            defer { if fd >= 0 { close(fd) } }
            var offset = 0
            while !Task.isCancelled, ContinuousClock.now < deadline {
                if fd < 0 {
                    fd = open(file, O_WRONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
                    if fd < 0 {
                        guard errno == ENXIO || errno == EINTR else { return }
                        try? await Task.sleep(for: .milliseconds(5))
                        continue
                    }
                    var info = stat()
                    guard fstat(fd, &info) == 0, info.st_uid == getuid(),
                          (info.st_mode & S_IFMT) == S_IFIFO, fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else { return }
                }
                let count = jpeg.withUnsafeBytes { bytes in
                    Darwin.write(fd, bytes.baseAddress?.advanced(by: offset), bytes.count - offset)
                }
                if count > 0 {
                    offset += count
                    if offset == jpeg.count { return }
                } else {
                    guard count < 0, errno == EAGAIN || errno == EINTR else { return }
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
        }
    }
}
