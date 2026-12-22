import Darwin
import Foundation
import XCTest
@testable import WhytapCaseKit

final class CaseJobBrokerTrustTests: XCTestCase {
    private typealias Trust = CaseJobBrokerTrust
    private let helper = "/Applications/Fixture.app/Contents/Helpers/whytap"
    private let broker = "/Applications/Fixture.app/Contents/MacOS/Sidekey"

    private func signed(_ path: String, _ signer: Trust.Signer = .adHoc, _ hash: UInt8 = 1) -> Trust.Identity {
        Trust.Identity(executable: URL(fileURLWithPath: path), identifier: "fixture",
                       hash: Data([hash]), signer: signer)
    }

    func testPermitOnlyExactLayoutAndSameSigner() {
        let cert = Trust.Signer.certificate(Data([20]))
        XCTAssertTrue(Trust.permits(own: signed(helper), peer: signed(broker)))
        XCTAssertTrue(Trust.permits(own: signed(helper, cert), peer: signed(broker, cert)))
        XCTAssertFalse(Trust.permits(own: signed(helper, cert), peer: signed(broker, .certificate(Data([21])))))
        XCTAssertFalse(Trust.permits(own: signed(helper, cert), peer: signed(broker)))
        XCTAssertFalse(Trust.permits(own: signed(helper), peer: signed(broker, cert)))
        XCTAssertFalse(Trust.permits(own: signed(helper), peer: signed(broker + "-other")))
        XCTAssertFalse(Trust.permits(own: signed(helper), peer: signed("/Applications/Other.app/Contents/MacOS/Sidekey")))
        XCTAssertFalse(Trust.permits(own: signed(helper + "-copy"), peer: signed(broker)))
        XCTAssertNil(Trust.brokerExecutable(for: URL(fileURLWithPath: "/private/tmp/Contents/Helpers/whytap")))
    }

    func testRejectRedirectedExecutableEvenWithMatchingSignature() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let contents = root.appendingPathComponent("Fixture.app/Contents")
        let path = contents.appendingPathComponent("MacOS/Sidekey")
        let files = FileManager.default
        try files.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let other = root.appendingPathComponent("elsewhere")
        try Data().write(to: other)
        try files.createSymbolicLink(at: path, withDestinationURL: other)
        XCTAssertFalse(Trust.isCanonical(path))
    }

    func testJobRejectsUnexpectedSocketPeerBeforeWritingAnyBytes() throws {
        XCTAssertFalse(Trust.accepts(socket: -1))
        let path = "/private/tmp/whytap-broker-\(UUID().uuidString)"
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8) + [0]) }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw POSIXError(.ENOTSOCK) }
        defer { close(listener) }
        let bound = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { throw POSIXError(.EADDRINUSE) }
        defer { unlink(path) }
        XCTAssertEqual(listen(listener, 2), 0)
        XCTAssertEqual(fcntl(listener, F_SETFL, O_NONBLOCK), 0)
        let client = UnixSocketBrokerClient(socketURL: URL(fileURLWithPath: path), timeout: 1)
        let spec = CaseJobSpec(label: "example", project: "fixture", keys: ["TEST"], script: "/tmp/example.sh")
        let requests: [CaseBrokerRequest] = [.job(.allow(spec)), .job(.list), .job(.revoke(label: "example")),
                                             .job(.run(label: "example")), .listProjects]
        for request in requests {
            // The unrelated test endpoint never sends a reply. A normal call
            // times out, while all job operations must fail before the first write.
            XCTAssertThrowsError(try client.send(request)) {
                XCTAssertEqual($0 as? CaseBrokerClientError, .protocolFailure)
            }
            let peer = accept(listener, nil, nil)
            guard peer >= 0 else { return XCTFail("No connection") }
            defer { close(peer) }
            var buffer = [UInt8](repeating: 0, count: 1024)
            let count = read(peer, &buffer, buffer.count)
            if request == .listProjects {
                XCTAssertGreaterThan(count, 0)
            } else {
                XCTAssertEqual(count, 0)
            }
        }
    }
}
