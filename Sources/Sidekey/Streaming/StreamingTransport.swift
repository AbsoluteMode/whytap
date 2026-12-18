import Foundation
import os.lock

/// Inbound / outbound WebSocket frame in the shape the BYOK adapters need.
/// Mirrors `URLSessionWebSocketTask.Message` without coupling tests to
/// Foundation's task type.
enum StreamingFrame {
    case text(String)
    case data(Data)
}

/// Abstract transport over a single WebSocket connection to a transcription
/// provider. The production implementation wraps `URLSessionWebSocketTask`;
/// tests inject a stub.
///
/// Concurrency: `send` / `receive` are async; the transport is expected
/// to serialize one outstanding receive at a time.
protocol StreamingTransporting: AnyObject, Sendable {
    var responseRequestID: String? { get }
    /// The handshake's HTTP status: a refused upgrade (401, 429) has no frame.
    var responseStatusCode: Int? { get }
    func resume()
    func cancel(reason: String?)
    func send(_ frame: StreamingFrame) async throws
    func receive() async -> Result<StreamingFrame, Error>
    /// A WebSocket ping; returns when the pong arrives, throws when the
    /// connection is gone.
    func sendPing() async throws
}

extension StreamingTransporting {
    var responseRequestID: String? { nil }
    var responseStatusCode: Int? { nil }
    /// Transports without a ping (test stubs) answer at once.
    func sendPing() async throws {}
}

/// Concrete `StreamingTransporting` backed by `URLSessionWebSocketTask`.

final class URLSessionWebSocketTransport: StreamingTransporting, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    var responseRequestID: String? {
        guard let response = task.response as? HTTPURLResponse else { return nil }
        return response.value(forHTTPHeaderField: "request-id")
            ?? response.value(forHTTPHeaderField: "xi-request-id")
            ?? response.value(forHTTPHeaderField: "x-request-id")
    }

    var responseStatusCode: Int? { (task.response as? HTTPURLResponse)?.statusCode }

    func resume() {
        task.resume()
    }

    func cancel(reason: String?) {
        task.cancel(with: .normalClosure, reason: reason?.data(using: .utf8))
    }

    func send(_ frame: StreamingFrame) async throws {
        switch frame {
        case .text(let s):
            try await task.send(.string(s))
        case .data(let d):
            try await task.send(.data(d))
        }
    }

    func sendPing() async throws {
        try await Self.awaitPong(task.sendPing)
    }

    static func awaitPong(_ send: (@escaping @Sendable (Error?) -> Void) -> Void) async throws {
        // A socket abort can call the pong handler twice or leave it silent.
        // Cancellation and all callbacks compete for the same continuation.
        let pending = OSAllocatedUnfairLock<CheckedContinuation<Void, Error>?>(initialState: nil)
        let finish: @Sendable (Error?) -> Void = { error in
            guard let continuation = pending.withLock({ $0.take() }) else { return }
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending.withLock { $0 = continuation }
                // Cancellation may have run before the continuation was stored.
                if Task.isCancelled { finish(CancellationError()) } else { send(finish) }
            }
        } onCancel: {
            finish(CancellationError())
        }
    }

    func receive() async -> Result<StreamingFrame, Error> {
        do {
            let msg = try await task.receive()
            switch msg {
            case .string(let s): return .success(.text(s))
            case .data(let d): return .success(.data(d))
            @unknown default:
                return .failure(StreamingSessionError.unsupported)
            }
        } catch {
            return .failure(error)
        }
    }
}
