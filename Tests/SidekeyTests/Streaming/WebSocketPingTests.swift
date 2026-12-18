import XCTest
@testable import Sidekey

final class WebSocketPingTests: XCTestCase {
    func testPongWinsOverLateConnectionAbort() async throws {
        try await URLSessionWebSocketTransport.awaitPong { reply in
            reply(nil)
            reply(POSIXError(.ECONNABORTED))
        }
    }

    func testConnectionAbortWinsOverLatePong() async {
        do {
            try await URLSessionWebSocketTransport.awaitPong { reply in
                reply(POSIXError(.ECONNABORTED))
                reply(nil)
            }
            XCTFail("The first callback failed")
        } catch {
            XCTAssertEqual((error as? POSIXError)?.code, .ECONNABORTED)
        }
    }

    func testConcurrentRepliesCompleteEachPingOnce() async throws {
        for _ in 0..<10 {
            try await URLSessionWebSocketTransport.awaitPong { reply in
                DispatchQueue.concurrentPerform(iterations: 16) { _ in reply(nil) }
            }
        }
    }
}
