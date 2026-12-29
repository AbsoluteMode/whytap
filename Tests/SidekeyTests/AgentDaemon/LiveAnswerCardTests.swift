import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class LiveAnswerCardTests: XCTestCase {
    @discardableResult
    private func answer(_ text: String, in store: AskResponseStore, session: String = "a",
                        closing: Set<String> = [], local: Bool = false,
                        request: String? = nil, links: Bool = false) async throws -> LiveAnswerCard {
        let id = UUID().uuidString
        store.reset(keepingLiveCards: true)
        store.showTitle(request ?? "Question \(id)")
        await store.consume(AsyncStream { stream in
            stream.yield(.started(turnId: id, requestId: id, sessionId: session))
            stream.yield(.finalAnswer(text: text))
            if links { stream.yield(.blockComplete(.usefulActions(.init(items: [.copy(text: id, description: nil)])))) }
            stream.yield(.done(sources: []))
            stream.finish()
        })
        return try XCTUnwrap(store.saveLiveAnswer(session: session, closing: closing, local: local))
    }

    func testEachAnswerKeepsItsOwnRequestAcrossFollowUpsAndDismissal() async throws {
        let store = AskResponseStore()
        let question = "Сравни две версии отчёта и скажи, сколько заявок осталось после проверки за ноябрь." +
            "\nИсправление, за декабрь."
        let first = try await answer("Семь.", in: store, request: question, links: true)
        let second = try await answer("Two were duplicates.", in: store, request: "Why seven?")
        func view(_ content: AskResponseStore) -> AgentAnswerBodyView {
            AgentAnswerBodyView(store: content, usefulLinksSelectionState: .init(), contentMaxHeight: 220)
        }
        let flow = IslandAgentFlowStore(responseStore: store, agentProviderBrand: { nil })
        flow.liveHoldChanged(true)
        flow.liveTranscriptUpdated("Следующий вопрос")
        XCTAssertTrue(store.previousLiveCard === first)
        XCTAssertEqual(view(first.content).chatTitlePillText, "You")
        XCTAssertEqual(view(first.content).displayedRequest, question)
        XCTAssertEqual(view(store).chatTitlePillText, "You")
        XCTAssertEqual(view(store).displayedRequest, "Why seven?")
        store.dismissLiveCards([second.id])
        XCTAssertEqual(view(store).displayedRequest, question)
        XCTAssertEqual(store.streamingText, "Семь.")
        store.reset()
        XCTAssertNil(view(store).displayedRequest)
    }

    // WHY: .project-docs/decisions/2026-12-28-agent-live-speed.md
    func testANewAnswerReplacesPlainTextAndNeverBringsAnOlderCardBack() async throws {
        let store = AskResponseStore()
        // The trace: a mode notice outlived five answers because the model
        // closed the newer card each time.
        try await answer("Режим Computer Use включён.", in: store)
        var last = try await answer("Чат открыт.", in: store)
        XCTAssertEqual(store.liveCards.map(\.id), [last.id])
        for text in ["Вижу список.", "Нашёл чат.", "Поле пустое."] {
            last = try await answer(text, in: store, closing: [last.id])
            XCTAssertEqual(store.liveCards.map(\.id), [last.id], text)
        }
        // Links, drafts and opened cards stay beside one next answer.
        let draft = try await answer("Черновик", in: store, links: true)
        let reply = try await answer("Готово.", in: store)
        XCTAssertEqual(store.visibleLiveCards.map(\.id), [draft.id, reply.id])
        XCTAssertEqual(draft.turnsAgo, 1)
        let after = try await answer("Ещё ответ.", in: store)
        XCTAssertEqual(store.visibleLiveCards.map(\.id), [after.id])
        after.noteInteraction()
        let next = try await answer("Следующий.", in: store)
        XCTAssertEqual(store.visibleLiveCards.map(\.id), [after.id, next.id])
        let final = try await answer("Последний.", in: store, closing: [next.id])
        XCTAssertEqual(store.visibleLiveCards.map(\.id), [final.id])
    }

    func testCorrectionRetiresTheSupersededAnswerWhenTheReplacementIsReady() async throws {
        let store = AskResponseStore()
        let reference = try await answer("Цена за месяц.", in: store, request: "Сколько это стоит?", links: true)
        let question = "А у тебя есть доступ к моему гиту?"
        let first = try await answer("Доступ не проверял.", in: store, request: question)
        let correction = "Так а я же у тебя спрашиваю: есть у тебя доступ к моему гиту? А ты говоришь: «Я не проверял»."
        store.reset(keepingLiveCards: true)
        store.showTitle(correction)
        XCTAssertEqual(store.visibleLiveCards.map(\.id), [reference.id, first.id])
        first.noteInteraction()
        let replacement = try await answer("Проверил доступ.", in: store, request: correction)
        XCTAssertEqual(store.liveCards.map(\.id), [replacement.id], "A restated question replaces even an opened answer")
        XCTAssertEqual(store.chatTitle, correction)
        replacement.noteInteraction()
        let latest = try await answer("Перепроверил.", in: store, request: correction)
        XCTAssertEqual(store.liveCards.map(\.id), [latest.id])
        latest.noteInteraction()
        let comparison = try await answer("Обе версии.", in: store, request: "Сравни эти ответы. " + correction)
        XCTAssertEqual(store.liveCards.map(\.id), [latest.id, comparison.id])
    }

    func testVoiceDismissalNamesRepliesAndDoesNotGuessAnAppTarget() {
        let ids = ["top", "bottom"]
        XCTAssertEqual(LiveCardDismissal("Скрой оба ответа.")?.ids(in: ids), Set(ids))
        XCTAssertEqual(LiveCardDismissal("Закрой верхнюю карточку.")?.ids(in: ids), ["top"])
        XCTAssertEqual(LiveCardDismissal("Убери второй ответ.")?.ids(in: ["single"]), [])
        XCTAssertEqual(LiveCardDismissal("Dismiss the last card")?.ids(in: ids), ["bottom"])
        for phrase in ["Закрой первое окно", "Убери первый ответ и закрой чат",
                       "Напиши: закрой оба ответа", "Не закрывай карточки", "Close the first tab"] {
            XCTAssertNil(LiveCardDismissal(phrase))
        }
    }

    func testVerifiedActionLeavesThePreviousAnswerWithoutAddingACard() async throws {
        let store = AskResponseStore()
        let first = try await answer("Да, я тут.", in: store)
        store.reset(keepingLiveCards: true)
        store.showTitle("Открой настройки")
        await store.consume(AsyncStream { stream in
            stream.yield(.started(turnId: "next", requestId: "q", sessionId: "a"))
            stream.yield(.actionCompleted)
            stream.yield(.done(sources: []))
            stream.finish()
        })
        let view = AgentAnswerBodyView(store: store, usefulLinksSelectionState: UsefulLinksSelectionState(),
                                       contentMaxHeight: 240)
        XCTAssertTrue(view.chatTitlePillText.isEmpty)
        XCTAssertFalse(store.showsPendingAnswer)
        XCTAssertNil(view.displayedRequest)
        XCTAssertTrue(store.previousLiveCard === first)
        XCTAssertEqual(first.content.streamingText, "Да, я тут.")
        XCTAssertEqual(store.chatTitle, "Открой настройки")
        XCTAssertTrue(store.streamingText.isEmpty)
        XCTAssertNil(store.saveLiveAnswer(session: "a", closing: []))
        XCTAssertEqual(first.turnsAgo, 1)
        XCTAssertEqual(store.liveCards.map { $0.id }, [first.id])
        XCTAssertNil(store.saveLiveAnswer(session: "a", closing: []))
        XCTAssertTrue(store.liveCards.isEmpty, "Plain text does not outlive a second action")
    }

    func testThirdReplyReachesTheScreenWithoutClosingEitherCardOrMicrophone() async throws {
        let store = AskResponseStore()
        let flow = IslandAgentFlowStore(responseStore: store, agentProviderBrand: { nil })
        flow.liveHoldChanged(true)
        let first = try await answer("Уточни адрес.", in: store, links: true)
        let second = try await answer("Поле не в фокусе.", in: store, request: "Что произошло?", links: true)
        store.reset(keepingLiveCards: true)
        store.showTitle("Алло!")
        await store.consume(AsyncStream { sink in
            sink.yield(.started(turnId: "third", requestId: "q", sessionId: "a"))
            sink.yield(.toolExecuting(tool: "whytap", label: "Clicked · 1159, 191 pt"))
            sink.finish()
        })
        flow.refreshFromResponseStore()
        XCTAssertFalse(store.showsPendingAnswer)
        XCTAssertEqual(store.visibleLiveCards.map(\.id), [first.id, second.id])
        XCTAssertTrue(store.isVisibleSnapshot(first))
        XCTAssertTrue(store.isVisibleSnapshot(second))
        XCTAssertTrue(flow.activityLabel.isEmpty)
        XCTAssertTrue(flow.answerPanelVisible)
        await store.consume(AsyncStream { sink in
            sink.yield(.answerPreview(text: "Да, я здесь."))
            sink.yield(.finalAnswer(text: "Да, я здесь."))
            sink.yield(.done(sources: []))
            sink.finish()
        })
        XCTAssertTrue(store.showsPendingAnswer)
        XCTAssertFalse(store.isVisibleSnapshot(first))
        XCTAssertTrue(store.isVisibleSnapshot(second))
        XCTAssertEqual(store.visibleLiveCards.map(\.id), [second.id])
        let third = try XCTUnwrap(store.saveLiveAnswer(session: "a", closing: []))
        flow.liveTranscriptUpdated("Ещё вопрос")
        flow.refreshFromResponseStore()
        XCTAssertEqual(store.visibleLiveCards.map(\.id), [second.id, third.id])
        XCTAssertEqual(third.content.streamingText, "Да, я здесь.")
        XCTAssertEqual(third.content.chatTitle, "Алло!")
        XCTAssertEqual(flow.wing, .recording(transcript: "Ещё вопрос"))
        XCTAssertFalse(flow.answerControlsActive)
    }

    func testCompletedChecklistReplacesToolFeedbackAndRemainsWithItsRequest() async throws {
        let store = AskResponseStore()
        let prior = try await answer("A previous answer", in: store)
        store.reset(keepingLiveCards: true)
        store.showTitle("Закрой вкладки")
        let steps = [AgentTaskStep(title: "Закрыть вкладку с ценами", state: .done),
                     AgentTaskStep(title: "Закрыть вкладку сайта", state: .done)]
        await store.consume(AsyncStream { sink in
            sink.yield(.started(turnId: "close", requestId: "q", sessionId: "a"))
            sink.yield(.taskSteps(steps))
            sink.yield(.toolExecuting(tool: "whytap", label: "Reading window controls"))
            sink.yield(.actionCompleted)
            sink.yield(.done(sources: []))
            sink.finish()
        })
        let card = try XCTUnwrap(store.saveLiveAnswer(session: "a", closing: []))
        XCTAssertEqual(prior.turnsAgo, 0)
        XCTAssertEqual(card.content.taskSteps, steps)
        XCTAssertEqual(card.content.chatTitle, "Закрой вкладки")
        XCTAssertTrue(card.content.streamingText.isEmpty)
        XCTAssertEqual(store.visibleLiveCards.map(\.id), [card.id])
    }

    func testSilentCompletionDismissesOnlyTheRequestedSnapshotAndTheNextReplyAppears() async throws {
        let store = AskResponseStore()
        let first = try await answer("First", in: store, links: true)
        let second = try await answer("Second", in: store, links: true)
        store.reset(keepingLiveCards: true)
        await store.consume(AsyncStream { sink in
            sink.yield(.started(turnId: "action", requestId: "q", sessionId: "a"))
            sink.yield(.actionCompleted)
            sink.yield(.done(sources: []))
            sink.finish()
        })
        XCTAssertNil(store.saveLiveAnswer(session: "a", closing: [first.id]))
        XCTAssertEqual(store.visibleLiveCards.map(\.id), [second.id])
        XCTAssertTrue(store.isVisibleSnapshot(second))
        XCTAssertTrue(store.actionCompleted)
        store.dismissLiveCards([second.id])
        XCTAssertTrue(store.visibleLiveCards.isEmpty)
        XCTAssertFalse(store.showsPendingAnswer)
        let third = try await answer("Still here", in: store)
        XCTAssertTrue(store.currentLiveCard === third)
        XCTAssertFalse(store.isVisibleSnapshot(third))
    }

    func testLocalShortcutsDoNotShiftTheModelHistory() async throws {
        let store = AskResponseStore()
        let first = try await answer("A reply", in: store, links: true)
        let local = try await answer("Local result", in: store, local: true)
        let refs = LiveCardContext(store.liveCards, session: "a").references
        XCTAssertTrue(refs.contains("\(first.id) kind=result replies_since=0"))
        XCTAssertTrue(refs.contains("\(local.id) kind=text local_only"))
        XCTAssertFalse(refs.contains("Local result"))
        try await answer("Another reply", in: store)
        XCTAssertNil(local.turnsAgo)
    }

    func testFastAnswerDuringApprovalFeedbackSavesOnlyCompletedContent() async throws {
        let store = AskResponseStore()
        try await answer("First", in: store, links: true)
        store.reset(keepingLiveCards: true)
        await store.consume(AsyncStream { stream in
            stream.yield(.started(turnId: "turn", requestId: "req", sessionId: "a"))
            stream.yield(.permissionRequest(id: "p", toolName: "test", summary: "Allow?", inputJSON: "{}"))
            stream.yield(.finalAnswer(text: "Second"))
            stream.yield(.done(sources: []))
            stream.finish()
        }, onPermissionRequest: { store.respond(to: $0, allow: true) })
        let card = try XCTUnwrap(store.saveLiveAnswer(session: "a", closing: []))
        XCTAssertNil(store.pendingPermission)
        XCTAssertNotNil(store.displayedPermission)
        XCTAssertNil(store.currentLiveCard)
        XCTAssertNil(store.previousLiveCard)
        XCTAssertEqual(store.liveCards.count, 2)
        XCTAssertEqual(card.content.streamingText, "Second")
        XCTAssertNil(card.content.displayedPermission)
        XCTAssertTrue(card.content.liveCards.isEmpty)
        store.reset()
    }

    func testOnlyOfferedCardsCanBeClosedByASingleTerminalDecision() async throws {
        let store = AskResponseStore()
        let first = try await answer("Private body", in: store, links: true)
        let last = try await answer("Another private body", in: store)
        first.isVisible = { true }
        let context = LiveCardContext(store.liveCards, session: "a")
        XCTAssertFalse(context.references.contains("body"))
        XCTAssertFalse(context.references.contains("Question"))
        XCTAssertTrue(context.references.contains("visible=false"))
        XCTAssertTrue(LiveCardContext(store.liveCards, session: "different").references.isEmpty)
        func entry(_ id: String, _ needed: Any = false) -> [String: Any] { ["id": id, "still_needed": needed] }
        func terminal(_ review: Any) -> NativeAgentToolCall {
            .init(id: "test", name: "text_user", arguments: ["text": "Reply", "visible_cards": review])
        }
        let bad: [Any] = [[entry(last.id)], [entry(first.id), entry("unknown")], [entry(first.id), entry(first.id, true)],
                          [entry(first.id, "no")], [["id": first.id]], [first.id], first.id, 10]
        for value in bad {
            var calls = [terminal(value)]
            XCTAssertTrue(context.extract(from: &calls).isEmpty)
            XCTAssertEqual(calls[0].arguments as? [String: String], ["text": "Reply"])
        }
        let click = NativeAgentToolCall(id: "other", name: "left_click", arguments: ["visible_cards": [entry(first.id)]])
        var mixed = [terminal([entry(first.id)]), click]
        XCTAssertTrue(context.extract(from: &mixed).isEmpty)
        XCTAssertNotNil(mixed[1].arguments["visible_cards"])
        last.noteInteraction()
        var both = [terminal([entry(first.id), entry(last.id)])]
        XCTAssertEqual(context.extract(from: &both), [first.id: false], "Visibility is frozen at request time")
        both = [terminal([entry(first.id, true), entry(last.id)])]
        let shown = LiveCardContext(store.liveCards, session: "a")
        XCTAssertEqual(shown.extract(from: &both), [first.id: true, last.id: false])
        XCTAssertEqual(LiveMacCommand.normalize(both[0]).name, NativeAgentFinalAnswer.toolName)
    }

    // WHY: .project-docs/decisions/2026-12-29-agent-reviews-visible-answers.md
    func testTheAgentDecidesWhichEarlierAnswerStaysBesideItsReply() async throws {
        let store = AskResponseStore()
        // Plain text normally gives way. A decision keeps it for one reply,
        // from the first word of that reply.
        let car = try await answer("Машиной около 14 часов.", in: store)
        car.stillNeeded = true
        store.reset(keepingLiveCards: true)
        await store.consume(AsyncStream { stream in
            stream.yield(.finalAnswer(text: "Поездом 9 часов."))
            stream.finish()
        })
        XCTAssertEqual(store.visibleLiveCards.map(\.id), [car.id])
        let train = try await answer("Поездом 9 часов.", in: store)
        XCTAssertEqual(store.liveCards.map(\.id), [car.id, train.id])
        // The older card can be the useful one.
        train.stillNeeded = false
        let price = try await answer("Бензин около 9 000 ₽.", in: store, closing: [train.id])
        XCTAssertEqual(store.liveCards.map(\.id), [car.id, price.id])
        // Without a decision the usual rule returns: text gives way.
        car.stillNeeded = nil
        let next = try await answer("Напоминание готово.", in: store)
        XCTAssertEqual(store.liveCards.map(\.id), [next.id])
        // Even links and an opened card leave once they are no longer needed.
        let links = try await answer("Вот ссылки.", in: store, links: true)
        links.noteInteraction()
        links.stillNeeded = false
        let last = try await answer("Другая тема.", in: store, closing: [links.id])
        XCTAssertEqual(store.liveCards.map(\.id), [last.id])
    }

    func testClosingTheLastResultLeavesOnlyTheNewOneAndOldIdsCannotCloseNewResults() async throws {
        let store = AskResponseStore()
        let first = try await answer("Reference", in: store, links: true)
        let second = try await answer("Superseded", in: store, links: true)
        XCTAssertEqual(store.liveCards.map(\.id), [first.id, second.id])
        let third = try await answer("Revision", in: store, closing: [second.id], links: true)
        XCTAssertEqual(store.liveCards.map(\.id), [third.id])
        XCTAssertEqual(first.turnsAgo, 1)
        let fourth = try await answer("New result", in: store)
        XCTAssertEqual(store.liveCards.map(\.id), [third.id, fourth.id])
        store.dismissLiveCards([first.id])
        XCTAssertEqual(store.liveCards.map(\.id), [third.id, fourth.id])
        let other = try await answer("Separate", in: store, session: "b")
        XCTAssertEqual(store.liveCards.map(\.id), [other.id])
        store.dismissLiveCards([third.id, fourth.id])
        XCTAssertEqual(store.streamingText, "Separate")
        store.reset()
        XCTAssertTrue(store.liveCards.isEmpty)
        XCTAssertNil(store.chatTitle)
    }

    func testCopyOnlyTheSelectedAddressWhileAnotherAnswerIsVisible() async throws {
        let store = AskResponseStore()
        let first = try await answer("Адрес этого Mac: IPv4 `100.64.0.21`, IPv6 `2001:db8::21`.", in: store, request: "Какой у меня адрес?")
        first.noteInteraction()
        try await answer("Другой ответ", in: store, request: "Второй вопрос")
        let bridge = IslandHoverHitBridge()
        let view = IslandAgentAnswerPanelView(responseStore: store, linksSelection: .init(), panelWidth: 292)
            .environment(\.islandEdgeStyle, true)
            .environment(\.colorScheme, .dark)
            .environment(\.islandAnswerHitBridge, bridge)
            .transaction { $0.disablesAnimations = true }
        let host = NSHostingView(rootView: view)
        let window = NSPanel(contentRect: CGRect(x: -20000, y: -20000, width: 292, height: 440),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        for n in 0..<10 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(12))
            if n == 5 { window.setContentSize(host.fittingSize) }
        }
        let region = try XCTUnwrap(bridge.regionFrame(.agentAnswer, in: window))
        func fields(in view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField { return [field] }
            return view.subviews.flatMap { fields(in: $0) }
        }
        func selection(for field: NSTextField) throws -> AgentAnswerSelection {
            let rect = field.convert(field.bounds, to: nil)
            let point = NSPoint(x: rect.midX, y: rect.midY)
            XCTAssertNil(AgentAnswerSelection(at: point, in: window, region: nil))
            let selection = try XCTUnwrap(AgentAnswerSelection(at: point, in: window, region: region))
            field.selectText(nil)
            return selection
        }
        func shortcut(_ code: UInt16, _ character: String) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: character,
                                           charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
        }
        let copy = try shortcut(8, "с")
        let selectAll = try shortcut(0, "ф")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let all = fields(in: host)
        let field = try XCTUnwrap(all.first { $0.stringValue.contains("100.64.0.21") })
        let other = try XCTUnwrap(all.first { $0.stringValue == "Другой ответ" })
        let answer = try selection(for: field)
        let editor = try XCTUnwrap(answer.editor(in: window))
        let text = editor.string as NSString
        XCTAssertFalse(text.contains("Какой у меня"))
        let layout = try XCTUnwrap(editor.layoutManager)
        let container = try XCTUnwrap(editor.textContainer)
        let glyphs = layout.glyphRange(forCharacterRange: text.range(of: "db8"), actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let point = editor.convert(NSPoint(x: rect.midX + editor.textContainerOrigin.x,
                                           y: rect.midY + editor.textContainerOrigin.y), to: nil)
        for address in ["100.64.0.21", "2001:db8::21"] {
            let range = text.range(of: address)
            XCTAssertNotEqual(range.location, NSNotFound)
            editor.setSelectedRange(NSRange(location: range.location, length: 3))
            answer.selectInlineValue(in: window)
            XCTAssertEqual(editor.selectedRange(), range)
            XCTAssertTrue(answer.handle(copy, in: window, pasteboard: board))
            XCTAssertEqual(board.string(forType: .string), address)
            XCTAssertNil(board.data(forType: .rtf))
        }
        editor.setSelectedRange(text.range(of: "этого Mac"))
        XCTAssertTrue(answer.handle(copy, in: window, pasteboard: board))
        XCTAssertEqual(board.string(forType: .string), "этого Mac")
        let second = try selection(for: other)
        XCTAssertFalse(answer.handle(copy, in: window, pasteboard: board))
        XCTAssertEqual(board.string(forType: .string), "этого Mac")
        let editor2 = try XCTUnwrap(second.editor(in: window))
        editor2.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertFalse(second.handle(copy, in: window, pasteboard: board))
        XCTAssertTrue(second.handle(selectAll, in: window, pasteboard: board))
        XCTAssertTrue(second.handle(copy, in: window, pasteboard: board))
        XCTAssertEqual(board.string(forType: .string), "Другой ответ")

        // Exercise AppKit's double-click path inside this process. No event
        // is posted to the system or to the user's current application.
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
        let realClick = try XCTUnwrap(AgentAnswerSelection(at: point, in: window, region: region))
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 2, pressure: 1))
        }
        let down = try mouse(.leftMouseDown)
        window.postEvent(try mouse(.leftMouseUp), atStart: true)
        window.sendEvent(down)
        realClick.selectInlineValue(in: window)
        XCTAssertNotNil(AgentAnswerSelection(at: point, in: window, region: region))
        XCTAssertTrue(realClick.handle(copy, in: window, pasteboard: board))
        XCTAssertEqual(board.string(forType: .string), "2001:db8::21")
    }

    func testHoverAndFirstClickCloseOnlyTheTargetAnswer() async throws {
        let store = AskResponseStore()
        let top = try await answer("The first answer.", in: store, request: "Which files changed?")
        top.noteInteraction()
        let bottom = try await answer("Only the selected file.", in: store,
                                      request: "Could you explain what changed on the last line of that file?")
        let bridge = IslandHoverHitBridge()
        let view = IslandAgentAnswerPanelView(responseStore: store, linksSelection: .init(), panelWidth: 292)
            .environment(\.islandEdgeStyle, true)
            .environment(\.colorScheme, .dark)
            .environment(\.islandAnswerHitBridge, bridge)
            .transaction { $0.disablesAnimations = true }
        let room = IslandFrameLayout.answerCloseReach
        let host = NSHostingView(rootView: view.padding(.trailing, room))
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 292 + room, height: 440),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func settle() async throws {
            for _ in 0..<5 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(12))
            }
        }
        func regions(_ view: NSView) -> [CaseHoverRegion.Target] {
            if let region = view as? CaseHoverRegion.Target { return [region] }
            return view.subviews.flatMap { regions($0) }
        }
        func frame(_ card: LiveAnswerCard) -> CGRect? {
            bridge.targetFrame(.init(agentControl: card.content.closeButtonID), in: window)
        }
        try await settle()
        window.setContentSize(host.fittingSize)
        try await settle()
        for card in [bottom, top] {
            let surface = try XCTUnwrap(card.surface)
            let area = surface.convert(surface.bounds, to: nil)
            let region = try XCTUnwrap(regions(host).first {
                $0.bounds.width > 250 && $0.convert($0.bounds, to: nil).contains(CGPoint(x: area.midX, y: area.midY))
            })
            XCTAssertNil(frame(top))
            XCTAssertNil(frame(bottom))
            region.setHovered(true)
            try await settle()
            let target = try XCTUnwrap(frame(card))
            XCTAssertFalse(area.intersects(target), "The × stands outside the card")
            XCTAssertEqual(target.minX - area.maxX, AnswerCloseGeometry.gap, accuracy: 0.5)
            XCTAssertEqual(target.maxY, area.maxY, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(target.width, 22)
            // The card reports an exit while the pointer is still on its way.
            XCTAssertNil(bridge.routeAnswerClose(at: CGPoint(x: area.maxX + 3, y: target.minY - 40), in: window))
            region.setHovered(false)
            try await settle()
            XCTAssertEqual(frame(card), target, "The × must wait for the pointer")
            XCTAssertEqual(bridge.routeAnswerClose(at: CGPoint(x: target.midX, y: target.midY), in: window), target)
            XCTAssertNil(bridge.routeAnswerClose(at: CGPoint(x: target.minX + 1, y: target.minY + 1), in: window),
                         "Clicks beside the circle reach the app underneath")
            XCTAssertNil(frame(card === top ? bottom : top))
            if card === bottom, let path = ProcessInfo.processInfo.environment["WHYTAP_EDGE_RENDER_DIR"] {
                let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                let file = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("answer-hover.png")
                try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: file)
            }
            let point = CGPoint(x: target.midX, y: target.midY)
            XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: false, allowsAnswer: true))
            XCTAssertEqual(bridge.pressedID, .init(agentControl: card.content.closeButtonID))
            bridge.mouseUp(at: .zero, in: window, allowed: false, allowsAnswer: true)
            XCTAssertTrue(store.visibleLiveCards.contains { $0 === card })
            XCTAssertNil(bridge.routeAnswerClose(at: CGPoint(x: area.maxX + 200, y: area.midY), in: window))
            try await settle()
            XCTAssertNil(frame(card))
            region.setHovered(true)
            try await settle()
            bridge.clearAnswerClose()
            XCTAssertEqual(frame(card), target, "Revealing the control must not reflow the question")
            XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: false, allowsAnswer: true))
            bridge.mouseUp(at: point, in: window, allowed: false, allowsAnswer: true)
            XCTAssertFalse(store.visibleLiveCards.contains { $0 === card })
            XCTAssertNil(bridge.pressedID)
            if card === bottom {
                XCTAssertTrue(store.currentLiveCard === top)
                XCTAssertEqual(store.chatTitle, "Which files changed?")
            }
            try await settle()
        }
        XCTAssertTrue(store.liveCards.isEmpty)
        XCTAssertFalse(store.hasAnswerContent)
    }

    func testCloseCannotReachAReplacementStreamOrDecideAPermission() async throws {
        let store = AskResponseStore()
        let first = try await answer("Saved", in: store, links: true)
        let id = first.content.closeButtonID
        store.reset(keepingLiveCards: true)
        await store.consume(AsyncStream { stream in
            stream.yield(.summaryDelta(text: "New text"))
            stream.finish()
        })
        XCTAssertNil(store.standaloneCloseID)
        store.dismissAnswer(store.closeButtonID)
        XCTAssertEqual(store.streamingText, "New text")
        await store.consume(AsyncStream { stream in
            stream.yield(.permissionRequest(id: "p", toolName: "test", summary: "Allow?", inputJSON: "{}"))
            stream.finish()
        })
        store.dismissAnswer(id)
        store.dismissAnswer(store.closeButtonID)
        XCTAssertTrue(store.liveCards.first === first)
        XCTAssertEqual(store.actionablePermission?.id, "p")
        store.reset()
        await store.consume(AsyncStream { stream in
            stream.yield(.finalAnswer(text: "Typed answer"))
            stream.yield(.done(sources: []))
            stream.finish()
        })
        let typed = try XCTUnwrap(store.standaloneCloseID)
        store.dismissAnswer(id)
        XCTAssertEqual(store.streamingText, "Typed answer")
        store.dismissAnswer(typed)
        XCTAssertFalse(store.hasAnswerContent)
        await store.consume(AsyncStream { stream in
            stream.yield(.error(code: "native_agent", message: "Try again", retryable: false))
            stream.finish()
        })
        store.dismissAnswer(typed)
        XCTAssertEqual(store.status, .failed)
        store.dismissAnswer(try XCTUnwrap(store.standaloneCloseID))
        XCTAssertFalse(store.hasAnswerContent)
    }

    func testTwoLongAnswersScrollIndependentlyWithoutTakingMoreSpaceOrReportingVisibilityOffscreen() async throws {
        let store = AskResponseStore()
        let text = String(repeating: "Расчёт для длинного ответа. Подробности.\n\n", count: 40)
        let question = String(repeating: "Длинная строка запроса ", count: 10)
        let first = try await answer(text, in: store, request: question + "за апрель?", links: true)
        try await answer(text, in: store, request: question + "за май?")
        let width: CGFloat = 292
        let bridge = IslandHoverHitBridge()
        let view = IslandAgentAnswerPanelView(responseStore: store, linksSelection: .init(), panelWidth: width)
            .environment(\.islandAnswerHitBridge, bridge)
            .transaction { $0.disablesAnimations = true }
        let host = NSHostingView(rootView: view)
        let bounds = CGRect(x: -20000, y: -20000, width: width, height: IslandFrameLayout.agentAnswerZoneHeight)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        for _ in 0..<8 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(12))
        }
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.fittingSize.width, width, accuracy: 1)
        XCTAssertLessThanOrEqual(host.fittingSize.height, bounds.height + 1)
        func descendants(_ view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap { descendants($0) }
        }
        let scrolls = descendants(host)
        XCTAssertEqual(scrolls.count, 2)
        let region = try XCTUnwrap(bridge.regionFrame(.agentAnswer, in: window))
        for scroll in scrolls {
            XCTAssertTrue(region.contains(scroll.convert(scroll.bounds, to: nil)))
            XCTAssertGreaterThan(scroll.bounds.height, 100)
            XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).bounds.height, scroll.bounds.height)
        }
        let bottom = try XCTUnwrap(scrolls.last)
        let top = try XCTUnwrap(scrolls.first)
        let origin = bottom.contentView.bounds.origin
        top.contentView.scroll(to: NSPoint(x: 0, y: 35))
        top.reflectScrolledClipView(top.contentView)
        XCTAssertEqual(top.contentView.bounds.minY, 35, accuracy: 1)
        XCTAssertEqual(bottom.contentView.bounds.origin, origin)
        let flow = IslandAgentFlowStore(responseStore: store, agentProviderBrand: { nil })
        flow.liveHoldChanged(true)
        flow.liveTranscriptUpdated("И ещё вопрос")
        XCTAssertTrue(flow.answerPanelVisible)
        XCTAssertFalse(flow.answerControlsActive)
        XCTAssertEqual(flow.wing, .recording(transcript: "И ещё вопрос"))
        XCTAssertTrue(store.previousLiveCard === first)
        XCTAssertTrue(store.liveCards.allSatisfy { !$0.isVisible() })
        XCTAssertFalse(window.isVisible || window.isKeyWindow)
        // Check actual laid-out boundaries without showing a window.
        let marker = try XCTUnwrap(first.surface)
        let point = marker.convert(NSPoint(x: marker.bounds.midX, y: marker.bounds.midY), to: nil)
        first.noteInteraction(at: point, in: window)
        XCTAssertFalse(first.interacted)
        for card in store.liveCards {
            card.isVisible = { true }
            card.noteInteraction(at: point, in: window)
        }
        XCTAssertTrue(first.interacted)
        XCTAssertEqual(store.currentLiveCard?.interacted, false)
    }

    func testAnOpenedAnswerTakesOnlyTheRoomItNeedsAndTheTotalNeverChanges() {
        let room: CGFloat = 448
        let long = AnswerExtent(full: 700, brief: 120)
        let medium = AnswerExtent(full: 300, brief: 110)
        let short = AnswerExtent(full: 90, brief: 80)
        func shown(_ own: AnswerExtent, _ other: AnswerExtent, _ focus: AnswerRoom.Focus) -> CGFloat {
            min(own.full, AnswerRoom.limit(in: room, own: own, other: other, focus: focus))
        }
        for (own, other) in [(long, long), (long, medium), (medium, long), (medium, medium), (long, short), (short, long)] {
            let split = shown(own, other, .none)
            let open = shown(own, other, .own)
            XCTAssertGreaterThanOrEqual(open, split)
            XCTAssertEqual(split + shown(other, own, .none), room, accuracy: 0.01)
            XCTAssertEqual(open + shown(other, own, .other), room, accuracy: 0.01)
            XCTAssertGreaterThanOrEqual(shown(other, own, .other), min(other.full, other.brief))
        }
        XCTAssertEqual(shown(long, long, .none), 224)
        XCTAssertEqual(shown(long, long, .own), 328)
        XCTAssertEqual(shown(medium, long, .own), 300, "A whole answer needs no more room")
        XCTAssertEqual(AnswerRoom.limit(in: room, own: long, other: .unknown, focus: .own), 224)
        // The size a card is given must not lower the least it asks for.
        func extent(steps: CGFloat, shot: CGFloat) -> AnswerExtent {
            AnswerExtent(header: 64 + steps, steps: steps, text: 200, shot: shot, blocks: 60, padding: 10, spacing: 6)
        }
        XCTAssertEqual(extent(steps: 210, shot: 0).brief, extent(steps: 60, shot: 0).brief)
        XCTAssertEqual(extent(steps: 60, shot: 180).brief, extent(steps: 60, shot: 90).brief)
    }

    func testRestingOnASqueezedAnswerOpensItAndLeavingRestoresTheSplit() async throws {
        let store = AskResponseStore()
        let line = "Из Питера до Нижнего Новгорода на машине около 1120 км, 13–15 часов с короткими остановками. "
        let top = try await answer(String(repeating: line, count: 6), in: store,
                                   request: "Сколько занимает путь от Питера до Нижнего Новгорода на машине? И сколько это стоит?",
                                   links: true)
        try await answer(String(repeating: line, count: 7), in: store, request: "А если ехать через Москву?")
        let bridge = IslandHoverHitBridge()
        let room = IslandFrameLayout.answerCloseReach
        for edge in [HorizontalEdge.trailing, .leading] {
            var heights: [CGFloat] = []
            let view = IslandAgentAnswerPanelView(responseStore: store, linksSelection: .init(), panelWidth: 292, closeEdge: edge)
                .environment(\.islandEdgeStyle, true)
                .environment(\.colorScheme, .dark)
                .environment(\.islandAnswerHitBridge, bridge)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.append($0) }
                .padding(.horizontal, room)
                .frame(height: 480, alignment: .top)
                .background(Color(white: 0.72))
                .transaction { $0.disablesAnimations = true }
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 292 + 2 * room, height: 480),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            func settle(_ steps: Int = 8) async throws {
                for _ in 0..<steps {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(15))
                }
            }
            func render(_ name: String) throws {
                guard let path = ProcessInfo.processInfo.environment["WHYTAP_EDGE_RENDER_DIR"] else { return }
                let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                try XCTUnwrap(image.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("answer-\(name)-\(edge).png"))
            }
            func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
                ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
            }
            try await settle()
            let surface = try XCTUnwrap(top.surface)
            func area() -> CGRect { surface.convert(surface.bounds, to: nil) }
            let split = area()
            let total = try XCTUnwrap(heights.last)
            let region = try XCTUnwrap(all(CaseHoverRegion.Target.self, in: host).first {
                $0.bounds.width > 250 && $0.convert($0.bounds, to: nil).contains(CGPoint(x: split.midX, y: split.midY))
            })
            try render("split")
            // Passing over the card is not a request to open it.
            region.setHovered(true)
            try await settle(2)
            region.setHovered(false)
            try await settle(14)
            XCTAssertEqual(area(), split)
            heights = []
            region.setHovered(true)
            try await settle(16)
            XCTAssertGreaterThan(area().height, split.height + 60)
            XCTAssertEqual(area().maxY, split.maxY, accuracy: 0.5)
            XCTAssertTrue(heights.allSatisfy { abs($0 - total) <= 1 }, "\(heights) \(total)")
            let close = try XCTUnwrap(bridge.targetFrame(.init(agentControl: top.content.closeButtonID), in: window))
            XCTAssertEqual(edge == .trailing ? close.minX - split.maxX : split.minX - close.maxX,
                           AnswerCloseGeometry.gap, accuracy: 0.5)
            try render("open")
            region.setHovered(false)
            for _ in 0..<120 where area() != split { try await settle(1) }
            XCTAssertEqual(area(), split)
            XCTAssertTrue(heights.allSatisfy { abs($0 - total) <= 1 }, "\(heights) \(total)")
        }
    }
}
