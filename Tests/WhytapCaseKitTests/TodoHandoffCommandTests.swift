import XCTest
@testable import WhytapCaseKit

final class TodoHandoffCommandTests: XCTestCase {
    private final class ClosedApp: CaseBrokerCalling {
        func send(_ request: CaseBrokerRequest) throws -> CaseBrokerResponse {
            throw CaseBrokerClientError.unavailable
        }
    }

    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var command: TodoCommand {
        TodoCommand(client: ClosedApp(), fileURL: directory.appendingPathComponent("planner-v1.json"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func cli(_ args: [String], stdin: [String] = [], exit: Int32 = 0) throws -> [String: AppControlValue] {
        var lines = stdin[...]
        var output = ""
        let status = command.run(args: args, readLine: { lines.popFirst() }, write: { output = $0 })
        XCTAssertEqual(status, exit)
        let reply = try JSONDecoder().decode(AppControlResponse.self, from: Data(output.utf8))
        XCTAssertEqual(reply.ok, exit == 0)
        return try XCTUnwrap(reply.data.object)
    }

    private func mcp(_ name: String, _ arguments: [String: AppControlValue]) throws -> [String: AppControlValue] {
        let server = AppControlMCPServer(todo: command.respond, call: { _ in
            XCTFail("Task reports use the non-launching client")
            return .success(.null)
        })
        let message: AppControlValue = .object([
            "jsonrpc": .string("2.0"), "id": .int(1), "method": .string("tools/call"),
            "params": .object(["name": .string(name), "arguments": .object(arguments)])
        ])
        let line = String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
        let response = try XCTUnwrap(server.handle(line: line))
        let result = try JSONDecoder().decode(AppControlValue.self, from: Data(response.utf8)).object?["result"]?.object
        XCTAssertEqual(result?["isError"], .bool(false))
        return try XCTUnwrap(result?["structuredContent"]?.object?["data"]?.object)
    }

    func testCLIReportReadByMCPAndReplacedInHistoryWithoutChangingPersonalDash() throws {
        let rows = try cli(["add", "Check export", "Unrelated"])["tasks"]?.array
        let id = try XCTUnwrap(rows?.first?.object?["id"]?.string)
        let saved = try cli(["set", id, "--dash", "weekly"])["task"]?.object
        let personal = try XCTUnwrap(saved?["dashLink"]?.string)
        let report = try cli(["handoff", id, "--json", "-"], stdin: [
            #"{"result":"Export ready","check":["Open CSV"],"#,
            #""skip":["Rebuild"],"html":"<h1>Export ready</h1>"}"#
        ])["task"]?.object
        let link = try XCTUnwrap(report?["handoffLink"]?.string)
        XCTAssertEqual(report?["dashLink"], .string(personal))
        XCTAssertNil(report?["handoff"])
        _ = try cli(["done", id])
        let read = try mcp("whytap_todo_list", ["dashLink": .string(link)])["tasks"]?.array
        XCTAssertEqual(read?.count, 1)
        XCTAssertEqual(read?.first?.object?["id"], .string(id))
        let content = try XCTUnwrap(read?.first?.object?["handoff"]?.object)
        XCTAssertEqual(content["check"], .array([.string("Open CSV")]))
        XCTAssertEqual(content["skip"], .array([.string("Rebuild")]))
        XCTAssertEqual(content["html"], .string("<h1>Export ready</h1>"))

        let replacement: AppControlValue = .object(["result": .string("Verified")])
        let updated = try mcp("whytap_todo_update", ["id": .string(id), "handoff": replacement])["task"]?.object
        XCTAssertEqual(updated?["handoffLink"], .string(link))
        let task = try cli(["list", "--dash-link", link])["tasks"]?.array?.first?.object
        XCTAssertEqual(task?["handoff"]?.object?["result"], .string("Verified"))
        XCTAssertNil(task?["handoff"]?.object?["html"])
        let cleared = try cli(["handoff", id, "--json", "null"])["task"]?.object
        XCTAssertNil(cleared?["handoffLink"])
        let board = try cli(["list", "--dash-link", personal])["tasks"]?.array?.first?.object
        XCTAssertEqual(board?["dashID"], .string("weekly"))
        XCTAssertNil(board?["handoff"])
    }

    func testHTMLOnlyHandoffRoundTripsThroughCLIAndMCP() throws {
        let id = try XCTUnwrap(cli(["add", "Report"])["tasks"]?.array?.first?.object?["id"]?.string)
        let html = "<details><summary>Report</summary>Ready</details>"
        let written = try cli(["handoff", id, "--json", "-"], stdin: [#"{"html":"\#(html)"}"#])
        let link = try XCTUnwrap(written["task"]?.object?["handoffLink"]?.string)
        let read = try mcp("whytap_todo_list", ["dashLink": .string(link)])
        let report = try XCTUnwrap(read["tasks"]?.array?.first?.object?["handoff"]?.object)
        XCTAssertEqual(report["html"], .string(html))
        XCTAssertEqual(report["result"], .string(""))
        let revision = "<style>input:checked + span{opacity:.6}</style><input type=checkbox><span>Done</span>"
        let edited = try mcp("whytap_todo_update", ["id": .string(id), "handoff": .object(["html": .string(revision)])])
        XCTAssertEqual(edited["task"]?.object?["handoffLink"], .string(link))
        let task = try cli(["list", "--dash-link", link])["tasks"]?.array?.first?.object
        XCTAssertEqual(task?["handoff"]?.object?["html"], .string(revision))
    }

    func testFeedbackAddressFollowsTheDocumentVersionAcrossCLIAndMCP() throws {
        let id = try XCTUnwrap(cli(["add", "Report"])["tasks"]?.array?.first?.object?["id"]?.string)
        let first = UUID()
        let input = #"{"html":"<p>Report</p>","author":{"provider":"codex","sessionID":"\#(first.uuidString.lowercased())"}}"#
        let saved = try cli(["handoff", id, "--json", "-"], stdin: [input])
        let link = try XCTUnwrap(saved["task"]?.object?["handoffLink"]?.string)
        _ = try cli(["set", id, "--status", "Review"])
        let read = try mcp("whytap_todo_list", ["dashLink": .string(link)])
        let report = try XCTUnwrap(read["tasks"]?.array?.first?.object?["handoff"])
        XCTAssertEqual(try TodoHandoff(argument: report).author, HandoffAuthor(provider: .codex, sessionID: first))

        let next = HandoffAuthor(provider: .claude, sessionID: UUID())
        let revision = TodoHandoff(html: "<p>Review ready</p>", author: next)
        _ = try mcp("whytap_todo_update", ["id": .string(id), "handoff": revision.value])
        let revised = try cli(["list", "--dash-link", link])["tasks"]?.array?.first?.object?["handoff"]
        XCTAssertEqual(revised, revision.value)
        // Identical content without an author still replaces the old feedback address.
        _ = try cli(["handoff", id, "--json", #"{"html":"<p>Review ready</p>"}"#])
        let result = try mcp("whytap_todo_list", ["dashLink": .string(link)])
        let latest = try XCTUnwrap(result["tasks"]?.array?.first?.object?["handoff"]?.object)
        XCTAssertNil(latest["author"])
        XCTAssertEqual(latest["html"], .string("<p>Review ready</p>"))
    }

    func testBadJSONAndOversizedPayloadNeverClearExistingHandoff() throws {
        let id = try XCTUnwrap(cli(["add", "Report"])["tasks"]?.array?.first?.object?["id"]?.string)
        let handoff = ["handoff", id, "--json"]
        let saved = try cli(handoff + [#"{"result":"Original"}"#])
        let link = try XCTUnwrap(saved["task"]?.object?["handoffLink"]?.string)
        for invalid in ["", "{", "{}", "false", #"{"result":" "}"#] {
            XCTAssertEqual(try cli(handoff + [invalid], exit: 2)["code"], .string("invalid_arguments"))
        }
        let large = String(repeating: "x", count: TodoCommand.maxRequestBytes)
        let input = #"{"html":"\#(large)"}"#
        XCTAssertEqual(try cli(handoff + ["-"], stdin: [input], exit: 2)["code"], .string("batch_too_large"))
        XCTAssertEqual(try cli(["list", "--dash-link", "bad-link"], exit: 2)["code"], .string("invalid_arguments"))
        let read = try cli(["list", "--dash-link", link])["tasks"]?.array?.first?.object
        XCTAssertEqual(read?["handoff"]?.object?["result"], .string("Original"))
    }

    func testMCPAdvertisesTaskReportAndTargetedRead() throws {
        let tools = AppControlMCPServer.pluginTools.compactMap(\.object)
        func properties(_ name: String) throws -> [String: AppControlValue] {
            let tool = try XCTUnwrap(tools.first { $0["name"] == .string(name) })
            return try XCTUnwrap(tool["inputSchema"]?.object?["properties"]?.object)
        }
        let update = try properties("whytap_todo_update")
        let report = try XCTUnwrap(update["handoff"]?.object)
        XCTAssertEqual(report["type"], .array([.string("object"), .string("null")]))
        XCTAssertNil(report["required"])
        let variants = try XCTUnwrap(report["anyOf"]?.array)
        let choices = variants.compactMap { $0.object?["required"] }
        XCTAssertTrue(choices.contains(.array([.string("html")])))
        XCTAssertTrue(choices.contains(.array([.string("result")])))
        XCTAssertTrue(variants.contains(.object(["type": .string("null")])))
        let fields = try XCTUnwrap(report["properties"]?.object)
        XCTAssertEqual(Set(fields.keys), Set(["result", "check", "skip", "html", "author"]))
        let author = try XCTUnwrap(fields["author"]?.object)
        XCTAssertEqual(author["type"], .string("object"))
        XCTAssertEqual(author["required"], .array([.string("provider"), .string("sessionID")]))
        XCTAssertEqual(author["additionalProperties"], .bool(false))
        let address = try XCTUnwrap(author["properties"]?.object)
        XCTAssertEqual(Set(address.keys), Set(["provider", "sessionID", "name"]))
        XCTAssertEqual(address["provider"]?.object?["enum"], .array([.string("codex"), .string("claude"), .string("inbox")]))
        XCTAssertEqual(address["sessionID"]?.object?["format"], .string("uuid"))
        XCTAssertEqual(try properties("whytap_todo_list")["dashLink"]?.object?["type"], .string("string"))
    }
}
