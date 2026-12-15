import Foundation
import os

/// Google's live speech translation over the Gemini Live API: microphone
/// audio goes in, translated speech and both transcripts come back on one
/// WebSocket. Wire format checked against a live session on 2026-12-01
/// (camelCase JSON, binary frames from the server).
// WHY: .project-docs/decisions/2026-12-01-voice-translation-gemini-session.md
struct GeminiLiveTranslateAdapter {
    typealias TransportFactory = () -> StreamingTransporting
    static let model = "gemini-4-live-translate"
    static let endpoint = URL(string:
        "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!

    private let makeTransport: TransportFactory
    private let model: String
    var timing = GeminiLiveTranslateSession.Timing()

    init(apiKey: String, model: String = Self.model) {
        self.model = model
        self.makeTransport = {
            let task = URLSession.shared.webSocketTask(with: Self.request(apiKey: apiKey))
            task.maximumMessageSize = 4 * 1024 * 1024
            return URLSessionWebSocketTransport(task: task)
        }
    }

    /// The key goes in a header, never `?key=`: a URL can end up in a log,
    /// a header does not.
    static func request(apiKey: String) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.setValue(apiKey, forHTTPHeaderField: ProviderKeyChecker.geminiKeyHeader)
        return request
    }

    init(model: String = Self.model, transport: @escaping TransportFactory) {
        self.model = model
        self.makeTransport = transport
    }

    /// Opens the session and waits for `setupComplete`, so a refused key
    /// fails here, before any audio leaves the Mac.
    /// `voice` names one of Google's prebuilt voices; nil keeps the model's
    /// default, a replica of the speaker's own voice.
    func open(target: String, voice: String? = nil) async throws -> SpeechToSpeechSession {
        let session = GeminiLiveTranslateSession(model: model, target: target, voice: voice, timing: timing,
                                                 makeTransport: makeTransport)
        try await session.start()
        return session
    }
}

final class GeminiLiveTranslateSession: SpeechToSpeechSession, @unchecked Sendable {
    struct Timing {
        var setupDeadline: Duration = .seconds(10)
        /// How long a replaced connection may still play out its last
        /// translation. Closing it at once lost about a word per reconnect in
        /// the 18-minute prototype run.
        var drain: Duration = .seconds(5)
        var reconnectAttempts = 3
        var reconnectBackoff: Duration = .seconds(1)
        /// After `endInput`: end once nothing but silence came for this long,
        /// or at `tailDeadline`. The server never closes the stream itself
        /// and keeps sending silent audio. Gemini starts the last
        /// sentence's translation up to 2 s after the user stops, so the
        /// wait leaves a second on top.
        var tailIdle: Duration = .seconds(3)
        var tailDeadline: Duration = .seconds(10)
        var tailPoll: Duration = .milliseconds(200)
        /// Audio held while reconnecting; older audio is dropped.
        var backlogLimitBytes = 16_000 * 2 * 5
    }

    final class Connection: @unchecked Sendable {
        let transport: StreamingTransporting
        let id: Int
        var receiveTask: Task<Void, Never>?
        // Guarded by the session's lock.
        var waiter: CheckedContinuation<Void, Error>?
        var isReady = false
        var failure: SpeechTranslationFailure?
        /// The socket closed; a connection that ends before it becomes
        /// `current` is replaced as soon as it does.
        var ended = false

        init(transport: StreamingTransporting, id: Int) {
            self.transport = transport
            self.id = id
        }
    }

    /// 100 ms at 16 kHz, the chunk size Google's examples stream.
    static let frameBytes = 3_200
    static let inputRate = 16_000

    let events: AsyncStream<SpeechToSpeechEvent>
    private let continuation: AsyncStream<SpeechToSpeechEvent>.Continuation
    var inputSampleRate: Int { Self.inputRate }

    private let model: String
    private let target: String
    private let voice: String?
    private let timing: Timing
    private let makeTransport: () -> StreamingTransporting
    /// Event types and numbers only; never transcripts, audio or keys.
    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "gemini-live-translate")

    private let lock = NSLock()
    private var current: Connection?
    private var connections: [Connection] = []
    private var nextID = 0
    private var resumptionHandle: String?
    private var reconnecting = false
    private var backlog = Data()
    private var pending = Data()
    private var closing = false
    private var endPending = false
    private var clientClosed = false
    private var finished = false
    private var lastActivity = ContinuousClock.now
    private var tailTask: Task<Void, Never>?

    init(model: String, target: String, voice: String? = nil, timing: Timing,
         makeTransport: @escaping () -> StreamingTransporting) {
        self.model = model
        self.target = target
        self.voice = voice
        self.timing = timing
        self.makeTransport = makeTransport
        (events, continuation) = AsyncStream.makeStream(of: SpeechToSpeechEvent.self)
    }

    func start() async throws {
        do {
            let connection = try await connect()
            let state = lock.withLock { () -> (alive: Bool, ended: Bool) in
                guard !finished else { return (false, false) }
                current = connection
                return (true, connection.ended)
            }
            if !state.alive { connection.transport.cancel(reason: "client closed") }
            // Closed between setupComplete and now: nothing would ever notice.
            if state.alive && state.ended { Task { await self.reconnect(from: connection, reason: "dropped") } }
        } catch {
            let failure = error as? SpeechTranslationFailure ?? .connectionLost
            finish(.failed(failure))
            throw failure
        }
    }

    // MARK: Messages

    func setupMessage(handle: String?) -> [String: Any] {
        var resumption: [String: Any] = [:]
        if let handle { resumption["handle"] = handle }
        var generation: [String: Any] = [
            "responseModalities": ["AUDIO"],
            // Speech already in the target language stays silent instead
            // of being read out again.
            "translationConfig": ["targetLanguageCode": target, "echoTargetLanguage": false],
        ]
        if let voice {
            // A prebuilt voice starts speaking about 0.2-0.4 s sooner than the
            // default replica of the speaker's voice (2026-12-03 runs).
            generation["speechConfig"] = ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]]
        }
        return ["setup": [
            "model": "models/\(model)",
            "generationConfig": generation,
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
            "sessionResumption": resumption,
            // Audio-only sessions end at 15 minutes without it; meetings last
            // an hour.
            "contextWindowCompression": ["slidingWindow": [String: Any]()],
        ] as [String: Any]]
    }

    static func audioMessage(_ pcm: Data) -> [String: Any] {
        ["realtimeInput": ["audio": ["data": pcm.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]]]
    }

    static let endMessage: [String: Any] = ["realtimeInput": ["audioStreamEnd": true]]

    static func sampleRate(mimeType: String?) -> Int {
        guard let mimeType, let range = mimeType.range(of: "rate=") else { return 24_000 }
        let digits = mimeType[range.upperBound...].prefix { $0.isNumber }
        return Int(digits) ?? 24_000
    }

    // MARK: Connections

    private func connect() async throws -> Connection {
        // Stop or Cancel won: open nothing more (each connection is billed).
        try lock.withLock {
            if finished || clientClosed { throw SpeechTranslationFailure.connectionLost }
        }
        let transport = makeTransport()
        let (connection, handle) = lock.withLock { () -> (Connection, String?) in
            nextID += 1
            let connection = Connection(transport: transport, id: nextID)
            connections.append(connection)
            return (connection, resumptionHandle)
        }
        transport.resume()
        connection.receiveTask = Task { [weak self] in await self?.receiveLoop(connection) }
        do {
            try await send(setupMessage(handle: handle), on: connection)
        } catch {
            let failure = failure(for: error, on: connection)
            resolveReady(connection, .failure(failure))
            throw failure
        }
        let timer = Task { [weak self] in
            try? await Task.sleep(for: self?.timing.setupDeadline ?? .seconds(10))
            guard !Task.isCancelled else { return }
            self?.resolveReady(connection, .failure(SpeechTranslationFailure.connectionLost))
        }
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
            let resolved: Result<Void, Error>? = lock.withLock {
                if connection.isReady { return .success(()) }
                if let failure = connection.failure { return .failure(failure) }
                connection.waiter = waiter
                return nil
            }
            if let resolved { waiter.resume(with: resolved) }
        }
        os_log("connected id=%d resumed=%{public}@", log: Self.log, type: .info, connection.id,
               handle == nil ? "no" : "yes")
        return connection
    }

    /// Settles a connection's setup once: ready, or failed (and cancelled).
    /// A failure after setup changes nothing; teardown cancels on its own.
    private func resolveReady(_ connection: Connection, _ result: Result<Void, Error>) {
        let (waiter, failedSetup) = lock.withLock { () -> (CheckedContinuation<Void, Error>?, Bool) in
            switch result {
            case .success:
                guard connection.failure == nil, !connection.isReady else { return (nil, false) }
                connection.isReady = true
            case .failure(let error):
                guard !connection.isReady, connection.failure == nil else { return (nil, false) }
                connection.failure = error as? SpeechTranslationFailure ?? .connectionLost
            }
            defer { connection.waiter = nil }
            return (connection.waiter, !connection.isReady)
        }
        waiter?.resume(with: result)
        if failedSetup { connection.transport.cancel(reason: nil) }
    }

    private func receiveLoop(_ connection: Connection) async {
        while !Task.isCancelled {
            switch await connection.transport.receive() {
            case .failure(let error):
                connectionEnded(connection, error: error)
                return
            case .success(let frame):
                let data: Data
                switch frame {
                case .text(let text): data = Data(text.utf8)
                case .data(let bytes): data = bytes
                }
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                handle(object, from: connection)
            }
        }
    }

    private func handle(_ object: [String: Any], from connection: Connection) {
        if object["setupComplete"] != nil {
            resolveReady(connection, .success(()))
        }
        if let content = object["serverContent"] as? [String: Any] {
            if let text = (content["inputTranscription"] as? [String: Any])?["text"] as? String, !text.isEmpty {
                noteActivity()
                continuation.yield(.heard(text))
            }
            if let text = (content["outputTranscription"] as? [String: Any])?["text"] as? String, !text.isEmpty {
                noteActivity()
                continuation.yield(.translated(text))
            }
            if let parts = (content["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] {
                for part in parts {
                    guard let inline = part["inlineData"] as? [String: Any],
                          let base64 = inline["data"] as? String,
                          let pcm = Data(base64Encoded: base64), !pcm.isEmpty,
                          !PCM16.isDigitalSilence(pcm) else { continue }
                    noteActivity()
                    continuation.yield(.audio(pcm, sampleRate: Self.sampleRate(mimeType: inline["mimeType"] as? String)))
                }
            }
        }
        if let update = object["sessionResumptionUpdate"] as? [String: Any],
           let handle = update["newHandle"] as? String, !handle.isEmpty,
           (update["resumable"] as? Bool) != false {
            // A replaced connection still talks while it drains; its handle
            // would resume the old context.
            lock.withLock {
                if current == nil || current === connection { resumptionHandle = handle }
            }
        }
        if object["goAway"] != nil {
            os_log("go_away id=%d", log: Self.log, type: .info, connection.id)
            Task { await self.reconnect(from: connection, reason: "go_away") }
        }
    }

    private func connectionEnded(_ connection: Connection, error: Error) {
        let (wasReady, isCurrent, isClosing) = lock.withLock { () -> (Bool, Bool, Bool) in
            connection.ended = true
            return (connection.isReady, current === connection, closing || clientClosed)
        }
        guard wasReady else {
            resolveReady(connection, .failure(failure(for: error, on: connection)))
            return
        }
        guard isCurrent else { return } // a replaced connection after its drain
        if isClosing {
            finish(.closed)
            return
        }
        os_log("dropped id=%d close=%d", log: Self.log, type: .info, connection.id,
               connection.transport.closeCode ?? -1)
        Task { await self.reconnect(from: connection, reason: "dropped") }
    }

    /// Make before break: a new connection with the latest resumption handle
    /// takes the input, and only then the old one is told to finish.
    private func reconnect(from old: Connection, reason: StaticString) async {
        let proceed = lock.withLock { () -> Bool in
            guard !finished, !clientClosed, current === old, !reconnecting else { return false }
            reconnecting = true
            return true
        }
        guard proceed else { return }
        continuation.yield(.reconnecting)
        var lastFailure = SpeechTranslationFailure.connectionLost
        for attempt in 1...max(1, timing.reconnectAttempts) {
            if lock.withLock({ finished || clientClosed }) { return }
            do {
                let fresh = try await connect()
                // `reconnecting` stays set: new audio keeps joining the
                // backlog until the held audio is sent, so it stays in order.
                let handedOver = lock.withLock { () -> Bool in
                    guard !finished, !clientClosed else { return false }
                    current = fresh
                    return true
                }
                guard handedOver else {
                    fresh.transport.cancel(reason: "client closed")
                    return
                }
                os_log("reconnected reason=%{public}@ attempt=%d", log: Self.log, type: .info,
                       String(describing: reason), attempt)
                continuation.yield(.reconnected)
                Task { await self.drain(old) }
                await flushBacklog(to: fresh)
                return
            } catch {
                // Stopped while connecting: that is not a failure to report.
                if lock.withLock({ finished || clientClosed }) { return }
                lastFailure = error as? SpeechTranslationFailure ?? .connectionLost
                let fatal: [SpeechTranslationFailure] = [.refusedKey, .noCredit, .permissionDenied]
                if fatal.contains(lastFailure) { break }
                if attempt < timing.reconnectAttempts {
                    try? await Task.sleep(for: timing.reconnectBackoff * attempt)
                }
            }
        }
        lock.withLock { reconnecting = false }
        fail(lastFailure)
    }

    private enum FlushStep {
        case send(Data)
        case done(end: Bool, ended: Bool)
        case stop
    }

    /// Sends the audio held while reconnecting, oldest first, then lets new
    /// audio go straight to `connection`.
    private func flushBacklog(to connection: Connection) async {
        while true {
            let step = lock.withLock { () -> FlushStep in
                guard !finished, !clientClosed, current === connection else { return .stop }
                guard !backlog.isEmpty else {
                    reconnecting = false
                    defer { endPending = false }
                    return .done(end: endPending, ended: connection.ended)
                }
                let frame = Data(backlog.prefix(Self.frameBytes))
                backlog.removeFirst(frame.count)
                return .send(frame)
            }
            switch step {
            case .stop:
                return
            case .send(let frame):
                do {
                    try await send(Self.audioMessage(frame), on: connection)
                } catch {
                    // The new socket died too: the frame stays first in line.
                    lock.withLock {
                        backlog = frame + backlog
                        reconnecting = false
                    }
                    await reconnect(from: connection, reason: "dropped")
                    return
                }
            case .done(let end, let ended):
                if end { await sendEnd(on: connection) }
                // It closed while the backlog went out; its own drop was
                // ignored because a reconnect was still running.
                if ended { await reconnect(from: connection, reason: "dropped") }
                return
            }
        }
    }

    private func drain(_ old: Connection) async {
        try? await send(Self.endMessage, on: old)
        try? await Task.sleep(for: timing.drain)
        old.receiveTask?.cancel()
        old.transport.cancel(reason: "replaced")
        lock.withLock { connections.removeAll { $0 === old } }
    }

    // MARK: Audio in

    func sendAudio(_ pcm: Data) async {
        let (frames, target) = lock.withLock { () -> ([Data], Connection?) in
            guard !finished, !closing else { return ([], nil) }
            pending.append(pcm)
            var frames: [Data] = []
            while pending.count >= Self.frameBytes {
                frames.append(Data(pending.prefix(Self.frameBytes)))
                pending.removeFirst(Self.frameBytes)
            }
            if reconnecting {
                for frame in frames { holdLocked(frame) }
                return ([], nil)
            }
            return (frames, current)
        }
        guard let target else { return }
        for frame in frames { await append(frame, to: target) }
    }

    /// Caller holds the lock.
    private func holdLocked(_ frame: Data) {
        backlog.append(frame)
        let excess = backlog.count - timing.backlogLimitBytes
        if excess > 0 {
            // Whole frames only, so the stream stays sample-aligned.
            let drop = (excess + Self.frameBytes - 1) / Self.frameBytes * Self.frameBytes
            backlog.removeFirst(min(drop, backlog.count))
        }
    }

    private func append(_ frame: Data, to connection: Connection) async {
        do {
            try await send(Self.audioMessage(frame), on: connection)
        } catch {
            // The socket died under us; the receive loop starts the
            // reconnect, and the frame goes to the next connection.
            lock.withLock { holdLocked(frame) }
        }
    }

    func endInput() async {
        // While reconnecting, the rest and the end go out after the backlog.
        let state = lock.withLock { () -> (Data, Connection?)? in
            guard !finished, !closing else { return nil }
            closing = true
            defer { pending = Data() }
            if reconnecting {
                if !pending.isEmpty { holdLocked(pending) }
                endPending = true
                return (Data(), nil)
            }
            return (pending, current)
        }
        guard case let (rest, connection)? = state else { return }
        if let connection {
            if !rest.isEmpty { await append(rest, to: connection) }
            await sendEnd(on: connection)
        }
        startTail()
    }

    private func sendEnd(on connection: Connection) async {
        try? await send(Self.endMessage, on: connection)
    }

    private func noteActivity() {
        lock.withLock { lastActivity = .now }
    }

    private func startTail() {
        let started = ContinuousClock.now
        lock.withLock { lastActivity = started }
        let task = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: self.timing.tailPoll)
                let now = ContinuousClock.now
                let quiet = self.lock.withLock { now - self.lastActivity }
                if quiet >= self.timing.tailIdle || now - started >= self.timing.tailDeadline {
                    self.finish(.closed)
                    self.cancelAll(reason: "finished")
                    return
                }
            }
        }
        lock.withLock { tailTask = task }
    }

    // MARK: Teardown

    func close() async {
        let tail = lock.withLock { () -> Task<Void, Never>? in
            clientClosed = true
            closing = true
            return tailTask
        }
        tail?.cancel()
        finish(.closed)
        cancelAll(reason: "client closed")
    }

    private func cancelAll(reason: String) {
        let all = lock.withLock { connections }
        for connection in all {
            resolveReady(connection, .failure(SpeechTranslationFailure.connectionLost))
            connection.receiveTask?.cancel()
            connection.transport.cancel(reason: reason)
        }
    }

    private func fail(_ failure: SpeechTranslationFailure) {
        finish(.failed(failure))
        cancelAll(reason: "failed")
    }

    private func finish(_ event: SpeechToSpeechEvent) {
        let first = lock.withLock { () -> Bool in
            guard !finished else { return false }
            finished = true
            return true
        }
        guard first else { return }
        continuation.yield(event)
        continuation.finish()
    }

    // MARK: Helpers

    /// Gemini refuses a bad key after the upgrade, with close code 1007; a
    /// refused upgrade has only its HTTP status.
    private func failure(for error: Error, on connection: Connection) -> SpeechTranslationFailure {
        if let failure = error as? SpeechTranslationFailure { return failure }
        switch connection.transport.closeCode {
        case 1007: return Self.invalidArgument(reason: connection.transport.closeReason)
        case 1008: return .permissionDenied
        case 1011: return .provider
        case 1013: return .busy
        default: break
        }
        switch connection.transport.responseStatusCode {
        case 400, 401, 403: return .refusedKey
        case 429: return .busy
        default: return .connectionLost
        }
    }

    /// Close code 1007 is "invalid argument": a bad key, or a setup Gemini
    /// refuses, such as a target language it does not speak. The reason
    /// tells them apart; without one, the key is the likely cause.
    static func invalidArgument(reason: String?) -> SpeechTranslationFailure {
        let reason = reason?.lowercased() ?? ""
        if reason.isEmpty || reason.contains("api key") || reason.contains("api_key") { return .refusedKey }
        if reason.contains("language") { return .unsupportedLanguage }
        return .provider
    }

    private func send(_ object: [String: Any], on connection: Connection) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try await connection.transport.send(.text(String(decoding: data, as: UTF8.self)))
    }
}
