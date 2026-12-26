import Darwin
import Foundation
import XCTest
@testable import Sidekey

final class ClaudeFeedbackTransportTests: XCTestCase {
    func testOneUserEnvelopePreservesUnicodeNewlinesAndBatchWithoutReadingAReply() async throws {
        let inbox = try Fixture()
        let batch = UUID()
        let text = "Whytap \(batch)\nПоправь «подпись»\n{\"role\":\"assistant\"} ✓"
        let receipt = await inbox.transport().deliver(sessionID: inbox.session, batchID: batch, text: text)
        XCTAssertEqual(receipt, .accepted)

        let bytes = try inbox.received()
        XCTAssertEqual(bytes.last, 0x0A)
        XCTAssertEqual(bytes.filter { $0 == 0x0A }.count, 1)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? NSDictionary)
        XCTAssertEqual(json, [
            "type": "user", "session_id": inbox.session.uuidString.lowercased(),
            "message": ["role": "user", "content": text]
        ] as NSDictionary)
        XCTAssertFalse(inbox.hasConnection)
    }

    func testUIDSpecificDirectoryWhenRegistryHasNoSocketField() async throws {
        let inbox = try Fixture(uidSpecific: true)
        try inbox.register(socketPath: nil)
        let receipt = await inbox.deliver()
        XCTAssertEqual(receipt, .accepted)
        XCTAssertFalse(try inbox.received().isEmpty)
    }

    func testRejectsUnknownSessionPIDMismatchAndNonstandardSocketBeforeConnecting() async throws {
        let inbox = try Fixture()
        let wrongID = await inbox.transport().deliver(sessionID: UUID(), batchID: UUID(), text: "Review")
        XCTAssertEqual(wrongID, .unavailable)
        try inbox.register(pid: -1)
        let wrongPID = await inbox.deliver()
        XCTAssertEqual(wrongPID, .unavailable)
        try inbox.register(socketPath: inbox.root.appendingPathComponent("other.sock").path)
        let wrongPath = await inbox.deliver()
        XCTAssertEqual(wrongPath, .unavailable)
        XCTAssertFalse(inbox.hasConnection)
    }

    func testRejectsWritableDirectoryAndSymlinkedRegistryOrSocket() async throws {
        let inbox = try Fixture()
        let dir = inbox.socketURL.deletingLastPathComponent()
        XCTAssertEqual(chmod(dir.path, 0o777), 0)
        let writable = await inbox.deliver()
        XCTAssertEqual(writable, .unavailable)
        XCTAssertEqual(chmod(dir.path, 0o700), 0)
        for url in [inbox.registry, inbox.socketURL] {
            let target = inbox.root.appendingPathComponent("redirect")
            try FileManager.default.moveItem(at: url, to: target)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
            let redirected = await inbox.deliver()
            XCTAssertEqual(redirected, .unavailable)
            try FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: target, to: url)
        }
        XCTAssertFalse(inbox.hasConnection)
    }

    func testWrongIdentityOrRetargetedSessionGetsNoBytes() async throws {
        let inbox = try Fixture()
        // The listener belongs to our own UID and PID, but lacks Claude Code's signature.
        let strict = ClaudeFeedbackTransport(home: inbox.root, temporaryDirectory: inbox.root)
        let untrusted = await strict.deliver(sessionID: inbox.session, batchID: UUID(), text: "Review")
        XCTAssertEqual(untrusted, .unavailable)
        XCTAssertTrue(try inbox.received().isEmpty)
        let registry = inbox.registry
        let raced = await inbox.deliver(isClaude: { _ in
            try? FileManager.default.removeItem(at: registry)
            return true
        })
        XCTAssertEqual(raced, .unavailable)
        XCTAssertTrue(try inbox.received().isEmpty)
    }

    func testStalledReceiverAfterPartialWriteIsUncertainAndNeverRetried() async throws {
        let inbox = try Fixture()
        let text = String(repeating: "x", count: 2_000_000)
        let receipt = await inbox.transport(timeout: .milliseconds(250))
            .deliver(sessionID: inbox.session, batchID: UUID(), text: text)
        XCTAssertEqual(receipt, .uncertain)
        let sent = try inbox.received()
        XCTAssertFalse(sent.isEmpty)
        XCTAssertFalse(sent.contains(0x0A))
        XCTAssertFalse(inbox.hasConnection)
    }

    // A short private path fits sockaddr_un. Neither the home directory nor the socket
    // directory ever points at the live registry, even for negative test cases.
    private final class Fixture {
        let root = URL(fileURLWithPath: "/private/tmp/whytap-\(UUID().uuidString)", isDirectory: true)
        let session = UUID()
        let registry: URL
        let socketURL: URL
        private let listener: Int32

        init(uidSpecific: Bool = false) throws {
            let name = uidSpecific ? "cc-socks-\(getuid())" : "cc-socks"
            registry = root.appendingPathComponent(".claude/sessions/\(getpid()).json")
            socketURL = root.appendingPathComponent("\(name)/\(getpid()).sock")
            listener = socket(AF_UNIX, SOCK_STREAM, 0)
            guard listener >= 0 else { throw POSIXError(.EIO) }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            for item in [registry, socketURL] {
                try FileManager.default.createDirectory(at: item.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }
            try register(socketPath: socketURL.path)
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let path = socketURL.path
            guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
            withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8) }
            let status = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard status == 0, chmod(path, 0o600) == 0, listen(listener, 4) == 0,
                  fcntl(listener, F_SETFL, O_NONBLOCK) == 0 else { throw POSIXError(.EIO) }
        }

        deinit {
            close(listener)
            try? FileManager.default.removeItem(at: root)
        }

        func register(pid: pid_t = getpid(), socketPath: String? = nil) throws {
            var record: [String: Any] = ["pid": pid, "sessionId": session.uuidString.lowercased()]
            record["messagingSocketPath"] = socketPath
            try JSONSerialization.data(withJSONObject: record).write(to: registry, options: .atomic)
            XCTAssertEqual(chmod(registry.path, 0o644), 0)
        }

        func transport(timeout: DispatchTimeInterval = .seconds(5),
                       isClaude: @escaping @Sendable (audit_token_t) -> Bool = { _ in true }) -> ClaudeFeedbackTransport {
            ClaudeFeedbackTransport(home: root, temporaryDirectory: root, timeout: timeout, isClaude: isClaude)
        }

        func deliver(isClaude: @escaping @Sendable (audit_token_t) -> Bool = { _ in true }) async -> FeedbackReceipt {
            await transport(isClaude: isClaude).deliver(sessionID: session, batchID: UUID(), text: "Review")
        }

        var hasConnection: Bool {
            var poller = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            return poll(&poller, 1, 0) > 0
        }

        func received() throws -> Data {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { throw POSIXError(.ENOTCONN) }
            defer { close(fd) }
            var bytes = [UInt8](repeating: 0, count: 4096)
            var result = Data()
            while true {
                let n = recv(fd, &bytes, bytes.count, MSG_DONTWAIT)
                guard n >= 0 else { throw POSIXError(.EIO) }
                if n == 0 { return result }
                result.append(contentsOf: bytes.prefix(n))
            }
        }
    }
}
