import XCTest
@testable import Sidekey

@MainActor
final class LiveDirectionTests: XCTestCase {
    private func wait(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<600 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(3))
        }
        XCTFail("The expected Live event did not arrive", file: file, line: line)
    }

    private func start(_ feed: LocalLiveDisplay, _ mic: LiveFixtures) async throws -> AgentLiveSession {
        let live = mic.session(screen: feed.screen())
        live.start(usingMac: true)
        await wait { feed.sink != nil }
        await feed.send(try feed.frame(0))
        await wait { live.screen.state == .sharing && live.phase == .listening }
        return live
    }

    func testSlowSpeechProviderBackpressurePreservesTheOngoingPhrase() {
        var gate = LiveSpeechGate()
        let chunk = LiveFixtures.frames(8, amplitude: 5200) + LiveFixtures.frames(32)
        let packed = gate.accept(chunk + chunk + chunk, conversational: true, endBudget: 1)
        XCTAssertEqual(packed.filter { $0 == .began }.count, 2)
        XCTAssertEqual(packed.filter { $0 == .end }.count, 1)
        XCTAssertTrue(gate.inSpeech)
        let held = gate.accept(LiveFixtures.frames(2), conversational: true, endBudget: 0)
        XCTAssertEqual(held.count, 2)
        XCTAssertTrue(gate.inSpeech)
        let last = gate.accept(LiveFixtures.frames(1), conversational: true, endBudget: 1)
        XCTAssertEqual(last.last, .end)
        XCTAssertFalse(gate.inSpeech)
    }

    func testMacSpeechKeepsJobAndFramesUntilDirectionDeliveredOnce() async throws {
        let feed = LocalLiveDisplay(), mic = LiveFixtures()
        mic.next = "Возьми сумму."
        let live = try await start(feed, mic)
        defer { live.stop() }
        mic.begin()
        // A natural pause. Ordinary dictation and Live keep their own endpoint.
        mic.output?.yield(LiveFixtures.frames(22))
        await wait { live.job != nil }
        let token = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        let original = try token.source(display: nil, moment: .command)
        XCTAssertTrue(token.usingMac)
        mic.next = "Вставь сюда."
        mic.begin()
        await wait { live.workingWhileListening }
        XCTAssertTrue(token.current)
        XCTAssertTrue(token.speaking)
        let destination = try feed.frame(0.7)
        await feed.send(destination)
        mic.end()
        await wait { token.hasAddition }
        XCTAssertTrue(try token.source(display: nil, moment: .command).image === original.image)
        XCTAssertEqual(token.takeAddition(), "Вставь сюда.")
        XCTAssertNil(token.takeAddition())
        XCTAssertTrue(try token.source(display: nil, moment: .command).image === destination.source.image)
        XCTAssertEqual(mic.heard.count, 1)
        XCTAssertTrue(mic.cancelled.isEmpty)
        live.complete(token.id)
        XCTAssertNil(live.job)
        XCTAssertEqual(mic.micOpens, 1)
    }

    // WHY: .project-docs/decisions/2026-12-27-live-computer-use-reliability.md
    func testNoAnswersTheAgentButStillStopsRunningWork() async throws {
        let mic = LiveFixtures(), live = mic.session()
        mic.next = "Отправить письмо?"
        live.start()
        defer { live.stop() }
        await wait { live.phase == .listening }
        mic.begin()
        mic.end()
        await wait { live.job != nil }
        // Work is running: "no" stops it and is not a new request.
        mic.next = "Нет"
        mic.begin()
        mic.end()
        await wait { live.job == nil && live.phase == .listening }
        XCTAssertEqual(mic.cancelled.count, 1)
        XCTAssertEqual(mic.heard.count, 1)
        // Nothing is running: the same word is the user's reply.
        for reply in ["Нет.", "Не надо"] {
            let count = mic.heard.count
            mic.next = reply
            mic.begin()
            mic.end()
            await wait { mic.heard.count == count + 1 }
            XCTAssertEqual(mic.heard.last?.0, reply)
            live.complete(try XCTUnwrap(live.job))
        }
        let count = mic.heard.count
        mic.next = "Подожди"
        mic.begin()
        mic.end()
        await wait { mic.turns.filter(\.stopped).count == 5 && live.phase == .listening }
        XCTAssertEqual(mic.heard.count, count)
        XCTAssertNil(live.job)
    }

    func testAnUnrecognizedFollowUpKeepsTheAnswerButStopsMacControl() async throws {
        for mac in [false, true] {
            let feed = LocalLiveDisplay(), mic = LiveFixtures()
            let live: AgentLiveSession
            if mac { live = try await start(feed, mic) } else {
                live = mic.session()
                live.start()
                await wait { live.phase == .listening }
            }
            defer { live.stop() }
            mic.begin()
            mic.end()
            await wait { live.job != nil }
            let job = try XCTUnwrap(live.job)
            mic.begin()
            await wait { live.phase == .hearing }
            mic.turns.last(where: { $0.runCalled })?.resultToReturn = .failed(.transportFailed)
            mic.end()
            if mac {
                await wait { !live.active }
                XCTAssertEqual(mic.cancelled, [job])
                XCTAssertEqual(live.phase, .problem(LiveFailure.recognition.message))
            } else {
                await wait { live.phase == .working }
                XCTAssertEqual(live.job, job)
                XCTAssertTrue(mic.cancelled.isEmpty)
                XCTAssertEqual(mic.heard.count, 1)
                live.complete(job)
                XCTAssertEqual(live.phase, .listening)
            }
        }
    }

    // WHY: .project-docs/decisions/2026-12-27-hold-until-release.md
    func testReleasingAfterHalfARequestHandsItToTheAgentOnce() async throws {
        let mic = LiveFixtures(), live = mic.session()
        mic.next = "Открой…"
        live.beginHold()
        defer { live.stop() }
        await wait { live.phase == .listening }
        mic.begin()
        mic.end()
        await wait { mic.turns.first?.stopped == true && live.phase == .listening }
        XCTAssertTrue(mic.heard.isEmpty)
        live.endHold()
        await wait { live.job != nil }
        XCTAssertEqual(mic.heard.map(\.0), ["Открой"])
        let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        XCTAssertTrue(turn.keyReleased)
        XCTAssertFalse(turn.keyHeld)
        // An Agent that still hears no request must not be asked forever.
        live.complete(turn.id, silence: .unfinished)
        XCTAssertEqual(mic.heard.count, 1)
        XCTAssertEqual(live.phase, .problem(LiveFailure.unfinished.message))
    }

    func testAGreetingOpensAHoldAndOnlyReleaseOrMoreWordsSendIt() async throws {
        for (greeting, more) in [("Привет !", "Открой Заметки"), ("Hey Whytap", "open Notes"), ("Слушай.", nil), ("Привет !", nil)] {
            let mic = LiveFixtures(), live = mic.session()
            mic.next = greeting
            live.beginHold()
            defer { live.stop() }
            await wait { live.phase == .listening }
            mic.begin()
            mic.end()
            await wait { mic.turns.first?.stopped == true && live.phase == .listening }
            XCTAssertTrue(mic.heard.isEmpty, greeting)
            XCTAssertTrue(live.held && live.active)
            if let more {
                mic.next = more
                mic.begin()
                mic.end()
                await wait { mic.heard.count == 1 }
                XCTAssertEqual(mic.heard.first?.0, greeting + " " + more)
                let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
                XCTAssertTrue(turn.keyHeld)
                // Later in the same hold the word can be the text to write.
                mic.next = "Привет"
                mic.begin()
                mic.end()
                await wait { turn.hasAddition }
                XCTAssertEqual(turn.takeAddition(), "Привет")
                live.endHold()
                await wait { turn.keyReleased }
            } else {
                live.endHold()
                await wait { mic.heard.count == 1 }
                XCTAssertEqual(mic.heard.first?.0, greeting)
            }
            XCTAssertTrue(mic.cancelled.isEmpty)
        }
    }

    func testAGreetingInANewHoldLeavesTheRunningTaskAloneUntilTheRequest() async throws {
        for released in [false, true] {
            let mic = LiveFixtures(), live = mic.session()
            mic.next = "Сравни два тарифа"
            live.beginHold()
            defer { live.stop() }
            await wait { live.phase == .listening }
            mic.begin()
            live.endHold()
            await wait { live.job != nil }
            let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
            mic.next = "Привет"
            live.beginHold()
            await wait { mic.micOpens == 2 && mic.output != nil }
            mic.begin()
            mic.end()
            await wait { mic.turns.count > 1 && mic.turns[1].stopped && !turn.speaking }
            XCTAssertFalse(turn.hasAddition)
            if released { live.endHold() } else {
                mic.next = "добавь третий"
                mic.begin()
                mic.end()
            }
            await wait { turn.hasAddition }
            XCTAssertEqual(turn.takeAddition(), released ? "Привет" : "Привет добавь третий")
            XCTAssertEqual(live.job, turn.id)
            XCTAssertEqual(mic.heard.count, 1)
            XCTAssertTrue(mic.cancelled.isEmpty)
        }
    }

    func testAGreetingIsAnsweredAtOnceWithoutAHeldKey() async {
        let mic = LiveFixtures(), live = mic.session()
        mic.next = "Привет"
        live.start()
        defer { live.stop() }
        await wait { live.phase == .listening }
        mic.begin()
        mic.end()
        await wait { mic.heard.count == 1 }
        XCTAssertEqual(mic.heard.first?.0, "Привет")
    }

    func testOnlyBareGreetingsWaitForMoreWords() {
        for words in ["Привет !", "Привет-привет", "Добрый день.", "Слушай, Whytap", "Эй", "Ну, смотри", "Hello there!", "Good morning"] {
            XCTAssertTrue(LiveSpeech.isGreeting(words), words)
        }
        for words in ["Привет, как дела?", "Да", "Стоп", "Утро", "Смотри почту", "Morning", "Открой", "750", "", "👋"] {
            XCTAssertFalse(LiveSpeech.isGreeting(words), words)
        }
        var speech = LiveSpeech()
        let context = LiveSpeech.Context(input: UUID(), route: nil, share: nil, app: nil)
        XCTAssertNil(speech.request("Слушай, я хочу, чтобы ты…", in: context))
        XCTAssertEqual(speech.request("закрыл окно", in: context), "Слушай, я хочу, чтобы ты закрыл окно")
    }

    func testFollowUpDuringFinalDeliveryIsNotDroppedOrRepeated() async throws {
        let mic = LiveFixtures(), live = mic.session()
        live.start()
        defer { live.stop() }
        await wait { live.phase == .listening }
        mic.begin()
        mic.end()
        await wait { live.job != nil }
        let first = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        mic.next = "И найди отчёт"
        mic.begin()
        mic.end()
        await wait { first.hasAddition }
        live.complete(first.id)
        live.complete(first.id)
        XCTAssertEqual(mic.heard.map { $0.0 }, ["Открой Заметки", "И найди отчёт"])
        XCTAssertNotEqual(live.job, first.id)
        XCTAssertTrue(mic.cancelled.isEmpty)
    }

    func testProvisionalBrakeCanRevokeButCannotCreateActions() async throws {
        let feed = LocalLiveDisplay(), mic = LiveFixtures()
        mic.next = "Отправь смету"
        let live = try await start(feed, mic)
        defer { live.stop() }
        mic.begin()
        mic.end()
        await wait { live.job != nil }
        let first = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        mic.next = "Нет, только подготовь"
        mic.begin()
        await wait { mic.turns.count == 2 && mic.turns.last?.runCalled == true }
        XCTAssertTrue(first.current)
        mic.turns.last?.emitTranscript("Не отправляй")
        XCTAssertFalse(first.current)
        XCTAssertEqual(mic.heard.count, 1)
        XCTAssertEqual(mic.cancelled, [first.id])
        mic.end()
        await wait { mic.heard.count == 2 }
        XCTAssertEqual(mic.heard.last?.2, "Отправь смету")
        XCTAssertEqual(mic.heard.last?.0, "Нет, только подготовь")
        mic.next = "Подожди"
        mic.begin()
        mic.end()
        await wait { live.phase == .listening }
        XCTAssertEqual(mic.heard.count, 2)
        XCTAssertTrue(live.active)
        mic.next = "Стоп"
        mic.begin()
        mic.end()
        await wait { !live.active }
        XCTAssertEqual(feed.stops, 1)
        XCTAssertEqual(mic.heard.count, 2)
    }

    func testReversedProviderCompletionsKeepInputOrderAndOriginalFrames() async throws {
        let mic = LiveFixtures(), feed = LocalLiveDisplay()
        var tasks = [HeldVoice]()
        let live = AgentLiveSession(ports: .init(microphone: { mic }, permission: { true },
            build: { _ in let task = HeldVoice(); tasks.append(task); return task },
            ready: { true }, submit: { mic.heard.append(($0, $1, $2)) },
            activity: { _ in }), screen: feed.screen())
        defer { live.stop() }
        live.start(usingMac: true)
        await wait { feed.sink != nil }
        let first = try feed.frame(0.05), second = try feed.frame(0.90)
        await feed.send(first)
        await wait { live.screen.state == .sharing }
        mic.begin()
        mic.end()
        await wait { tasks.first?.ended == true }
        await feed.send(second)
        mic.begin()
        mic.end()
        await wait { tasks.count == 2 && tasks.last?.ended == true }
        guard tasks.count == 2 else { return }
        tasks[1].finish("Вставь в поле")
        await wait { tasks[1].onTranscriptUpdate == nil }
        XCTAssertTrue(mic.heard.isEmpty)
        tasks[0].finish("Прочти сумму")
        await wait { live.job != nil }
        let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        XCTAssertEqual(mic.heard.first?.0, "Прочти сумму")
        XCTAssertTrue(try turn.source(display: nil, moment: .command).image === first.source.image)
        XCTAssertEqual(turn.takeAddition(), "Вставь в поле")
        XCTAssertTrue(try turn.source(display: nil, moment: .command).image === second.source.image)
        XCTAssertNil(turn.takeAddition())
    }

    func testClosingSharePurgesDelayedSpeechAndOldTurnReferences() async throws {
        let feed = LocalLiveDisplay(), mic = LiveFixtures()
        let live = try await start(feed, mic)
        defer { live.stop() }
        mic.begin()
        mic.end()
        await wait { live.job != nil }
        let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        let lease = try XCTUnwrap(turn.computer)
        mic.next = "И отправь"
        mic.begin()
        mic.end()
        await wait { turn.hasAddition }
        live.toggleScreen()
        XCTAssertTrue(lease.closed)
        XCTAssertFalse(turn.current)
        XCTAssertNil(turn.takeAddition())
        live.complete(turn.id)
        XCTAssertNil(live.job)
        XCTAssertEqual(mic.heard.count, 1)
        XCTAssertTrue(live.active)
    }
}

@MainActor
private final class HeldVoice: AgentRealtimeVoiceSessioning {
    var onTranscriptUpdate: ((String) -> Void)?
    var ended = false
    private var output: CheckedContinuation<StreamingSessionResult, Never>?
    func run() async -> StreamingSessionResult { await withCheckedContinuation { output = $0 } }
    func stop() async { ended = true }
    func finish(_ text: String) { output?.resume(returning: .transcript(text)); output = nil }
    func cancel() async { output?.resume(returning: .cancelled); output = nil }
}
