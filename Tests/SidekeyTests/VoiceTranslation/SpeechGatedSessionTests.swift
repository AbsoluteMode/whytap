import XCTest
@testable import Sidekey

/// The provider connection is up only while the user speaks: released after
/// the hold, reopened on speech with the held audio first. No network.
final class SpeechGatedSessionTests: XCTestCase {
    final class ProviderSession: SpeechToSpeechSession, @unchecked Sendable {
        let events: AsyncStream<SpeechToSpeechEvent>
        private let continuation: AsyncStream<SpeechToSpeechEvent>.Continuation
        private let lock = NSLock()
        private var _chunks: [Data] = []
        private var _ended = false
        private var _closed = false
        let inputSampleRate: Int
        /// Closes on its first audio, as a provider limit would.
        let closesOnFirstAudio: Bool

        init(rate: Int = 16_000, closesOnFirstAudio: Bool = false) {
            inputSampleRate = rate
            self.closesOnFirstAudio = closesOnFirstAudio
            (events, continuation) = AsyncStream.makeStream(of: SpeechToSpeechEvent.self)
        }

        var chunks: [Data] { lock.withLock { _chunks } }
        var ended: Bool { lock.withLock { _ended } }
        var closed: Bool { lock.withLock { _closed } }

        func emit(_ event: SpeechToSpeechEvent) { continuation.yield(event) }
        func sendAudio(_ pcm: Data) async {
            let first = lock.withLock { () -> Bool in _chunks.append(pcm); return _chunks.count == 1 }
            if first && closesOnFirstAudio {
                continuation.yield(.closed)
                continuation.finish()
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        func endInput() async {
            lock.withLock { _ended = true }
            continuation.yield(.closed)
            continuation.finish()
        }
        func close() async {
            lock.withLock { _closed = true }
            continuation.yield(.closed)
            continuation.finish()
        }
    }

    /// Opens provider sessions; can fail or wait on the next open.
    final class Opener: @unchecked Sendable {
        private let lock = NSLock()
        private var _sessions: [ProviderSession] = []
        var rate = 16_000
        /// The next this many reopens fail with `failure`.
        var failures = 0
        var failure = SpeechTranslationFailure.busy
        var closeNextOnAudio = false
        var holdNext = false
        private var gate: CheckedContinuation<Void, Never>?

        var sessions: [ProviderSession] { lock.withLock { _sessions } }

        func open() async throws -> SpeechToSpeechSession {
            let (fail, hold, closes) = lock.withLock { () -> (Bool, Bool, Bool) in
                let reopen = !_sessions.isEmpty
                let fail = reopen && failures > 0
                if fail { failures -= 1 }
                let closes = reopen && closeNextOnAudio
                if closes { closeNextOnAudio = false }
                return (fail, holdNext && reopen, closes)
            }
            if fail { throw failure }
            if hold { await withCheckedContinuation { continuation in lock.withLock { gate = continuation } } }
            let session = ProviderSession(rate: rate, closesOnFirstAudio: closes)
            lock.withLock { _sessions.append(session) }
            return session
        }

        var waiting: Bool { lock.withLock { gate != nil } }
        func release() { lock.withLock { gate }?.resume() }
    }

    final class Detector: VoiceSpeechDetecting, @unchecked Sendable {
        private let lock = NSLock()
        private var _speaking: Bool? = false
        var speaking: Bool? {
            get { lock.withLock { _speaking } }
            set { lock.withLock { _speaking = newValue } }
        }
        func speaking(after pcm: Data) async -> Bool? { speaking }
    }

    final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [SpeechToSpeechEvent] = []
        private var _finished = false
        func add(_ event: SpeechToSpeechEvent) { lock.withLock { items.append(event) } }
        func finish() { lock.withLock { _finished = true } }
        var all: [SpeechToSpeechEvent] { lock.withLock { items } }
        var finished: Bool { lock.withLock { _finished } }
    }

    private let timing = SpeechGatedSession.Timing(hold: .milliseconds(60), preroll: .seconds(1),
                                                   outputQuiet: .milliseconds(150), tick: .milliseconds(10),
                                                   backlogLimit: .seconds(5), retryPause: .milliseconds(30))

    private func open(_ opener: Opener, detector: VoiceSpeechDetecting?,
                      timing: SpeechGatedSession.Timing? = nil) async throws -> (SpeechGatedSession, Events) {
        let gated = try await SpeechGatedSession.open(detector: detector, timing: timing ?? self.timing) {
            try await opener.open()
        }
        let events = Events()
        Task {
            for await event in gated.events { events.add(event) }
            events.finish()
        }
        return (gated, events)
    }

    private func chunk(_ byte: UInt8, bytes: Int = 320) -> Data { Data(repeating: byte, count: bytes) }

    private func waitUntil(_ timeout: TimeInterval = 2, _ condition: () -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out", file: file, line: line); return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: Release

    func testSilenceForTheHoldReleasesTheConnection() async throws {
        let opener = Opener(), detector = Detector()
        let (gated, events) = try await open(opener, detector: detector)
        await gated.sendAudio(chunk(1))
        XCTAssertEqual(opener.sessions[0].chunks.count, 1, "connected at once, so a bad key fails first")
        await waitUntil { events.all.contains(.released) }
        await waitUntil { opener.sessions[0].closed }
        XCTAssertFalse(events.finished, "resting is not the end")
        await gated.close()
    }

    func testSpeechKeepsTheConnection() async throws {
        let opener = Opener(), detector = Detector()
        detector.speaking = true
        let (gated, events) = try await open(opener, detector: detector)
        for _ in 0..<12 {
            await gated.sendAudio(chunk(1))
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(events.all.contains(.released))
        await gated.close()
    }

    /// The translation of the last sentence is still playing: the connection
    /// stays until it has been quiet a while.
    func testTranslatedSpeechKeepsTheConnection() async throws {
        let opener = Opener(), detector = Detector()
        let (gated, events) = try await open(opener, detector: detector)
        for _ in 0..<12 {
            opener.sessions[0].emit(.audio(chunk(7), sampleRate: 24_000))
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(events.all.contains(.released))
        await waitUntil { events.all.contains(.released) }
        await gated.close()
    }

    /// Without a detector, or while it cannot tell, the level decides: loud
    /// audio keeps the connection, quiet audio lets it go.
    func testWithoutAnAnswerTheLevelDecides() async throws {
        let loud = Data((0..<160).flatMap { _ -> [UInt8] in [0x00, 0x20] })
        for detector in [nil, { let d = Detector(); d.speaking = nil; return d }()] as [Detector?] {
            let opener = Opener()
            let (gated, events) = try await open(opener, detector: detector)
            for _ in 0..<12 {
                await gated.sendAudio(loud)
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertFalse(events.all.contains(.released), "a voice keeps it")
            await gated.sendAudio(chunk(1))
            await waitUntil { events.all.contains(.released) }
            await gated.sendAudio(loud)
            await waitUntil { opener.sessions.count == 2 }
            await gated.close()
        }
    }

    /// The detector hears 16 kHz only; another rate uses the level.
    func testAnotherInputRateFallsBackToTheLevel() async throws {
        let opener = Opener(), detector = Detector()
        detector.speaking = true
        opener.rate = 24_000
        let (gated, events) = try await open(opener, detector: detector)
        await gated.sendAudio(chunk(1))
        await waitUntil { events.all.contains(.released) }
        await gated.close()
    }

    // MARK: Resume

    func testSpeechAfterAReleaseOpensANewConnectionWithTheHeldAudioFirst() async throws {
        let opener = Opener(), detector = Detector()
        let (gated, events) = try await open(opener, detector: detector)
        await waitUntil { events.all.contains(.released) }
        await gated.sendAudio(chunk(1))
        await gated.sendAudio(chunk(2))
        XCTAssertEqual(opener.sessions.count, 1, "quiet audio opens nothing")
        detector.speaking = true
        await gated.sendAudio(chunk(3))
        await waitUntil { opener.sessions.count == 2 && opener.sessions[1].chunks.count == 3 }
        await gated.sendAudio(chunk(4))
        await waitUntil { opener.sessions[1].chunks.count == 4 }
        XCTAssertEqual(opener.sessions[1].chunks.map { $0.first }, [1, 2, 3, 4], "in order, nothing lost")
        let tail = Array(events.all.drop { $0 != .released })
        XCTAssertEqual(Array(tail.prefix(3)), [.released, .resuming, .resumed])
        await gated.close()
    }

    func testOnlyTheLastPrerollIsKept() async throws {
        let opener = Opener(), detector = Detector()
        var short = timing
        short.preroll = .milliseconds(20)  // 640 bytes at 16 kHz
        let (gated, events) = try await open(opener, detector: detector, timing: short)
        await waitUntil { events.all.contains(.released) }
        for byte in UInt8(1)...5 { await gated.sendAudio(chunk(byte)) }
        detector.speaking = true
        await gated.sendAudio(chunk(6))
        await waitUntil { opener.sessions.count == 2 && !opener.sessions[1].chunks.isEmpty }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(opener.sessions[1].chunks.map { $0.first }, [5, 6])
        await gated.close()
    }

    func testAudioWhileTheConnectionOpensWaitsInOrder() async throws {
        let opener = Opener(), detector = Detector()
        opener.holdNext = true
        let (gated, events) = try await open(opener, detector: detector)
        await waitUntil { events.all.contains(.released) }
        detector.speaking = true
        await gated.sendAudio(chunk(1))
        await waitUntil { opener.waiting }
        await gated.sendAudio(chunk(2))
        await gated.sendAudio(chunk(3))
        opener.release()
        await waitUntil { opener.sessions.count == 2 && opener.sessions[1].chunks.count == 3 }
        XCTAssertEqual(opener.sessions[1].chunks.map { $0.first }, [1, 2, 3])
        await gated.close()
    }

    func testAReleasedConnectionsLateEventsAreDropped() async throws {
        let opener = Opener(), detector = Detector()
        let (gated, events) = try await open(opener, detector: detector)
        opener.sessions[0].emit(.heard("before"))
        await waitUntil { events.all.contains(.released) }
        opener.sessions[0].emit(.heard("after"))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(events.all.contains(.heard("before")))
        XCTAssertFalse(events.all.contains(.heard("after")))
        await gated.close()
    }

    /// A network hiccup while quiet does not end translation: the next
    /// speech after a pause tries again, with the latest audio kept.
    func testAFailedReopenIsTriedAgainOnTheNextSpeech() async throws {
        let opener = Opener(), detector = Detector()
        opener.failures = 1
        opener.failure = .connectionLost
        let (gated, events) = try await open(opener, detector: detector)
        await waitUntil { events.all.contains(.released) }
        detector.speaking = true
        await gated.sendAudio(chunk(1))
        await waitUntil { events.all.filter { $0 == .released }.count == 2 }
        XCTAssertEqual(opener.sessions.count, 1)
        try await Task.sleep(for: .milliseconds(40))
        await gated.sendAudio(chunk(2))
        await waitUntil { opener.sessions.count == 2 && opener.sessions[1].chunks.count == 2 }
        XCTAssertEqual(opener.sessions[1].chunks.map { $0.first }, [1, 2])
        XCTAssertFalse(events.finished)
        await gated.close()
    }

    func testARefusedKeyOnReopenEndsTheSession() async throws {
        let opener = Opener(), detector = Detector()
        opener.failures = 1
        opener.failure = .refusedKey
        let (gated, events) = try await open(opener, detector: detector)
        await waitUntil { events.all.contains(.released) }
        detector.speaking = true
        await gated.sendAudio(chunk(1))
        await waitUntil { events.finished }
        XCTAssertEqual(events.all.last, .failed(.refusedKey))
    }

    func testReopensThatKeepFailingEndTheSession() async throws {
        let opener = Opener(), detector = Detector()
        opener.failures = 10
        var quick = timing
        quick.retryPause = .milliseconds(1)
        quick.retryLimit = 3
        let (gated, events) = try await open(opener, detector: detector, timing: quick)
        await waitUntil { events.all.contains(.released) }
        detector.speaking = true
        for _ in 0..<40 where !events.finished {
            await gated.sendAudio(chunk(1))
            try await Task.sleep(for: .milliseconds(20))
        }
        await waitUntil { events.finished }
        XCTAssertEqual(events.all.last, .failed(.busy))
    }

    /// A connection that closes while the held audio goes out is not taken
    /// for an open one: the next speech opens another.
    func testAConnectionClosingDuringTheFlushIsNotKept() async throws {
        let opener = Opener(), detector = Detector()
        opener.closeNextOnAudio = true
        let (gated, events) = try await open(opener, detector: detector)
        await waitUntil { events.all.contains(.released) }
        detector.speaking = true
        await gated.sendAudio(chunk(1))
        await gated.sendAudio(chunk(2))
        await waitUntil { events.all.filter { $0 == .released }.count == 2 }
        await gated.sendAudio(chunk(3))
        await waitUntil { opener.sessions.count == 3 }
        await gated.close()
    }

    // MARK: End

    func testEndingWhileReleasedClosesAtOnce() async throws {
        let opener = Opener(), detector = Detector()
        let (gated, events) = try await open(opener, detector: detector)
        await waitUntil { events.all.contains(.released) }
        await gated.endInput()
        await waitUntil { events.finished }
        XCTAssertEqual(events.all.last, .closed)
    }

    func testEndingWhileConnectedEndsTheProvider() async throws {
        let opener = Opener(), detector = Detector()
        detector.speaking = true
        let (gated, events) = try await open(opener, detector: detector)
        await gated.endInput()
        await waitUntil { events.finished }
        XCTAssertTrue(opener.sessions[0].ended)
        XCTAssertEqual(events.all.last, .closed)
    }

    /// Stop while the connection opens: what the user said still goes out,
    /// then the connection ends.
    func testEndingWhileOpeningSendsTheHeldAudioThenEnds() async throws {
        let opener = Opener(), detector = Detector()
        opener.holdNext = true
        let (gated, events) = try await open(opener, detector: detector)
        await waitUntil { events.all.contains(.released) }
        detector.speaking = true
        await gated.sendAudio(chunk(1))
        await waitUntil { opener.waiting }
        await gated.endInput()
        opener.release()
        await waitUntil { events.finished }
        XCTAssertEqual(opener.sessions[1].chunks.map { $0.first }, [1])
        XCTAssertTrue(opener.sessions[1].ended)
    }

    func testClosingWhileOpeningClosesTheLateConnection() async throws {
        let opener = Opener(), detector = Detector()
        opener.holdNext = true
        let (gated, events) = try await open(opener, detector: detector)
        await waitUntil { events.all.contains(.released) }
        detector.speaking = true
        await gated.sendAudio(chunk(1))
        await waitUntil { opener.waiting }
        await gated.close()
        opener.release()
        await waitUntil { opener.sessions.count == 2 && opener.sessions[1].closed }
        XCTAssertTrue(events.finished)
    }
}
