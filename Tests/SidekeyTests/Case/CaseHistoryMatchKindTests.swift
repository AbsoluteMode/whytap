import XCTest
@testable import Sidekey

final class CaseHistoryMatchKindTests: XCTestCase {
    private let marker = "Fictional-Case-Example"

    func testClassifiesMatchedFieldAcrossClients() {
        let matcher = CaseHistoryMatcher(CaseVaultPayload(values: [.init(secretID: UUID(), value: marker)]))
        let cases: [(CaseHistorySource, [String: Any], CaseHistoryMatchKind)] = [
            (.codex, ["type": "event_msg", "payload": ["type": "exec_command_end", "stderr": marker]], .toolOutput),
            (.codex, ["type": "response_item", "payload": ["type": "function_call_output", "output": marker]], .toolOutput),
            (.codex, ["type": "response_item", "payload": ["type": "message", "role": "user", "content": marker]], .user),
            (.codex, ["type": "event_msg", "payload": ["type": "agent_message", "message": marker]], .assistant),
            (.claude, ["type": "assistant", "message": ["content": marker]], .assistant),
            (.cursor, ["role": "user", "message": ["content": marker]], .user),
            (.pi, ["type": "message", "message": ["role": "toolResult", "content": marker]], .toolOutput),
            (.antigravity, ["source": "MODEL", "type": "GENERIC", "content": marker], .assistant),
            (.opencode, ["type": "text", "text": marker], .chat),
            (.opencode, ["type": "shell", "output": ["stdout": marker]], .toolOutput),
            (.gemini, ["type": "gemini", "toolCalls": [["result": [marker]]]], .toolOutput),
            (.copilot, ["type": "tool.execution_complete", "data": ["error": ["message": marker]]], .toolOutput),
            (.vscode, ["response": [["kind": "toolInvocationSerialized", "resultDetails": ["output": marker]]]], .toolOutput),
            (.cline, ["role": "assistant", "content": marker], .assistant),
            (.roo, ["role": "user", "content": [["type": "tool_result", "content": marker]]], .toolOutput)
        ]
        for (source, record, expected) in cases {
            var kinds = [CaseHistoryMatchKind]()
            matcher.inspectFields(record, from: source) { _, _, kind in kinds.append(kind) }
            XCTAssertEqual(kinds, [expected], source.rawValue)
        }
    }

    func testClaudeToolResultInsideUserMessageKeepsFirstFieldPerKey() {
        let first = UUID(), second = UUID()
        let other = "Another-Fictional-Example"
        let matcher = CaseHistoryMatcher(CaseVaultPayload(values: [
            .init(secretID: first, value: marker), .init(secretID: second, value: other)
        ]))
        let blocks: [[String: Any]] = [
            ["type": "text", "text": marker],
            ["type": "tool_result", "content": [["type": "text", "text": marker + " " + other]]]
        ]
        let record: [String: Any] = ["type": "user", "message": ["content": blocks]]
        var kinds = [CaseHistoryMatchKind]()
        var ids = [UUID]()
        matcher.inspectFields(record, from: .claude) { id, _, kind in
            ids.append(id)
            kinds.append(kind)
        }
        XCTAssertEqual(ids, [first, second])
        XCTAssertEqual(kinds, [.user, .toolOutput])
        var untyped = [UUID]()
        matcher.inspect(record, from: .claude) { id, _ in untyped.append(id) }
        XCTAssertEqual(untyped, ids)
    }
}
