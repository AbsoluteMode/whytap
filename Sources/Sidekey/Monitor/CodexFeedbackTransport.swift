import Darwin
import Foundation

/// One explicit Send, addressed to the original thread. Never create a thread,
/// submit a second prompt, override permissions, or interrupt an existing turn.
// WHY: docs/decisions/2026-12-26-file-feedback.md
struct CodexFeedbackTransport: Sendable {
    typealias Object = [String: Any]
    typealias Call = (String, Object) throws -> Object

    func deliver(sessionID: UUID, batchID: UUID, text: String,
                 onProgress: @escaping @Sendable (FeedbackReceipt) -> Void = { _ in }) async -> FeedbackReceipt {
        guard !Task.isCancelled else { return .unavailable }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                guard let binary = CodexBinaryLocator().locate(),
                      let rpc = try? CodexFeedbackPipe(binary: binary) else {
                    continuation.resume(returning: .unavailable)
                    return
                }
                // Keep this connection alive independently of the document window
                // while the server is running the user's submission.
                let result = submit(sessionID: sessionID, batchID: batchID, text: text,
                                    call: rpc.call, wait: Thread.sleep(forTimeInterval:), onProgress: onProgress)
                rpc.close()
                continuation.resume(returning: result)
            }
        }
    }

    /// Synchronous on one worker, with a fake JSON-RPC endpoint in tests.
    func submit(sessionID: UUID, batchID: UUID, text: String, call: Call,
                wait: (TimeInterval) -> Void, onProgress: (FeedbackReceipt) -> Void = { _ in }) -> FeedbackReceipt {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .unavailable }
        let id = sessionID.uuidString.lowercased()
        let batch = batchID.uuidString.lowercased()
        let thread: Object = ["threadId": id]
        func targetIdle() throws -> Bool {
            // thread/read alone can resolve an archived rollout. Only a positive
            // match in the non-archived index can authorize this destination.
            let page = try call("thread/list", ["includedThreadIds": [id], "archived": false,
                                               "limit": 1, "useStateDbOnly": true])
            guard let rows = page["data"] as? [Object], rows.count == 1,
                  Self.matches(rows[0], id: id),
                  let row = try call("thread/read", ["threadId": id, "includeTurns": false])["thread"] as? Object,
                  Self.matches(row, id: id) else { throw Fault.invalid }
            return Self.idle(rows[0]) && Self.idle(row)
        }
        func latest(full: Bool = false) throws -> Object? {
            let result = try call("thread/turns/list", ["threadId": id, "sortDirection": "desc", "limit": 1,
                                                        "itemsView": full ? "full" : "notLoaded"])
            guard let turns = result["data"] as? [Object], turns.count <= 1,
                  (result["threadId"] as? String ?? id) == id else { throw Fault.invalid }
            if let turn = turns.first {
                guard turn["id"] as? String != nil, (turn["threadId"] as? String ?? id) == id,
                      turn["status"] as? String != nil else { throw Fault.invalid }
            }
            return turns.first
        }
        let owner = CodexWakeGate.shared.acquire(sessionID)
        defer { if owner { CodexWakeGate.shared.release(sessionID) } }
        var receipt: FeedbackReceipt = .unavailable
        do {
            let idle = try targetIdle()
            let before = try latest()
            let previousID = before?["id"] as? String
            let mayWake = owner && idle && Self.finished(before)

            // A lost acknowledgement can mean the submission was persisted.
            // Only an explicit protocol rejection is safe to present as unsent.
            receipt = .uncertain
            let result: Object
            do {
                result = try call("thread/queue/add", ["threadId": id, "clientUserMessageId": batch,
                                                       "input": [["type": "text", "text": text]]])
            } catch Fault.rejected { return .unavailable }
            guard let item = result["queuedSubmission"] as? Object,
                  let queuedID = item["id"] as? String, !queuedID.isEmpty,
                  (item["threadId"] as? String ?? id) == id,
                  (item["clientUserMessageId"] as? String ?? batch) == batch else { return .uncertain }
            receipt = .queued
            onProgress(receipt)
            guard mayWake else { return .queued }

            // Desktop may already own this thread. Let it consume the queue
            // first. Any new turn or a missing queue entry rules out a wake.
            func isQueueHead() throws -> Bool {
                let queue = try call("thread/queue/list", thread)
                guard let entries = queue["data"] as? [Object], let head = entries.first else { return false }
                return head["id"] as? String == queuedID && (head["clientUserMessageId"] as? String ?? batch) == batch
                    && (head["threadId"] as? String ?? id) == id
            }
            func stillIdle() throws -> Bool {
                guard try targetIdle() else { return false }
                let last = try latest()
                guard Self.finished(last), last?["id"] as? String == previousID else { return false }
                return try isQueueHead()
            }
            var resumed = false, taken = false, started = false
            var idlePolls = 0
            var acceptedID: String?
            // Desktop-owned turns can answer via the helper even after we
            // disconnect. Keep our own stdio connection while it runs a turn.
            var turnPolls = 0
            while true {
                let last = try latest()
                if let last, last["id"] as? String != previousID {
                    if let acceptedID, last["id"] as? String != acceptedID { return receipt }
                    guard turnPolls < (resumed ? 900 : 30) else { return receipt }
                    turnPolls += 1
                    if last["status"] as? String == "inProgress" && receipt == .accepted {
                        wait(2)
                        continue
                    }
                    guard let turn = try latest(full: true),
                          turn["id"] as? String == last["id"] as? String,
                          let linked = Self.linked(turn, batch: batch, text: text) else {
                        if resumed && !Self.finished(last) { wait(2); continue }
                        return receipt
                    }
                    if linked != .accepted || Self.finished(turn) { return linked }
                    acceptedID = turn["id"] as? String
                    if receipt == .queued { receipt = .accepted; onProgress(receipt) }
                    wait(2)
                    continue
                }
                guard Self.finished(last), last?["id"] as? String == previousID else { return receipt }
                if !taken, try !isQueueHead() { taken = true }
                if !taken, idlePolls == 5, !resumed {
                    guard try stillIdle() else { taken = true; continue }
                    let response = try call("thread/resume", ["threadId": id, "excludeTurns": true])
                    guard let loaded = response["thread"] as? Object, Self.matches(loaded, id: id) else { return receipt }
                    resumed = true
                    idlePolls = 0
                } else if resumed && !taken && !started && idlePolls >= 1 {
                    // A previously interrupted thread can keep its queue paused.
                    // Start only this submission, never a different queue head.
                    guard try stillIdle() else { taken = true; continue }
                    started = true
                    _ = try call("thread/queue/start", ["threadId": id, "queuedSubmissionId": queuedID])
                }
                if idlePolls >= (resumed ? 20 : 8) { return receipt }
                wait(3)
                idlePolls += 1
            }
        } catch {
            return receipt
        }
    }

    private static func matches(_ row: Object, id: String) -> Bool {
        row["id"] as? String == id && row["archived"] as? Bool != true && row["ephemeral"] as? Bool != true
            && !((row["path"] as? String)?.contains("/archived_sessions/") ?? false)
    }

    private static func idle(_ row: Object) -> Bool {
        let status = (row["status"] as? Object)?["type"] as? String
        return status == "notLoaded" || status == "idle"
    }

    private static func finished(_ turn: Object?) -> Bool {
        turn == nil || ["completed", "failed", "interrupted"].contains(turn?["status"] as? String ?? "")
    }

    /// A different turn, a second user input or a commentary item must never
    /// become the answer on this file. Older providers may omit clientId.
    static func linked(_ turn: Object, batch: String, text: String) -> FeedbackReceipt? {
        guard let items = turn["items"] as? [Object],
              let index = items.firstIndex(where: { $0["type"] as? String == "userMessage" }) else { return nil }
        let user = items[index]
        if let clientID = user["clientId"] as? String {
            guard clientID == batch else { return nil }
        } else {
            guard let content = user["content"] as? [Object], content.count == 1,
                  content[0]["type"] as? String == "text", text.contains(batch),
                  content[0]["text"] as? String == text else { return nil }
        }
        let following = items.dropFirst(index + 1)
        guard turn["status"] as? String == "completed",
              !following.contains(where: { $0["type"] as? String == "userMessage" }),
              let answer = following.last(where: { $0["type"] as? String == "agentMessage" }),
              answer["phase"] as? String == "final_answer", answer["delivery"] as? String != "async",
              answer["moderation"] == nil || answer["moderation"] is NSNull,
              let body = (answer["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !body.isEmpty else { return .accepted }
        return .replied(body)
    }

    enum Fault: Error { case rejected, invalid, disconnected, timedOut }
}

/// Whytap may show several documents from a single chat. Concurrent sends
/// can append to its queue, but only one Whytap client may load the thread.
private final class CodexWakeGate: @unchecked Sendable {
    static let shared = CodexWakeGate()
    private let lock = NSLock()
    private var active = Set<UUID>()
    func acquire(_ id: UUID) -> Bool { lock.withLock { active.insert(id).inserted } }
    func release(_ id: UUID) { lock.withLock { _ = active.remove(id) } }
}

/// Single outstanding JSONL call. Use the same binary and scrubbed environment
/// as the model catalog. Only protocol data enters stdin. Discard stderr.
private final class CodexFeedbackPipe {
    typealias Object = CodexFeedbackTransport.Object
    typealias Fault = CodexFeedbackTransport.Fault
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private var buffer = Data()
    private var nextID = 0

    init(binary: URL) throws {
        process.executableURL = binary
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.environment = CodexProvider.childEnvironment(for: binary)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let fd = input.fileHandleForWriting.fileDescriptor
        guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0,
              fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else { throw Fault.disconnected }
        try process.run()
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        do {
            _ = try call("initialize", ["clientInfo": ["name": "whytap", "title": "Whytap", "version": "1.0"],
                                         "capabilities": ["experimentalApi": true]])
            try write(["method": "initialized", "params": Object()], until: .now + .seconds(5))
        } catch {
            close()
            throw error
        }
    }

    func close() {
        // EOF only to our own stdio server. Never signal Codex or a turn.
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
    }

    func call(_ method: String, _ params: Object) throws -> Object {
        let deadline = ContinuousClock.now + .seconds(method == "thread/resume" ? 90 : 12)
        nextID += 1
        try write(["method": method, "params": params, "id": nextID], until: deadline)
        while ContinuousClock.now < deadline {
            let line = try readLine(until: deadline)
            guard !line.isEmpty else { continue }
            guard let object = try JSONSerialization.jsonObject(with: line) as? Object else { throw Fault.invalid }
            if object["method"] != nil {
                // Server requests may share an ID with our request. No approval
                // or other client method is implemented by a feedback document.
                if let id = object["id"] {
                    try write(["id": id, "error": ["code": -32601, "message": "Unsupported client request"]],
                              until: deadline)
                }
                continue
            }
            guard object["id"] as? Int == nextID else { continue }
            if let error = object["error"] as? Object, let code = error["code"] as? Int,
               [-32600, -32601, -32602].contains(code) { throw Fault.rejected }
            guard object["error"] == nil, let result = object["result"] as? Object else { throw Fault.invalid }
            return result
        }
        throw Fault.timedOut
    }

    private func ready(_ fd: Int32, _ events: Int32, until deadline: ContinuousClock.Instant) throws {
        while ContinuousClock.now < deadline {
            var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
            let n = poll(&descriptor, 1, 100)
            if n > 0 {
                guard descriptor.revents & Int16(events) != 0 else { throw Fault.disconnected }
                return
            }
            if n < 0 && errno != EINTR { throw Fault.disconnected }
        }
        throw Fault.timedOut
    }

    private func write(_ message: Object, until deadline: ContinuousClock.Instant) throws {
        let fd = input.fileHandleForWriting.fileDescriptor
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(10)
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                try ready(fd, POLLOUT, until: deadline)
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw Fault.disconnected }
                offset += n
            }
        }
    }

    private func readLine(until deadline: ContinuousClock.Instant) throws -> Data {
        let fd = output.fileHandleForReading.fileDescriptor
        var line = Data()
        while true {
            if let end = buffer.firstIndex(of: 10) {
                line.append(buffer[..<end])
                buffer.removeSubrange(...end)
                return line
            }
            line.append(buffer)
            guard line.count <= 16 * 1_048_576 else { throw Fault.invalid }
            try ready(fd, POLLIN, until: deadline)
            var chunk = [UInt8](repeating: 0, count: 32_768)
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { buffer.removeAll(); continue }
            guard n > 0 else { throw Fault.disconnected }
            buffer = Data(chunk.prefix(n))
        }
    }
}
