import Darwin
import Foundation

/// A job runs the broker's exact bytes, never a path reopened by the caller.
/// stdin is reserved for the script. Commands needing input must redirect it.
enum CaseJobRunner {
    private static let path = "/usr/bin:/bin:/usr/sbin:/sbin"

    static func run(script: Data, environment: [String: String], stdout: FileHandle, stderr: FileHandle,
                    cancelled: () -> Bool = { Task.isCancelled }) throws -> Int32 {
        guard CaseJobSpec.validScript(script), (1...CaseJobSpec.maxKeys).contains(environment.count),
              environment.allSatisfy({ CaseJobSpec.validKey($0.key) && !$0.value.utf8.contains(0) })
        else { throw POSIXError(.EINVAL) }

        let home = try userHome()
        var variables = environment
        variables["PATH"] = path
        variables["HOME"] = home
        let input = Pipe(), output = Pipe(), error = Pipe()
        let writer = input.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0,
              fcntl(writer.fileDescriptor, F_SETFL, O_NONBLOCK) == 0
        else { throw POSIXError(.EIO) }

        let signals = JobSignals()
        defer { signals.restore() }
        if cancelled() { return 128 + SIGTERM }
        let child = try spawn(home: home, variables: variables, input: input, output: output, error: error)
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        try? error.fileHandleForWriting.close()
        let masker = CaseOutputMasker(secrets: Array(environment.values), maskShortLiterals: true)
        let sinks = [stdout, stderr]
        let masks = [masker, masker.makeFresh()]
        var descriptors = [
            pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0),
            pollfd(fd: error.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0),
            pollfd(fd: writer.fileDescriptor, events: Int16(POLLOUT), revents: 0)
        ]
        var offset = 0
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var status: Int32 = 0
        var reaped = false
        defer {
            if !reaped {
                // A failed transfer must not leave the authorized process running.
                kill(-child, SIGKILL)
                while waitpid(child, &status, 0) < 0 && errno == EINTR {}
            }
        }

        func interruption() -> Int32? {
            guard let signal = signals.received ?? (cancelled() ? SIGTERM : nil) else { return nil }
            if !reaped {
                kill(-child, signal)
                // Keep the leader until group cleanup so its PID cannot be reused.
                usleep(250_000)
            }
            return 128 + signal
        }

        // A stopped reader of the CLI's own stdout must not prevent cancellation.
        // Never set O_NONBLOCK on a descriptor shared with the caller.
        func forward(_ data: Data, to sink: FileHandle) throws -> Int32? {
            guard !data.isEmpty, sink.fileDescriptor >= 0 else { return nil }
            var target = pollfd(fd: sink.fileDescriptor, events: Int16(POLLOUT), revents: 0)
            return try data.withUnsafeBytes { bytes in
                var position = 0
                while position < bytes.count {
                    if let code = interruption() { return code }
                    let ready = poll(&target, 1, 50)
                    if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                    guard ready > 0, target.revents & Int16(POLLOUT) != 0 else { throw POSIXError(.EPIPE) }
                    let size = min(bytes.count - position, Int(PIPE_BUF))
                    let n = Darwin.write(target.fd, bytes.baseAddress!.advanced(by: position), size)
                    if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                    guard n > 0 else { throw POSIXError(.EIO) }
                    position += n
                }
                return nil
            }
        }

        // Multiplex all three pipes. An early exec can stop consuming the script
        // while producing more than a pipeful of output on either descriptor.
        while true {
            if let code = interruption() { return code }
            if !reaped {
                let result = waitpid(child, &status, WNOHANG)
                if result < 0 {
                    if errno == EINTR { continue }
                    reaped = errno == ECHILD
                    throw POSIXError(.ECHILD)
                }
                reaped = result == child
            }
            if (reaped || offset == script.count), descriptors[2].fd >= 0 {
                try? writer.close()
                descriptors[2].fd = -1
            }
            // After the shell exits drain queued bytes, without waiting forever
            // for a detached descendant that kept a pipe open.
            let ready = poll(&descriptors, 3, reaped ? 0 : 50)
            if ready < 0 {
                if errno == EINTR { continue }
                throw POSIXError(.EIO)
            }
            if reaped && ready == 0 { break }
            for index in 0..<2 where descriptors[index].revents != 0 {
                let n = Darwin.read(descriptors[index].fd, &buffer, buffer.count)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n >= 0 else { throw POSIXError(.EIO) }
                if n == 0 { descriptors[index].fd = -1; continue }
                let safe = masks[index].feed(Data(buffer.prefix(n)))
                if let code = try forward(safe, to: sinks[index]) { return code }
            }
            if descriptors[2].revents != 0 {
                let n = script.withUnsafeBytes { bytes in
                    Darwin.write(writer.fileDescriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                }
                if n > 0 { offset += n }
                else if n < 0 && errno == EPIPE { offset = script.count }
                else if n == 0 || (errno != EAGAIN && errno != EINTR) { throw POSIXError(.EIO) }
            }
        }
        for index in 0..<2 {
            let tail = masks[index].finish()
            if let code = try forward(tail, to: sinks[index]) { return code }
        }
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    /// The caller can set HOME and CFFIXED_USER_HOME. Use the account record.
    private static func userHome() throws -> String {
        var record = passwd()
        var buffer = [CChar](repeating: 0, count: 16_384)
        var result: UnsafeMutablePointer<passwd>?
        return try buffer.withUnsafeMutableBufferPointer { bytes in
            guard getpwuid_r(getuid(), &record, bytes.baseAddress!, bytes.count, &result) == 0,
                  result != nil, let directory = record.pw_dir,
                  let home = String(validatingUTF8: directory), home.hasPrefix("/")
            else { throw POSIXError(.ENOENT) }
            return home
        }
    }

    private static func spawn(home: String, variables: [String: String], input: Pipe,
                              output: Pipe, error: Pipe) throws -> pid_t {
        func check(_ code: Int32) throws {
            if code != 0 { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try check(posix_spawn_file_actions_adddup2(&actions, input.fileHandleForReading.fileDescriptor, STDIN_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, output.fileHandleForWriting.fileDescriptor, STDOUT_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, error.fileHandleForWriting.fileDescriptor, STDERR_FILENO))
        if #available(macOS 26, *) {
            try check(posix_spawn_file_actions_addchdir(&actions, home))
        } else {
            try check(posix_spawn_file_actions_addchdir_np(&actions, home))
        }
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        try check(posix_spawnattr_setflags(&attributes, Int16(flags)))
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        var defaults = sigset_t(), mask = sigset_t()
        for signal in [SIGINT, SIGTERM, SIGHUP, SIGPIPE, SIGCHLD] { sigaddset(&defaults, signal) }
        try check(posix_spawnattr_setsigdefault(&attributes, &defaults))
        try check(posix_spawnattr_setsigmask(&attributes, &mask))

        var argv = [strdup("/bin/sh"), strdup("-s"), nil]
        var envp = variables.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        guard !argv.dropLast().contains(nil), !envp.dropLast().contains(nil) else { throw POSIXError(.ENOMEM) }
        var child: pid_t = 0
        try check(posix_spawn(&child, "/bin/sh", &actions, &attributes, &argv, &envp))
        return child
    }
}

/// Signal dispositions are process-wide. Only the single-purpose CLI process
/// installs these, never another program embedding the kit.
private final class JobSignals {
    private let lock = NSLock()
    private var caught: Int32?
    private var cleanup: [() -> Void] = []
    var received: Int32? { lock.withLock { caught } }

    init() {
        guard CommandLine.arguments.dropFirst().prefix(3).elementsEqual(["case", "job", "run"]) else { return }
        for number in [SIGTERM, SIGINT, SIGHUP, SIGPIPE] {
            let previous = Darwin.signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.caught = number }
            }
            source.resume()
            cleanup.append {
                source.cancel()
                Darwin.signal(number, previous)
            }
        }
    }

    func restore() { cleanup.forEach { $0() } }
}
