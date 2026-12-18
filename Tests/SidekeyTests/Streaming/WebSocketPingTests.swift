import XCTest
import os.lock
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

    func testAlreadyCancelledTaskDoesNotStartPing() async {
        let ping = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await URLSessionWebSocketTransport.awaitPong { reply in
                XCTFail("Already cancelled before sending")
                reply(nil)
            }
        }
        do {
            try await ping.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testCloseReleasesSessionWithoutPongAndIgnoresLateCallbacks() async throws {
        let transport = SilentPingTransport()
        var session: OpenAIRealtimeSession? = OpenAIRealtimeSession(
            transport: transport, dialect: .openAI, pingInterval: .milliseconds(1))
        let released = { [weak session] in session == nil }
        try await session?.start(config: [:])
        await fulfillment(of: [transport.sent], timeout: 2)
        let reply = try XCTUnwrap(transport.reply.withLock { $0 })
        await session?.close()
        session = nil

        let deadline = ContinuousClock.now + .seconds(2)
        while !released() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(released(), "A pending ping kept the closed session alive")
        reply(nil)
        reply(POSIXError(.ECONNABORTED))
    }

    func testConnectionAbortWinsOverSubsequentCancellation() async {
        let ping = Task {
            try await URLSessionWebSocketTransport.awaitPong { reply in
                reply(POSIXError(.ECONNABORTED))
                withUnsafeCurrentTask { $0?.cancel() }
                reply(nil)
            }
        }
        do {
            try await ping.value
            XCTFail("Expected the first error")
        } catch {
            XCTAssertEqual((error as? POSIXError)?.code, .ECONNABORTED)
        }
    }

    func testCancellationRacingPongsCompletesOnce() async throws {
        let transport = SilentPingTransport()
        let ping = Task { try await transport.sendPing() }
        await fulfillment(of: [transport.sent], timeout: 2)
        let reply = try XCTUnwrap(transport.reply.withLock { $0 })
        DispatchQueue.concurrentPerform(iterations: 16) { index in
            if index.isMultiple(of: 2) { ping.cancel() } else { reply(nil) }
        }
        if case .failure(let error) = await ping.result {
            XCTAssertTrue(error is CancellationError)
        }
    }
}

/// Keep the pong callback even after the receive loop exits on close.
private final class SilentPingTransport: StreamingTransporting {
    typealias Reply = @Sendable (Error?) -> Void
    let sent = XCTestExpectation(description: "Ping sent")
    let reply = OSAllocatedUnfairLock<Reply?>(initialState: nil)
    private let inbound = AsyncStream<StreamingFrame>.makeStream()

    func resume() {}
    func send(_ frame: StreamingFrame) async throws {}
    func cancel(reason: String?) { inbound.continuation.finish() }
    func receive() async -> Result<StreamingFrame, Error> {
        for await frame in inbound.stream { return .success(frame) }
        return .failure(CancellationError())
    }

    func sendPing() async throws {
        try await URLSessionWebSocketTransport.awaitPong { callback in
            reply.withLock { $0 = callback }
            sent.fulfill()
        }
    }
}
