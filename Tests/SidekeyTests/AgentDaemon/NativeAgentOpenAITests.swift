import XCTest
@testable import Sidekey

/// The Agent on OpenAI. The live checks are paid (a few cents) and skipped unless
/// `WHYTAP_LIVE_OPENAI_KEY` holds an OpenAI key and `WHYTAP_LIVE_OPENAI_MODEL`
/// optionally names the model (default gpt-6.2-sol). The key stays in memory.
/// WHY: .project-docs/decisions/2026-11-22-openai-agent-probe-responses.md
@MainActor
extension NativeAgentWebSearchTests {
    private var liveKey: String? {
        ProcessInfo.processInfo.environment["WHYTAP_LIVE_OPENAI_KEY"].flatMap { $0.isEmpty ? nil : $0 }
    }
    private var liveModel: String { ProcessInfo.processInfo.environment["WHYTAP_LIVE_OPENAI_MODEL"] ?? "gpt-6.2-sol" }

    func testLiveOpenAIAgentProbePassesWhereChatCompletionsRefusesTools() async throws {
        try XCTSkipUnless(liveKey != nil, "Set WHYTAP_LIVE_OPENAI_KEY for this paid check")
        let key = try XCTUnwrap(liveKey)
        let route = ResolvedRoute(feature: .agent, account: .openAI, model: liveModel, apiKey: key, server: nil)
        let outcome = await ModelProbe(timeout: .seconds(60)).probe(route, use: .chatWithTools, catalog: nil)
        XCTAssertEqual(outcome, .passed, "\(liveModel): \(outcome)")
    }

    func testLiveOpenAIAgentAnswersWithBuiltInSearchAndSources() async throws {
        try XCTSkipUnless(liveKey != nil, "Set WHYTAP_LIVE_OPENAI_KEY for this paid check")
        let key = try XCTUnwrap(liveKey)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let box = InMemoryTokenStore.Box()
        let keys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) })
        try keys.save(key, account: ProviderAccount.openAIKeychainAccount)
        var usage: [AIUsageEvent] = []
        let provider = NativeAgentProvider(keys: keys, http: NativeAgentHTTP(), workspace: { directory },
                                           usageSink: { usage.append($0) })
        let events = await run(provider, "Какая погода сегодня в Москве? Ответь одной фразой.",
                               .init(model: liveModel, openCodeProvider: .openAI))
        let errors = events.compactMap { if case .error(let code, let message, _) = $0 { return "\(code): \(message)" }; return nil }
        XCTAssertEqual(errors, [])
        XCTAssertNotNil(finalText(events))
        XCTAssertTrue(events.contains { if case .toolExecuting("web_search", _) = $0 { return true }; return false },
                      "OpenAI's built-in search ran")
        XCTAssertFalse(finalText(events)?.unicodeScalars.contains { (0xE000...0xF8FF).contains($0.value) } ?? true,
                       "No internal citation marks in the answer")
        XCTAssertFalse(usage.isEmpty)
        if OpenAITextPrices.supportsPriority(liveModel) {
            let total = AIUsageTotal(events: usage, currency: .usd)
            XCTAssertGreaterThanOrEqual(total.amount, 0.01, "The search fee is included in the Agent estimate")
        }
        print("live answer:", finalText(events) ?? "-", "links:", links(events).count)
    }

    func testOpenAICitationMarksNeverReachTheAnswer() async throws {
        let (directory, keys, http) = try fixture()
        try keys.save("openai-key", account: ProviderAccount.openAIKeychainAccount)
        let marked = "Сейчас в Москве +1 °C и идёт небольшой снег \u{E200}cite\u{E202}turn138346forecast0\u{E201}."
        StubURLProtocol.handler = { _ in
            self.serve(["status": "completed", "output": [
                ["type": "web_search_call", "status": "completed", "action": ["type": "search", "query": "погода Москва",
                                                                             "sources": [["type": "api", "name": "oai-weather"]]]],
                ["type": "function_call", "call_id": "c", "name": "finish_answer", "arguments": self.arguments(self.final(marked))]]])
        }
        let provider = NativeAgentProvider(keys: keys, http: http, workspace: { directory }, usageSink: { _ in })
        let events = await run(provider, "какая погода сегодня в Москве", .init(model: "gpt-6.2-sol", openCodeProvider: .openAI))
        XCTAssertEqual(finalText(events), "Сейчас в Москве +1 °C и идёт небольшой снег.")
        XCTAssertEqual(links(events), [], "An API source without a URL is no link card")
        XCTAssertEqual(NativeAgentFinalAnswer.withoutProviderCitationMarks("Plain text."), "Plain text.")
        XCTAssertEqual(NativeAgentFinalAnswer.withoutProviderCitationMarks("A \u{E200}cite\u{E202}turn0search0\u{E202}turn0news2\u{E201} and \u{E203}b."),
                       "A and \u{E203}b.", "Several references in one mark; other private glyphs stay")
    }

    /// The Search row names the Agent model it follows, so an Agent that kept
    /// Anthropic while the LLM row moved to OpenAI explains itself.
    func testSearchRowNamesTheAgentModelItFollows() {
        let anthropic = AgentSearchRow(options: .init(model: "claude-opus-5-5", openCodeProvider: .anthropic), tavilyConnected: false)
        XCTAssertEqual(anthropic.current.label, "Anthropic · built-in")
        XCTAssertEqual(anthropic.agentLine, "Follows the Agent model: Anthropic · claude-opus-5-5.")
        let sol = AgentSearchRow(options: .init(model: "gpt-6.2-sol", openCodeProvider: .openAI), tavilyConnected: false)
        XCTAssertEqual(sol.current.label, "OpenAI · built-in")
        XCTAssertEqual(sol.agentLine, "Follows the Agent model: OpenAI · gpt-6.2-sol.")
        XCTAssertNil(AgentSearchRow(options: .init(), tavilyConnected: false).agentLine)
    }

    // MARK: - Builder #447: only the exact OpenAI citation markup is removed

    private func finalAnswer(_ answer: String, insert: String = "", copy: String? = nil) throws -> NativeAgentFinalAnswer {
        let actions = copy.map { [["type": "copy", "text": $0, "description": "Fixture"]] } ?? []
        return try NativeAgentFinalAnswer(arguments: [
            "status": "answered", "answer": answer, "insert_text": insert, "sources": [[String: Any]](), "actions": actions,
        ])
    }

    private func copyText(_ item: ActionItem?) -> String? {
        guard case let .copy(text, _) = item else { return nil }
        return text
    }

    func testOnlyOpenAICitationMarkupIsRemovedEverywhereElseTextStaysLiteral() throws {
        let mark = "\u{E200}cite\u{E202}turn0search0\u{E201}"
        XCTAssertEqual(try finalAnswer("Verified \(mark).").answer, "Verified.")
        let glyphs = "Private glyphs: \u{E000}\u{F8FF}."
        XCTAssertEqual(try finalAnswer(glyphs).answer, glyphs)
        let literalSpan = "Line 1 \u{E200}literal text\nline 2\u{E201} remains."
        XCTAssertEqual(try finalAnswer(literalSpan).answer, literalSpan)
        XCTAssertEqual(try finalAnswer("Text \u{E200} literal words, then cite \(mark).").answer, "Text \u{E200} literal words, then cite.")
        let punctuation = "A \u{E234} B\n\nDo not join : spacing."
        XCTAssertEqual(try finalAnswer(punctuation).answer, punctuation)

        let action = try finalAnswer("There is a result.", insert: "Paste \(mark).", copy: "Copy \(mark).")
        XCTAssertEqual(copyText(action.insert), "Paste.", "Insert payload")
        XCTAssertEqual(copyText(action.actions.items.last), "Copy.", "Copy payload")
        let literalInsert = try finalAnswer("Here.", insert: "printf '%s' '\u{E234}' \u{E200}x\u{E201}")
        XCTAssertEqual(copyText(literalInsert.insert), "printf '%s' '\u{E234}' \u{E200}x\u{E201}", "Text the user asked for stays literal")

        let path = "/tmp/fixture/part-\u{E234}.txt"
        let pathFinal = try finalAnswer("Open `\(path)`.")
        XCTAssertEqual(NativeAgentAnswerArtifacts.collect(from: pathFinal.visibleText, existing: pathFinal.actions)?.items.first?.insertText, path)
        let command = "printf '%s' '\u{E234}'"
        let commandFinal = try finalAnswer("Run this:\n\n```sh\n\(command)\n```")
        XCTAssertEqual(NativeAgentAnswerArtifacts.collect(from: commandFinal.visibleText, existing: commandFinal.actions)?.items.first?.insertText, command)
        let rawLink = "https://example.test/part-\u{E234}"
        let linkFinal = try finalAnswer("Open [the fixture](\(rawLink)).")
        XCTAssertEqual(NativeAgentAnswerArtifacts.collect(from: linkFinal.visibleText, existing: linkFinal.actions)?.items.first?.insertText,
                       URL(string: rawLink)?.absoluteString)
    }

    // MARK: - Builder #448: literal data keeps the same bytes; other providers untouched

    func testCitationBytesInLiteralDataStayAndACitationOnlyCopyCardIsDropped() throws {
        let mark = "\u{E200}cite\u{E202}turn0search0\u{E201}"
        let literalCommand = "printf '%s' 'raw\(mark)'"
        let literalPayload = try finalAnswer("Here is the exact text.", insert: literalCommand, copy: literalCommand)
        XCTAssertEqual(copyText(literalPayload.insert), literalCommand, "explicit Insert")
        XCTAssertTrue(literalPayload.actions.items.contains { copyText($0) == literalCommand }, "explicit Copy")
        let codeFinal = try finalAnswer("Run this:\n\n```sh\n\(literalCommand)\n```")
        XCTAssertEqual(NativeAgentAnswerArtifacts.collect(from: codeFinal.visibleText, existing: codeFinal.actions)?.items.first?.insertText,
                       literalCommand, "shell fence")
        let fencedProse = try finalAnswer("Example:\n\n```text\nSee \(mark).\n```")
        XCTAssertTrue(fencedProse.answer.contains(mark), "nothing inside a code fence is changed")
        let literalPath = "/tmp/fixture/part-\(mark).txt"
        let pathFinal = try finalAnswer("Open `\(literalPath)`.")
        XCTAssertEqual(NativeAgentAnswerArtifacts.collect(from: pathFinal.visibleText, existing: pathFinal.actions)?.items.first?.insertText,
                       literalPath, "file name")
        let literalLink = "https://example.test/part-\(mark)"
        let linkFinal = try finalAnswer("Open [the fixture](\(literalLink)).")
        XCTAssertEqual(NativeAgentAnswerArtifacts.collect(from: linkFinal.visibleText, existing: linkFinal.actions)?.items.first?.insertText,
                       URL(string: literalLink)?.absoluteString, "URL")
        let privateSequence = "Literal \u{E200}cite\u{E202}project-name\u{E201} stays."
        XCTAssertEqual(try finalAnswer(privateSequence).answer, privateSequence, "not an OpenAI reference")

        let citationOnly = try finalAnswer("Useful verified answer.", copy: mark)
        XCTAssertEqual(citationOnly.answer, "Useful verified answer.")
        XCTAssertFalse(citationOnly.actions.items.contains { copyText($0) != nil }, "the empty copy card is dropped")
        XCTAssertThrowsError(try finalAnswer("Answer.", copy: "   "), "a genuinely empty card is still invalid")

        // Other providers' output is never cleaned.
        let anthropic = try NativeAgentFinalAnswer(arguments: [
            "status": "answered", "answer": "Verified \(mark).", "insert_text": "", "sources": [[String: Any]](), "actions": [[String: Any]](),
        ], openAICitations: false)
        XCTAssertEqual(anthropic.answer, "Verified \(mark).")
    }

    func testOnlyOpenAIRoutesCleanCitationMarks() async throws {
        let mark = "\u{E200}cite\u{E202}turn0search0\u{E201}"
        for (route, model, cleaned) in [(OpenCodeModelProvider.anthropic, "claude-opus-5-5", false),
                                        (.openRouter, "openai/gpt-6.2-sol", true), (.openRouter, "vendor/model", false)] {
            let (directory, keys, http) = try fixture()
            try keys.save("router-key", account: OpenRouterLLMKeyStore.account)
            try keys.save("anthropic-key", account: ProviderAccount.anthropicKeychainAccount)
            let answer = final("Verified \(mark).")
            StubURLProtocol.handler = { _ in
                route == .anthropic
                    ? self.serve(["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "f", "name": "finish_answer", "input": answer]]])
                    : self.serve(["choices": [["finish_reason": "tool_calls", "message": ["role": "assistant", "content": NSNull(),
                        "tool_calls": [["id": "f", "type": "function", "function": ["name": "finish_answer", "arguments": self.arguments(answer)]]]]]]])
            }
            let provider = NativeAgentProvider(keys: keys, http: http, workspace: { directory }, usageSink: { _ in })
            let events = await run(provider, "q", .init(model: model, openCodeProvider: route))
            XCTAssertEqual(finalText(events), cleaned ? "Verified." : "Verified \(mark).", "\(route) \(model)")
        }
    }

    // MARK: - Builder #450: literal spans keep the bytes, prose beside them is cleaned

    func testLiteralSpansKeepCitationBytesWhileNeighbouringProseIsCleaned() throws {
        let mark = "\u{E200}cite\u{E202}turn0search0\u{E201}"
        let quotedCommand = "printf '%s' 'prefix \(mark) suffix'"
        let quoted = try finalAnswer("Exact command.", insert: quotedCommand, copy: quotedCommand)
        XCTAssertEqual(copyText(quoted.insert), quotedCommand, "single-quoted Insert")
        XCTAssertTrue(quoted.actions.items.contains { copyText($0) == quotedCommand }, "single-quoted Copy")
        let doubleQuoted = "printf '%s' \"prefix \(mark) suffix\""
        XCTAssertEqual(copyText(try finalAnswer("Exact command.", insert: doubleQuoted).insert), doubleQuoted, "double-quoted Insert")

        let inline = "Example: `printf '%s' 'prefix \(mark) suffix'`."
        XCTAssertEqual(try finalAnswer(inline).answer, inline, "inline code")
        XCTAssertEqual(try finalAnswer(inline + " A supporting note \(mark).").answer, inline + " A supporting note.",
                       "the literal stays, the prose citation beside it goes")

        let spacedPath = "/tmp/fixture/literal \(mark) then.txt"
        let spacedFinal = try finalAnswer("Open `\(spacedPath)`.")
        XCTAssertEqual(spacedFinal.answer, "Open `\(spacedPath)`.")
        XCTAssertEqual(NativeAgentAnswerArtifacts.collect(from: spacedFinal.visibleText, existing: spacedFinal.actions)?.items.first?.insertText,
                       spacedPath, "inferred path")

        for block in ["Literal bytes:\n\n~~~text\nprefix \(mark) suffix\n~~~",
                      "Example:\n\n    prefix \(mark) suffix",
                      "Example:\n\n````text\n```\nprefix \(mark) suffix\n````",
                      "Example:\n\n> ```text\n> prefix \(mark) suffix\n> ```",
                      "Example:\n\n```sh\necho \(mark) done\n```"] {
            XCTAssertEqual(try finalAnswer(block).answer, block)
        }
        XCTAssertEqual(try finalAnswer("Before \(mark).\n\n```sh\necho \(mark) x\n```\n\nAfter \(mark).").answer,
                       "Before.\n\n```sh\necho \(mark) x\n```\n\nAfter.", "prose around a fence is still cleaned")
        XCTAssertEqual(try finalAnswer("Погода «Гидрометцентр» \(mark), it's cold \(mark).").answer,
                       "Погода «Гидрометцентр», it's cold.", "apostrophes and closed quotes do not hide prose citations")

        let disabled = try NativeAgentFinalAnswer(arguments: [
            "status": "answered", "answer": "Verbatim \(mark).", "insert_text": quotedCommand,
            "sources": [[String: Any]](), "actions": [["type": "copy", "description": "Fixture", "text": quotedCommand]],
        ], openAICitations: false)
        XCTAssertEqual(disabled.answer, "Verbatim \(mark).")
        XCTAssertEqual(copyText(disabled.insert), quotedCommand)
    }

    // MARK: - Builder #451: delimiters pair only as Markdown and shells pair them

    func testDelimitersPairOnlyWithinTheirOwnKindAndParagraph() throws {
        let mark = "\u{E200}cite\u{E202}turn0search0\u{E201}"
        func cleansProse(_ text: String, _ label: String) throws {
            XCTAssertEqual(try finalAnswer(text).answer, text.replacingOccurrences(of: "Verified \(mark).", with: "Verified."), label)
        }
        try cleansProse("One stray ` delimiter.\n\nVerified \(mark).\n\nAnother stray ` delimiter.", "separate paragraphs")
        try cleansProse("One stray `` delimiter. Verified \(mark). One stray ` delimiter.", "unequal runs")
        try cleansProse("Example:\n\n~~~text\n  incomplete ` here\n~~~\n\nVerified \(mark).\n\n~~~text\n  another ` here\n~~~", "tilde fences")
        try cleansProse("Example:\n\n```text\n  incomplete ` here\n```\n\nVerified \(mark).\n\n```text\n  another ` here\n```", "backtick fences")
        try cleansProse("- Example:\n  ```sh\n  echo \(mark) x\n  ```\n\nVerified \(mark).", "fence in a list")
        XCTAssertEqual(try finalAnswer("Literal ``some ` exact \(mark) bytes``; prose \(mark).").answer,
                       "Literal ``some ` exact \(mark) bytes``; prose.", "matched double-backtick code")

        let escaped = #"printf '%s' "lead \"quoted\" \#(mark) tail""#
        let escapedFinal = try finalAnswer("Use the exact command.", insert: escaped, copy: escaped)
        XCTAssertEqual(copyText(escapedFinal.insert), escaped, "escaped double quotes, Insert")
        XCTAssertTrue(escapedFinal.actions.items.contains { copyText($0) == escaped }, "escaped double quotes, Copy")
        let multiline = "printf '%s' 'head\nbody \(mark) tail\nend'"
        let multilineFinal = try finalAnswer("Use the exact command.", insert: multiline, copy: multiline)
        XCTAssertEqual(copyText(multilineFinal.insert), multiline, "multiline single quotes, Insert")
        XCTAssertTrue(multilineFinal.actions.items.contains { copyText($0) == multiline }, "multiline single quotes, Copy")
        let contraction = "They wrote 'it isn’t over and it hasn't changed \(mark) yet'."
        XCTAssertEqual(try finalAnswer(contraction).answer, contraction, "apostrophes inside a quote")
        let infoLine = "Sample:\n\n```text\n```not-a-close\nkeep \(mark) here\n```"
        XCTAssertEqual(try finalAnswer(infoLine).answer, infoLine, "a fence line with text does not close the block")
    }

    // MARK: - Builder #452: fence indentation counts from the container's margin

    func testFenceIndentationCountsFromTheContainerMargin() throws {
        let mark = "\u{E200}cite\u{E202}turn0search0\u{E201}"
        func cleansProse(_ text: String, _ label: String) throws {
            XCTAssertEqual(try finalAnswer(text).answer, text.replacingOccurrences(of: "Verified \(mark).", with: "Verified."), label)
        }
        for marker in ["```", "~~~"] {
            // Four or more columns at the top level are indented code, never an opener.
            for indent in ["    ", "       ", "        ", "\t", "   \t    "] {
                try cleansProse("A code sample:\n\n\(indent)\(marker)text\n\nVerified \(mark).", "\(marker) opener indented \(indent.debugDescription)")
            }
            // A closer counts only at up to three columns; deeper, the line stays code.
            for count in 0...8 {
                let fixture = "Example:\n\n\(marker)text\n\(String(repeating: " ", count: count))\(marker)\nkeep \(mark) here\n\(marker)"
                let expected = count <= 3 ? fixture.replacingOccurrences(of: "keep \(mark) here", with: "keep here") : fixture
                XCTAssertEqual(try finalAnswer(fixture).answer, expected, "\(marker) closer with \(count) spaces")
            }
            // Inside containers the same rule counts from the content margin.
            try cleansProse("123456. Example:\n        \(marker)text\n        prefix \(mark) suffix\n        \(marker)\n\nVerified \(mark).",
                            "\(marker) at an ordered item's eight-column margin")
            try cleansProse("- Outer:\n  - Inner:\n    \(marker)text\n    prefix \(mark) suffix\n    \(marker)\n\nVerified \(mark).",
                            "\(marker) in a nested list")
            try cleansProse("> > \(marker)text\n> > prefix \(mark) suffix\n> > \(marker)\n\nVerified \(mark).", "\(marker) in a nested quote")
            try cleansProse("- Item:\n  \(marker)text\n  keep \(mark) here\n        \(marker)\n  still \(mark) code\n  \(marker)\n\nVerified \(mark).",
                            "\(marker) overindented in a list item does not close")
            // A quote or item that ends ends its fence.
            try cleansProse("Quoted example:\n\n> \(marker)sh\n> echo \(mark) x\n\nVerified \(mark).", "\(marker) open in a quote that ends")
            try cleansProse("- Item:\n  \(marker)sh\n  echo \(mark) x\nVerified \(mark).", "\(marker) open in a list item that ends")
        }
        try cleansProse("One stray ` delimiter.\r\n\r\nVerified \(mark).\r\n\r\nAnother stray ` delimiter.", "CRLF paragraphs")
        try cleansProse("When using `prefix \(mark)\n    suffix` use care. Verified \(mark).", "an indented paragraph continuation is not code")
        let continued = "printf '%s' 'prefix \(mark)\n    suffix'"
        let continuedFinal = try finalAnswer("Use the exact command.", insert: continued, copy: continued)
        XCTAssertEqual(copyText(continuedFinal.insert), continued, "indented quote continuation, Insert")
        XCTAssertTrue(continuedFinal.actions.items.contains { copyText($0) == continued }, "indented quote continuation, Copy")
        try cleansProse("> Quoted line with `code\nlazy` continuation.\n\nVerified \(mark).", "a lazy quote continuation keeps the paragraph")
    }

    func testListItemsHeadingsAndBreaksBoundCodeAndInlineDelimiters() throws {
        let mark = "\u{E200}cite\u{E202}turn0search0\u{E201}"
        func keeps(_ text: String, _ label: String) throws {
            XCTAssertEqual(try finalAnswer(text).answer, text, label)
        }
        func cleansProse(_ text: String, _ label: String) throws {
            XCTAssertEqual(try finalAnswer(text).answer, text.replacingOccurrences(of: "Verified \(mark).", with: "Verified."), label)
        }
        // A sibling item, any number or empty, starts a new item instead of continuing the paragraph.
        try keeps("1. First\n2. ```sh\n   echo \(mark).\n   ```", "fence in a second ordered item")
        try keeps("- 1. First\n  2. ~~~\n     code \(mark).\n     ~~~", "fence in a nested sibling item")
        try cleansProse("-   First\n-\n  ~~~\n  code\nVerified \(mark).", "an empty sibling item ends with its fence")
        // A blank line right after an empty item's marker ends the item.
        try keeps("-\n\n    echo \(mark).", "indented code after an empty item")
        for breakLine in ["\n", "\r\n", "\r"] {
            try cleansProse(["-", "", "    ~~~", "  Verified \(mark).", "  ~~~"].joined(separator: breakLine),
                            "an empty item does not hold the next lines, \(breakLine.debugDescription)")
        }
        // Headings, setext underlines and thematic breaks end a paragraph, so indented code may follow.
        try keeps("## Example\n    echo \(mark).", "code after an ATX heading")
        try keeps("Example\n---\n    echo \(mark).", "code after a setext heading")
        try keeps("- > Summary\n  ## Example\n      echo \(mark).", "a heading ends a nested quote")
        try keeps("- Summary\n  * * *\n      echo \(mark).", "a thematic break is not a list item")
        try keeps("> Summary\n---\n    echo \(mark).", "a thematic break ends a quote")
        // Inline delimiters pair only within one leaf block.
        try cleansProse("> One stray `.\n>\n> Verified \(mark).\n> Another stray `.", "quote paragraphs")
        try cleansProse("- One stray `.\n- Verified \(mark).\n- Another stray `.", "sibling items")
        try cleansProse("Use \\` literally. Verified \(mark). This \\` is literal.", "escaped backticks")
        try keeps("Literal \\\\`x \(mark). y`.", "an escaped backslash leaves the backtick an opener")
        // Shell text is not Markdown: a quoted command keeps its bytes whatever its lines start with.
        for prefix in ["- ", "# ", "1. ", "> "] {
            for quote in ["'", "\""] {
                let command = "printf %s \(quote)head\n\(prefix)body \(mark). tail\nend\(quote)"
                let final = try finalAnswer("Use the exact command.", insert: command, copy: command)
                XCTAssertEqual(copyText(final.insert), command, "quoted command with a \(prefix.debugDescription) line, Insert")
                XCTAssertTrue(final.actions.items.contains { copyText($0) == command }, "quoted command with a \(prefix.debugDescription) line, Copy")
            }
        }
    }

    func testDeeplyNestedListsAreScannedInLinearTime() throws {
        let mark = "\u{E200}cite\u{E202}turn0search0\u{E201}"
        let text = String(repeating: "- ", count: 20_000) + "Verified \(mark)."
        let started = Date()
        XCTAssertEqual(NativeAgentFinalAnswer.withoutProviderCitationMarks(text), String(repeating: "- ", count: 20_000) + "Verified.")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "a quadratic scan takes many seconds here")
    }
}
