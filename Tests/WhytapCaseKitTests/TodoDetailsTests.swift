import XCTest
@testable import WhytapCaseKit

/// Tasks a connector found: where from, who from, the original, the gist and a
/// short history, the way an agent drives them through `whytap todo` while
/// Whytap is closed (the file path); the running-app path shares TodoRequest.
final class TodoDetailsTests: XCTestCase {
    private final class Closed: CaseBrokerCalling {
        func send(_ request: CaseBrokerRequest) throws -> CaseBrokerResponse { throw CaseBrokerClientError.unavailable }
    }

    private var directory: URL!
    private var url: URL { directory.appendingPathComponent("Planner/planner-v1.json") }
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("todo-details-" + UUID().uuidString)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    @discardableResult
    private func run(_ args: [String]) -> (Int32, [String: AppControlValue]) {
        var output: [String] = []
        let status = TodoCommand(client: Closed(), fileURL: url)
            .run(args: args, readLine: { nil }, write: { output.append($0) })
        let data = output.last.flatMap { try? JSONDecoder().decode(AppControlResponse.self, from: Data($0.utf8)) }?.data.object
        return (status, data ?? [:])
    }

    private func list(all: Bool = false) -> [[String: AppControlValue]] {
        run(["list"] + (all ? ["--all"] : [])).1["tasks"]?.array?.compactMap(\.object) ?? []
    }

    private func details(_ row: [String: AppControlValue]) -> [String: AppControlValue] { row["details"]?.object ?? [:] }
    private func log(_ row: [String: AppControlValue]) -> [[String: AppControlValue]] {
        details(row)["log"]?.array?.compactMap(\.object) ?? []
    }

    private let invoice = #"""
        [{"title": "Ответить Свете про счёт №214", "status": "Черновик готов, ждёт твоего ок",
          "source": "Gmail", "from": "Света", "link": "https://mail.google.com/mail/u/0/#inbox/18c2",
          "ref": "thread-18c2", "summary": "Света спрашивает, оплачен ли счёт №214.",
          "note": "Спрашивает, оплачен ли счёт №214.",
          "children": [{"title": "Найти платёжку"}, {"title": "Отправить ответ"}]}]
        """#

    func testConnectorTaskKeepsSourceSenderLinkSummaryAndFirstHistoryLine() throws {
        let (status, added) = run(["add", "--json", invoice])
        XCTAssertEqual(status, 0)
        XCTAssertEqual(added["added"], .int(3))
        let rows = list()
        let task = details(rows[0])
        XCTAssertEqual(task["source"], .string("Gmail"))
        XCTAssertEqual(task["from"], .string("Света"))
        XCTAssertEqual(task["link"], .string("https://mail.google.com/mail/u/0/#inbox/18c2"))
        XCTAssertEqual(task["ref"], .string("thread-18c2"))
        XCTAssertEqual(task["summary"], .string("Света спрашивает, оплачен ли счёт №214."))
        XCTAssertEqual(log(rows[0]).map { $0["text"] }, [.string("Спрашивает, оплачен ли счёт №214.")])
        XCTAssertEqual(log(rows[0])[0]["source"], .string("Gmail"))
        XCTAssertEqual(log(rows[0])[0]["from"], .string("Света"))
        XCTAssertNil(rows[1]["details"], "a plain step carries no details key")
    }

    func testSameSourceAndRefIsNeverAddedTwiceEvenRetitledOrClosed() throws {
        run(["add", "--json", invoice])
        let retitled = invoice.replacingOccurrences(of: "Ответить Свете про счёт №214", with: "Счёт 214: ответ Свете")
        let (_, again) = run(["add", "--json", retitled])
        XCTAssertEqual(again["added"], .int(0), "the steps match by title under the same task")
        XCTAssertEqual(list().filter { $0["depth"] == .int(0) }.count, 1)
        XCTAssertEqual(list()[0]["title"], .string("Ответить Свете про счёт №214"), "a later wording does not rename it")

        let id = list()[0]["id"]?.string ?? ""
        XCTAssertEqual(run(["done", id]).0, 0)
        let (_, afterClose) = run(["add", "--json", #"[{"title": "Счёт 214", "source": "Gmail", "ref": "thread-18c2"}]"#])
        XCTAssertEqual(afterClose["added"], .int(0), "a closed thread does not come back")
        XCTAssertTrue(list().isEmpty)

        let (_, other) = run(["add", "--json", #"[{"title": "Счёт 214", "source": "Slack", "ref": "thread-18c2"}]"#])
        XCTAssertEqual(other["added"], .int(1), "the same ref in another source is another task")
    }

    func testLogAddsLinesInOrderAndRefusesTheThirteenth() throws {
        run(["add", "--json", invoice])
        let id = list()[0]["id"]?.string ?? ""
        XCTAssertEqual(run(["log", String(id.prefix(8)), "Нашёл платёжку №4471", "--source", "Drive"]).0, 0)
        XCTAssertEqual(run(["log", id, "Пишет, что ждёт до пятницы", "--from", "Света", "--source", "Gmail"]).0, 0)
        var lines = log(list()[0])
        XCTAssertEqual(lines.map { $0["text"] }, [.string("Спрашивает, оплачен ли счёт №214."),
                                                  .string("Нашёл платёжку №4471"), .string("Пишет, что ждёт до пятницы")])
        XCTAssertEqual(lines[1]["source"], .string("Drive"))
        XCTAssertNil(lines[1]["from"])
        XCTAssertEqual(lines[2]["from"], .string("Света"))

        for n in lines.count..<TodoDetails.maxLog { XCTAssertEqual(run(["log", id, "строка \(n)"]).0, 0) }
        let (status, refused) = run(["log", id, "ещё одна"])
        XCTAssertEqual(status, 1)
        XCTAssertEqual(refused["code"], .string("log_full"))
        lines = log(list()[0])
        XCTAssertEqual(lines.count, TodoDetails.maxLog, "the refused line changed nothing")
    }

    func testLogWorksOnAPlainTaskAndUnknownIdChangesNothing() throws {
        run(["add", "Купить билеты"])
        let id = list()[0]["id"]?.string ?? ""
        XCTAssertEqual(run(["log", id, "Посмотрел рейсы на пятницу"]).0, 0)
        XCTAssertEqual(log(list()[0]).map { $0["text"] }, [.string("Посмотрел рейсы на пятницу")])
        let before = try Data(contentsOf: url)
        XCTAssertEqual(run(["log", "00000000-0000-0000-0000-000000000000", "x"]).1["code"], .string("not_found"))
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testBadDetailsAddNothing() throws {
        func refused(_ json: String, _ code: String, line: UInt = #line) {
            let (status, reply) = run(["add", "--json", json])
            XCTAssertEqual(status, 2, line: line)
            XCTAssertEqual(reply["code"], .string(code), line: line)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), line: line)
        }
        refused(#"[{"title": "a", "link": "http://example.com/1"}]"#, "invalid_link")
        refused(#"[{"title": "a", "link": "https://user:secret@example.com/1"}]"#, "invalid_link")
        refused(#"[{"title": "a", "link": "file:///etc/passwd"}]"#, "invalid_link")
        refused("[{\"title\": \"a\", \"source\": \"\(String(repeating: "s", count: TodoDetails.maxSourceLength + 1))\"}]", "details_too_long")
        refused("[{\"title\": \"a\", \"summary\": \"\(String(repeating: "s", count: TodoDetails.maxSummaryLength + 1))\"}]", "details_too_long")
        refused(#"[{"title": "a", "source": 5}]"#, "invalid_arguments")
        refused(#"[{"title": "a", "logo": "x"}]"#, "invalid_arguments")
        XCTAssertEqual(run(["log", "abcdefgh", "   "]).0, 2, "an empty line is refused before anything is read")
    }

    func testEmptyDetailFieldsMeanNoDetailsAndTheFlatFormIsKept() throws {
        let (_, added) = run(["add", "--json", #"[{"title": "Просто задача", "source": "  ", "summary": ""}]"#])
        XCTAssertEqual(added["added"], .int(1))
        XCTAssertNil(list()[0]["details"])
        let stored = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let task = try XCTUnwrap((stored["tasks"] as? [[String: Any]])?.first)
        XCTAssertNil(task["details"], "a plain task keeps its exact shape in the file")

        let plain = try TodoRequest("todo_add", ["tasks": .array([.object(["title": .string("a")])])])
        XCTAssertNotNil(plain.arguments["titles"], "an older running app still gets titles")
        let rich = try TodoRequest("todo_add", ["tasks": .array([.object(["title": .string("a"), "source": .string("Gmail")])])])
        XCTAssertNil(rich.arguments["titles"])
        XCTAssertEqual(rich.arguments["tasks"]?.array?.first?.object?["source"], .string("Gmail"))
    }

    func testOfflineEditsKeepDetailsAndValidatorRejectsBrokenOnes() throws {
        run(["add", "--json", invoice])
        let id = list()[0]["id"]?.string ?? ""
        let before = log(list()[0])
        XCTAssertEqual(run(["set", id, "--status", "Отправлено"]).0, 0)
        XCTAssertEqual(details(list()[0])["ref"], .string("thread-18c2"))
        XCTAssertEqual(log(list()[0]), before, "an unrelated edit leaves the history as stored")

        func archive(_ details: String) -> Data {
            Data(#"{"version":1,"events":[],"tasks":[{"id":"\#(UUID().uuidString)","title":"a","completed":false,"createdAt":1,"details":\#(details)}]}"#.utf8)
        }
        XCTAssertTrue(PlannerTodoFile.isValidArchive(archive(#"{"source":"Gmail","log":[{"at":2,"text":"пришло"}]}"#)))
        XCTAssertFalse(PlannerTodoFile.isValidArchive(archive("{}")), "empty details are stored as no details")
        XCTAssertFalse(PlannerTodoFile.isValidArchive(archive(#"{"link":"http://example.com"}"#)))
        XCTAssertFalse(PlannerTodoFile.isValidArchive(archive(#"{"source":"two\nlines"}"#)))
        let many = (0...TodoDetails.maxLog).map { #"{"at":\#($0),"text":"x"}"# }.joined(separator: ",")
        XCTAssertFalse(PlannerTodoFile.isValidArchive(archive(#"{"log":[\#(many)]}"#)))
    }
}
