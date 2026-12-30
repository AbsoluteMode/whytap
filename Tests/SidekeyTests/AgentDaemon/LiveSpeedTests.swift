import XCTest
@testable import Sidekey

/// Typing into Chromium and Electron, Computer Use between requests, the
/// ticker and open steps.
// WHY: .project-docs/decisions/2026-12-28-agent-live-speed.md
@MainActor
final class LiveSpeedTests: XCTestCase {
    private func wait(_ ready: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<800 {
            if ready() { return }
            try? await Task.sleep(for: .milliseconds(3))
        }
        XCTFail("Expected Live transition", file: file, line: line)
    }

    private func code(_ error: Error?) -> String? {
        if case .issue(let code, _)? = error as? AgentWorkError { return code }
        return error.map { "\($0)" }
    }

    // MARK: Typing

    func testReviewQuestionCannotBeMistakenForARequestForInformation() {
        for message in ["Отправить «Привет» в новом чате?", "Написал. Отправляю?", "Открыл канал, опубликовать?",
                        "Могу отправить?", "Всё готово.\n**Отправим?**", "Would you like me to send it?",
                        "Send this?", "I wrote it. Shall I send it?", "Do you want me to publish this?"] {
            XCTAssertTrue(LiveMacTask.unboundQuestion(message), message)
        }
        for message in ["Кому отправить?", "Куда отправить «Привет»?", "Написать «Отправить?»",
                        "Отправить кому?", "Отправить в чат или на почту?", "Send to Alex or Sam?",
                        "Who should I send this to?", "How do you publish this?", "What should I send?", "Send it."] {
            XCTAssertFalse(LiveMacTask.unboundQuestion(message), message)
        }
    }

    /// A field that takes keys. `accepts` false is an editor that ignores
    /// them, as Discord ignores an Accessibility write.
    private final class Field {
        var value: String
        var caret: NSRange
        var accepts = true
        var focused = true
        var delay = 0
        var posts = [String]()
        var waited = [Int]()
        var afterPost: (() -> Void)?
        private var waiting = [(Int, String)]()

        init(_ value: String = "", caret: NSRange? = nil) {
            self.value = value
            self.caret = caret ?? NSRange(location: (value as NSString).length, length: 0)
        }

        func enter(_ text: String) async throws {
            let start = value, selection = caret
            try await LiveMacTyping.enter(text, into: start, selection: selection, ready: { self.focused },
                read: { self.value }, post: { chunk in
                    self.posts.append(chunk)
                    if self.accepts { self.waiting.append((self.delay, chunk)); self.settle(0) }
                    self.afterPost?()
                    return true
                }, pause: { self.waited.append($0); self.settle($0) })
        }

        private func settle(_ passed: Int) {
            waiting = waiting.map { ($0.0 - passed, $0.1) }
            while let next = waiting.first, next.0 <= 0 {
                waiting.removeFirst()
                if LiveMacTyping.plain(value).isEmpty { value = ""; caret = .init(location: 0, length: 0) }
                value = (value as NSString).replacingCharacters(in: caret, with: next.1)
                caret = .init(location: caret.location + (next.1 as NSString).length, length: 0)
            }
        }
    }

    func testTypingChecksTheFieldInsteadOfTrustingTheRequest() async throws {
        let field = Field()
        try await field.enter("Привет 🐳")
        XCTAssertEqual(field.value, "Привет 🐳")
        XCTAssertEqual(field.posts.count, 1)
        XCTAssertTrue(field.waited.isEmpty, "A field that already shows the text costs no waiting")

        let slow = Field()
        slow.delay = 60
        try await slow.enter("Привет")
        XCTAssertEqual(slow.value, "Привет")
        XCTAssertEqual(slow.waited, [16, 32, 65])

        let deaf = Field()
        deaf.accepts = false
        let long = String(repeating: "Длинное сообщение. ", count: 12)
        do { try await deaf.enter(long); XCTFail("Nothing appeared in the field") }
        catch { XCTAssertEqual(code(error), "unconfirmed") }
        XCTAssertEqual(deaf.posts.count, 1, "The first characters decide whether the rest is typed")
        XCTAssertEqual(deaf.waited.reduce(0, +), LiveMacTyping.checks.reduce(0, +))
    }

    func testTypingKeepsTheRestOfADraftAndLongTextInOrder() async throws {
        let draft = Field("до  после", caret: .init(location: 3, length: 0))
        try await draft.enter("сейчас")
        XCTAssertEqual(draft.value, "до сейчас после")
        let selected = Field("сумма 100 ₽", caret: .init(location: 6, length: 3))
        try await selected.enter("700")
        XCTAssertEqual(selected.value, "сумма 700 ₽")
        let long = (1...40).map { "Строка \($0)." }.joined(separator: "\n")
        let field = Field()
        try await field.enter(long)
        XCTAssertEqual(field.value, long)
        XCTAssertGreaterThan(field.posts.count, 5)
        XCTAssertEqual(field.posts.joined(), long)
        XCTAssertTrue(field.posts.allSatisfy { $0.utf16.count <= 32 })
    }

    func testTypingToleratesOnlyInvisibleMarksAndAPlaceholder() async throws {
        for empty in ["\u{feff}", "\n", "\u{200b}\n"] {
            let field = Field(empty)
            try await field.enter("ok")
            XCTAssertEqual(LiveMacTyping.plain(field.value), "ok")
        }
        // A hint reported as the value disappears with the first character.
        let hint = Field("Написать @саша", caret: .init(location: 0, length: 0))
        hint.afterPost = { hint.value = "привет" }
        try await hint.enter("привет")
        XCTAssertEqual(LiveMacTyping.plain("a\u{00a0}b\r\n"), "a b")
        // One changed or missing character is not a match.
        let wrong = Field()
        wrong.afterPost = { wrong.value = "Привет" }
        do { try await wrong.enter("привет"); XCTFail("A corrected word is not the requested text") }
        catch { XCTAssertEqual(code(error), "unconfirmed") }
    }

    func testTypingStopsWhenTheFieldLosesTheFocus() async throws {
        let before = Field()
        before.focused = false
        do { try await before.enter("секрет"); XCTFail("No focus") }
        catch { XCTAssertEqual(code(error), code(AgentMacAccess.changed)) }
        XCTAssertTrue(before.posts.isEmpty)
        // After the first keys nobody can promise that nothing happened.
        let during = Field()
        during.afterPost = { during.focused = false }
        do { try await during.enter(String(repeating: "текст ", count: 20)); XCTFail("Focus moved") }
        catch { XCTAssertEqual(code(error), "unconfirmed") }
        XCTAssertEqual(during.posts.count, 1)
        do { try await Field().enter("\nстрока"); XCTFail("Not typed by keys") }
        catch { XCTAssertEqual(code(error), "unsupported_text") }
    }

    func testASubmissionIsOneCommandAndCannotBeForged() throws {
        func parse(_ arguments: [String: Any]) -> NativeAgentToolCall {
            LiveMacCommand.normalize(.init(id: "1", name: "text_pc", arguments: arguments))
        }
        func sent(_ call: NativeAgentToolCall) throws -> [String: Any] {
            XCTAssertEqual(NativeAgentAppControl.operation(of: call)?.name, "whytap_mac_action")
            return try XCTUnwrap(call.arguments["arguments"] as? [String: Any])
        }
        let plain = parse(["text": "Привет", "submit": "none"])
        XCTAssertEqual(try sent(plain)["action"] as? String, "text_pc")
        XCTAssertNil(try sent(plain)["enter"])
        XCTAssertNil(plain.macIntent)
        for (word, intent) in [("send", LiveMacIntent.send), ("publish", .publish)] {
            let call = parse(["text": "Привет", "submit": word])
            XCTAssertEqual(try sent(call)["enter"] as? Bool, true)
            XCTAssertEqual(call.macIntent, intent)
        }
        for bad: [String: Any] in [["text": "Привет", "enter": true], ["text": "Привет", "submit": "navigate"],
                                   ["text": "Привет", "submit": true], ["text": "Привет", "submit": "none", "enter": true],
                                   ["submit": "send"]] {
            XCTAssertEqual(parse(bad).name, "text_pc", "\(bad)")
        }
        // Return after typing always submits, whatever the field looks like.
        XCTAssertEqual(LiveMacIntent.decision(action: "text_pc", intent: nil, target: nil), .send)
        XCTAssertEqual(LiveMacIntent.decision(action: "text_pc", intent: .publish, target: nil), .publish)
    }

    func testTerminalFillFlagOnlyAppliesToTheCheckedDraftTool() throws {
        func fill(_ value: Any) -> NativeAgentToolCall {
            LiveMacCommand.normalize(.init(id: "fill", name: "fill_field", arguments: [
                "text": "Hello", "x": 500, "y": 500, "finish_when_verified": value
            ]))
        }
        let draft = fill(true)
        XCTAssertTrue(draft.finishAfterFill)
        XCTAssertEqual(draft.name, NativeAgentAppControl.toolName)
        let args = try XCTUnwrap(draft.arguments["arguments"] as? [String: Any])
        XCTAssertEqual(Set(args.keys), ["action", "x", "y", "text"])
        XCTAssertFalse(fill(false).finishAfterFill)
        for bad: Any in [1, "true", NSNull()] {
            XCTAssertFalse(fill(bad).finishAfterFill)
            XCTAssertEqual(fill(bad).name, "fill_field")
        }
        let send = LiveMacCommand.normalize(.init(id: "send", name: "text_pc", arguments: [
            "text": "Hello", "submit": "send", "finish_when_verified": true
        ]))
        XCTAssertFalse(send.finishAfterFill)
        XCTAssertEqual(send.name, "text_pc")
    }

    func testMessageCoordinatesAndQuestionAreReviewMetadataOnly() throws {
        let base: [String: Any] = ["text": "Actual text", "submit": "send", "question": "Send to Alex?"]
        func parse(_ extras: [String: Any]) -> NativeAgentToolCall {
            LiveMacCommand.normalize(.init(id: "call", name: "text_pc", arguments: base.merging(extras) { _, b in b }))
        }
        for bad: [String: Any] in [["x": -1, "y": 3], ["x": 500], ["y": 100], ["x": 3, "y": 1000],
                                  ["x": 3.7, "y": 5], ["x": true, "y": 5], ["x": 5, "y": "5"],
                                  ["submit": "none", "x": 15, "y": 20], ["enter": false], ["question": true]] {
            XCTAssertEqual(parse(bad).name, "text_pc", "\(bad)")
        }
        XCTAssertNil(parse(["x": -1, "y": -1]).macField)
        let pending = parse(["x": 10, "y": 999])
        XCTAssertEqual(pending.macField?.x, 10)
        XCTAssertEqual(pending.macField?.y, 999)
        XCTAssertEqual(pending.macQuestion, "Send to Alex?")
        let input = try XCTUnwrap(pending.arguments["arguments"] as? [String: Any])
        XCTAssertEqual(Set(input.keys), ["action", "text", "enter"])
        XCTAssertEqual(input["text"] as? String, "Actual text")
        let press = LiveMacCommand.normalize(.init(id: "native", name: "whytap", arguments: [
            "operation": "whytap_mac_action",
            "arguments": #"{"id":"send","action":"press","intent":"send","question":"Send it?"}"#
        ]))
        XCTAssertEqual(press.macQuestion, "Send it?")
        XCTAssertEqual(press.arguments["arguments"] as? [String: String],
                       ["id": "send", "action": "press", "intent": "send"])
    }

    // MARK: Computer Use between requests

    private let editor = AgentMacAccess.App(pid: 500, bundle: "test.fixture", name: "Editor")

    /// A finished task that used the screen, with the key still down.
    private func used(_ mic: LiveFixtures, _ feed: LocalLiveDisplay, stays: Bool = true) async throws -> AgentLiveSession {
        mic.automatic = true
        feed.route = .init(model: "fixture")
        let live = mic.session(screen: feed.screen())
        live.screen.foreground = { self.editor }
        // The first take of a hold is built when the microphone opens.
        mic.next = "Нажми на кнопку"
        live.beginHold()
        await wait { live.phase == .listening }
        try await say("Нажми на кнопку", mic, live)
        let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        try turn.enterComputer(app: editor, stays: stays)
        await wait { feed.sink != nil }
        await feed.send(try feed.frame(0.3))
        await wait { live.screen.state == .sharing }
        live.complete(try XCTUnwrap(live.job))
        return live
    }

    private func say(_ words: String, _ mic: LiveFixtures, _ live: AgentLiveSession) async throws {
        let count = mic.heard.count
        mic.next = words
        mic.begin()
        mic.end()
        await wait { mic.heard.count == count + 1 }
        XCTAssertEqual(mic.heard.last?.0, words)
    }

    func testComputerUseStaysForFollowUpsInOneHoldAndEndsWithIt() async throws {
        let mic = LiveFixtures(), feed = LocalLiveDisplay()
        let live = try await used(mic, feed)
        defer { live.stop() }
        XCTAssertTrue(live.usingMac)
        XCTAssertEqual(live.phase, .listening)
        try await say("Теперь следующую", mic, live)
        let next = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        XCTAssertTrue(next.usingMac, "The follow-up starts with the view, without asking for it")
        XCTAssertNoThrow(try next.latestFrame())
        live.complete(next.id)
        live.endHold()
        await wait { !live.active }
        XCTAssertNil(mic.output, "The microphone closes with the key")
        XCTAssertEqual(live.phase, .off)
        XCTAssertEqual(feed.stops, 1, "So does the screen")
        mic.next = "И ещё одну"
        live.beginHold()
        await wait { live.phase == .listening }
        try await say("И ещё одну", mic, live)
        XCTAssertFalse(try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job))).usingMac)
        XCTAssertEqual(feed.starts, 1, "A new hold does not open it on its own")
    }

    func testAPictureAloneDoesNotKeepTheScreenOpen() async throws {
        let mic = LiveFixtures(), feed = LocalLiveDisplay()
        let live = try await used(mic, feed, stays: false)
        defer { live.stop() }
        XCTAssertFalse(live.usingMac)
        XCTAssertEqual(feed.stops, 1)
        XCTAssertEqual(live.phase, .listening)
        for words in ["Сделай скриншот", "Пожалуйста, сделай снимок экрана", "Take a screenshot of it"] {
            XCTAssertTrue(LiveComputerUse.onlyShot("User request:\n" + words), words)
            XCTAssertTrue(LiveComputerUse.direct("User request:\n" + words), words)
        }
        for words in ["Нажми на скриншот", "Посмотри на экран", "Прокрути вниз"] {
            XCTAssertFalse(LiveComputerUse.onlyShot("User request:\n" + words), words)
        }
    }

    func testSilenceEndsComputerUseAndANewPhraseRestartsTheTime() async throws {
        let mic = LiveFixtures(), feed = LocalLiveDisplay()
        mic.silence = .milliseconds(250)
        let live = try await used(mic, feed)
        defer { live.stop() }
        try await Task.sleep(for: .milliseconds(150))
        try await say("Ещё раз", mic, live)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(live.usingMac, "A running task is not silence")
        live.complete(try XCTUnwrap(live.job))
        await wait { !live.usingMac }
        XCTAssertEqual(feed.stops, 1)
        XCTAssertEqual(live.phase, .listening, "The held key keeps listening")
        XCTAssertNotNil(mic.output)
        try await say("Сколько времени?", mic, live)
        XCTAssertFalse(try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job))).usingMac)
    }

    func testReleasingTheKeyLetsTheTaskFinishAndThenClosesTheScreen() async throws {
        let mic = LiveFixtures(), feed = LocalLiveDisplay()
        let live = try await used(mic, feed)
        defer { live.stop() }
        try await say("Теперь следующую", mic, live)
        let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        live.endHold()
        await wait { mic.output == nil && live.phase == .working }
        XCTAssertTrue(live.active, "The Agent finishes what it was asked to do")
        XCTAssertTrue(turn.usingMac)
        XCTAssertNoThrow(try turn.latestFrame())
        XCTAssertEqual(feed.stops, 0)
        live.complete(turn.id)
        await wait { !live.active }
        XCTAssertEqual(live.phase, .off)
        XCTAssertEqual(feed.stops, 1)
        XCTAssertEqual(mic.activity.last, false)
    }

    func testAnotherAppEndsComputerUseButKeepsThePhraseBeingSpoken() async throws {
        let other = AgentMacAccess.App(pid: 777, bundle: "test.other", name: "Other")
        for speaking in [false, true] {
            let mic = LiveFixtures(), feed = LocalLiveDisplay()
            let live = try await used(mic, feed)
            defer { live.stop() }
            if speaking {
                mic.next = "Что здесь написано?"
                mic.begin()
                await wait { live.phase == .hearing }
            }
            live.screen.foreground = { other }
            live.frontAppChanged()
            XCTAssertEqual(live.usingMac, speaking)
            if speaking {
                mic.end()
                await wait { mic.heard.count == 2 }
                XCTAssertEqual(mic.heard.last?.0, "Что здесь написано?")
            } else {
                XCTAssertEqual(live.phase, .listening)
                try await say("Что здесь написано?", mic, live)
            }
            let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
            XCTAssertFalse(turn.usingMac, "The new app needs its own request for the screen")
            XCTAssertEqual(turn.commandApp, other)
            XCTAssertEqual(feed.stops, 1)
        }
    }

    func testAnAppOpenedByTheAgentBelongsToTheTask() async throws {
        let mic = LiveFixtures(), feed = LocalLiveDisplay()
        let live = try await used(mic, feed)
        defer { live.stop() }
        try await say("Открой Заметки", mic, live)
        let notes = AgentMacAccess.App(pid: 888, bundle: "test.notes", name: "Notes")
        let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        live.screen.foreground = { notes }
        live.frontAppChanged()
        turn.follow(notes)
        live.complete(turn.id)
        XCTAssertTrue(live.usingMac)
        XCTAssertEqual(feed.stops, 0)
    }

    func testTheWordStopEndsComputerUse() async throws {
        let mic = LiveFixtures(), feed = LocalLiveDisplay()
        let live = try await used(mic, feed)
        defer { live.stop() }
        mic.next = "Стоп"
        mic.begin()
        mic.end()
        await wait { !live.active }
        XCTAssertEqual(feed.stops, 1)
        XCTAssertEqual(mic.heard.count, 1, "«Стоп» is not a request")
    }

    func testSecureInputOrARevokedPermissionClosesTheWaitingScreenAndKeepsTheWords() async throws {
        let mic = LiveFixtures(), feed = LocalLiveDisplay()
        let live = try await used(mic, feed)
        defer { live.stop() }
        mic.next = "Что дальше?"
        mic.begin()
        await wait { live.phase == .hearing }
        feed.secure = true
        mic.end()
        await wait { mic.heard.count == 2 }
        XCTAssertEqual(mic.heard.last?.0, "Что дальше?")
        XCTAssertEqual(feed.stops, 1)
        XCTAssertFalse(live.usingMac)
    }

    // MARK: Ticker

    func testTickerShowsOnlyTheCurrentPhraseAndEmptiesWithTheAnswer() async throws {
        let mic = LiveFixtures()
        let live = mic.session()
        defer { live.stop() }
        mic.next = "Открой настройки"
        live.beginHold()
        await wait { live.phase == .listening }
        try await say("Открой настройки", mic, live)
        XCTAssertEqual(live.partial, "Открой настройки")
        mic.next = "и покажи клавиши"
        mic.begin()
        await wait { live.phase == .hearing && mic.turns.last?.onTranscriptUpdate != nil }
        XCTAssertEqual(live.partial, "Открой настройки", "The old words stay until new ones exist")
        mic.turns.last?.onTranscriptUpdate?("и покажи")
        XCTAssertEqual(live.partial, "и покажи")
        mic.end()
        let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        await wait { turn.hasAddition }
        XCTAssertEqual(live.partial, "и покажи клавиши")
        live.complete(turn.id)
        XCTAssertEqual(mic.heard.last?.0, "и покажи клавиши")
        XCTAssertEqual(live.partial, "и покажи клавиши", "A queued request is the current one")
        live.complete(try XCTUnwrap(live.job))
        XCTAssertEqual(live.partial, "")
    }

    // MARK: Words said while a reply is on its way

    func testWordsThatBeganBeforeTheReplyAreMarkedForOneRequestOnly() async throws {
        for finishesLate in [false, true] {
            let mic = LiveFixtures()
            let live = mic.session()
            defer { live.stop() }
            mic.next = "Посмотри на экран и придумай название"
            live.beginHold()
            await wait { live.phase == .listening }
            try await say(mic.next, mic, live)
            let first = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
            XCTAssertEqual(first.keyLine, LiveSilence.held)
            mic.next = "Выделенный текст на экране."
            mic.begin()
            await wait { live.workingWhileListening }
            if finishesLate {
                live.complete(first.id)
                mic.end()
            } else {
                mic.end()
                await wait { first.hasAddition }
                live.complete(first.id)
            }
            await wait { mic.heard.count == 2 }
            XCTAssertEqual(mic.heard.last?.0, "Выделенный текст на экране.")
            let second = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
            XCTAssertEqual(second.keyLine, LiveSilence.overlaps + LiveSilence.held)
            if finishesLate {
                mic.next = "и цвет"
                mic.begin()
                mic.end()
                await wait { second.hasAddition }
                XCTAssertEqual(second.takeAddition(), "и цвет")
                XCTAssertEqual(second.keyLine, LiveSilence.held, "Newer words need an answer")
            }
            live.complete(second.id, silence: .aside)
            try await say("А для кнопки?", mic, live)
            let third = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
            XCTAssertEqual(third.keyLine, LiveSilence.held, "Words after the reply are an ordinary request")
        }
    }

    func testSilenceIsNotAReplyThatLaterWordsCouldRepeat() async throws {
        let mic = LiveFixtures()
        let live = mic.session()
        defer { live.stop() }
        mic.next = "Нажми на вот эту"
        live.beginHold()
        await wait { live.phase == .listening }
        try await say(mic.next, mic, live)
        let first = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        mic.next = "синюю кнопку"
        mic.begin()
        mic.end()
        await wait { first.hasAddition }
        live.complete(first.id, silence: .unfinished)
        await wait { mic.heard.count == 2 }
        XCTAssertEqual(AgentLiveTurn(live, job: try XCTUnwrap(live.job))?.keyLine, LiveSilence.held)
    }

    // WHY: .project-docs/decisions/2026-12-30-agent-hears-the-user-out.md
    func testAReadyAnswerWaitsForWordsButNotForNoiseOrALongTalk() async throws {
        let mic = LiveFixtures()
        mic.patience = .milliseconds(300)
        let live = mic.session()
        defer { live.stop() }
        mic.next = "Найди велосипед"
        live.beginHold()
        await wait { live.phase == .listening }
        XCTAssertFalse(live.keepsHold, "Nothing was said yet")
        try await say(mic.next, mic, live)
        XCTAssertTrue(live.keepsHold)
        let turn = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        let silent = try await turn.hearOut()
        XCTAssertFalse(silent, "A quiet user gets the answer at once")
        mic.next = "горный"
        mic.begin()
        await wait { live.workingWhileListening }
        let start = ContinuousClock.now
        let long = try await turn.hearOut()
        XCTAssertFalse(long, "The limit counts from the first ready answer")
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
        mic.end()
        await wait { turn.hasAddition }
        let late = try await turn.hearOut()
        XCTAssertFalse(late, "One request waits once")
        XCTAssertEqual(turn.takeAddition(), "горный")
        live.endHold()
        XCTAssertFalse(live.keepsHold)
        XCTAssertEqual(live.inputEnd, .keyUp)
    }

    // MARK: Results

    func testACancelledStepIsOpenUntilALaterActionSucceeds() {
        let receipt = AgentActionReceipt()
        receipt.record(success: false, action: false, skipped: true)
        XCTAssertFalse(receipt.confirmed)
        receipt.record(success: true, action: false)
        XCTAssertFalse(receipt.confirmed, "Reading the page does not finish the click")
        receipt.record(success: true, action: true)
        XCTAssertTrue(receipt.confirmed)
        receipt.record(success: false, action: false, skipped: true)
        XCTAssertFalse(receipt.confirmed)
        receipt.record(success: true, action: true)
        XCTAssertTrue(receipt.confirmed)
        // A result that could not be verified is still a failure.
        receipt.record(success: false, action: false)
        receipt.record(success: true, action: true)
        XCTAssertFalse(receipt.confirmed)
    }
}
