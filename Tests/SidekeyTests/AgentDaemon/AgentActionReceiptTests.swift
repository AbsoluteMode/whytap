import XCTest
@testable import Sidekey

final class AgentActionReceiptTests: XCTestCase {
    private let done = AgentSSEEvent.finalAnswer(text: AgentActionReceipt.marker)

    func testTelegramNoticesSeparateUnsentFromUnknownDelivery() {
        for issue in [AgentActionIssue.chatMissing, .chatAmbiguous, .chatUnavailable, .connectorError, .deliveryUnconfirmed] {
            guard case .error(let code, let message, let retryable) = issue.event else { return XCTFail() }
            XCTAssertEqual(code, issue.rawValue)
            XCTAssertFalse(retryable)
            XCTAssertNil((issue.title + message).range(of: "[А-Яа-яЁё]", options: .regularExpression))
            let uncertain = issue == .connectorError || issue == .deliveryUnconfirmed
            XCTAssertEqual(message.contains("Nothing sent"), !uncertain)
            if uncertain { XCTAssertTrue(message.contains("before sending again")) }
        }
    }

    func testClaudeNeedsMatchingSuccessfulResultFromTopLevel() {
        let receipt = AgentActionReceipt()
        let start = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"c","name":"Bash","input":{"command":"printf '%s' '42' | pbcopy"}}]}}"#
        let end = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"c","content":"","is_error":false}]}}"#
        _ = StreamJSONParser.parse(line: start, receipt: receipt)
        XCTAssertFalse(receipt.confirmed)
        let nested = end.replacingOccurrences(of: #""type":"user""#, with: #""parent_tool_use_id":"child","type":"user""#)
        _ = StreamJSONParser.parse(line: nested, receipt: receipt)
        XCTAssertFalse(receipt.confirmed)
        _ = StreamJSONParser.parse(line: end, receipt: receipt)
        XCTAssertEqual(receipt.resolve(done), .actionCompleted)
        let text = AgentSSEEvent.finalAnswer(text: "42")
        XCTAssertEqual(receipt.resolve(text), text)
        for invalid in [end.replacingOccurrences(of: "false", with: "true"),
                        end.replacingOccurrences(of: #""c""#, with: #""other""#)] {
            let other = AgentActionReceipt()
            _ = StreamJSONParser.parse(line: start, receipt: other)
            _ = StreamJSONParser.parse(line: invalid, receipt: other)
            guard case .error = other.resolve(done) else { return XCTFail("Unconfirmed success") }
        }
    }

    func testCodexExecAndAppServerRequireEveryStepAndZeroExit() {
        let receipt = AgentActionReceipt()
        _ = CodexStreamJSONParser.parse(line: #"{"type":"item.started","item":{"id":"a","type":"command_execution","command":"/bin/zsh -lc 'open /tmp/sample'"}}"#, receipt: receipt)
        XCTAssertFalse(receipt.confirmed)
        _ = CodexStreamJSONParser.parse(line: #"{"type":"item.completed","item":{"id":"a","type":"command_execution","status":"completed","exit_code":0}}"#, receipt: receipt)
        XCTAssertEqual(receipt.resolve(done), .actionCompleted)
        receipt.codex(["type": "commandExecution", "command": "pbcopy < result", "id": "b"], completed: false)
        XCTAssertFalse(receipt.confirmed)
        receipt.codex(["type": "commandExecution", "status": "completed", "exitCode": 1, "id": "b"], completed: true)
        XCTAssertFalse(receipt.confirmed)
        XCTAssertFalse(AgentActionReceipt().confirmed)
    }

    func testTouchNoCreateCannotConfirmAnActionByExitStatusAlone() {
        for command in ["touch -c missing.md", "touch -c a.md b.md", "/usr/bin/touch -ac a.md b.md",
                        "/bin/zsh -lc 'touch -c a.md b.md'"] {
            XCTAssertFalse(AgentActionReceipt.command(command), command)
        }
        XCTAssertTrue(AgentActionReceipt.command("touch a.md b.md"))
        XCTAssertTrue(AgentActionReceipt.command("touch -- -c"))
    }

    func testOnlyRecognizedActionsCountAndFailuresStayVisible() {
        for command in ["pbcopy < 'my file'", #"pbcopy < ~/Application\ Support/my\ file"#,
                        "printf '%s' 'данные' | /usr/bin/pbcopy",
                        "set -o pipefail; tr a b | pbcopy", "/usr/bin/open -a 'TextEdit'", "open ~/Downloads",
                        #"/bin/zsh -lc 'printf '\''%s'\'' '\''42'\'' | pbcopy'"#] {
            XCTAssertTrue(AgentActionReceipt.command(command), command)
        }
        for command in ["echo pbcopy", "echo 'x | pbcopy'", "pwd", "false | pbcopy",
                        "pbcopy < missing; true", #"pbcopy < my\ file; true"#,
                        #"pbcopy < my\ file | true"#, #"pbcopy < $(echo my\ file)"#,
                        "open --help", "true"] {
            XCTAssertFalse(AgentActionReceipt.command(command), command)
        }
        let receipt = AgentActionReceipt()
        receipt.claudeStart("read", name: "Read", input: [:])
        receipt.claudeResult("read", failed: false)
        XCTAssertFalse(receipt.confirmed)
        receipt.claudeStart("edit", name: "Edit", input: [:])
        receipt.claudeResult("edit", failed: true)
        receipt.claudeStart("copy", name: "Bash", input: ["command": "pbcopy < result"])
        receipt.claudeResult("copy", failed: false)
        XCTAssertFalse(receipt.confirmed)
    }
}
