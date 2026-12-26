import XCTest
@testable import WhytapCaseKit

final class HandoffAuthorTests: XCTestCase {
    private let id = UUID()

    func testPrivateAddressRoundTripsThroughArgumentsAndArchive() throws {
        let authors = [
            HandoffAuthor(provider: .codex, sessionID: id),
            HandoffAuthor(provider: .claude, sessionID: id),
            HandoffAuthor(provider: .inbox, sessionID: id),
            HandoffAuthor(provider: .inbox, sessionID: id, name: "Ревью №2"),
            HandoffAuthor(provider: .inbox, sessionID: id, name: String(repeating: "界", count: 50))
        ]
        for author in authors {
            var fields: [String: AppControlValue] = [
                "provider": .string(author.provider.rawValue), "sessionID": .string(id.uuidString.lowercased())
            ]
            if let name = author.name { fields["name"] = .string(name) }
            XCTAssertEqual(try HandoffAuthor(argument: .object(fields)), author)
            fields["sessionID"] = .string(id.uuidString)
            XCTAssertEqual(author.value, .object(fields))
            let report = TodoHandoff(result: "Review", author: author)
            XCTAssertEqual(try TodoHandoff(argument: report.value), report)
            XCTAssertEqual(try JSONDecoder().decode(TodoHandoff.self, from: JSONEncoder().encode(report)), report)
        }
    }

    func testInboxRejectsInvalidAddressAndUnknownFields() throws {
        let fields: [String: AppControlValue] = ["provider": .string("inbox"), "sessionID": .string(id.uuidString)]
        let invalid: [[String: AppControlValue]] = [
            ["provider": .string("other")], ["sessionID": .string(id.uuidString + "\n")],
            ["sessionID": .string("whytap://dash/task/" + id.uuidString)], ["sessionID": .null],
            ["url": .string("https://example.invalid")], ["command": .string("open")],
            ["name": .null], ["name": .int(5)],
            ["provider": .string("claude"), "name": .string("Other")],
            ["provider": .string("codex"), "name": .string("Other")]
        ]
        for changes in invalid {
            try assertInvalid(.object(fields.merging(changes) { _, replacement in replacement }))
        }
    }

    func testInboxNameIsShortSingleLinePlainText() throws {
        let invalid = [
            "", "  ", String(repeating: "я", count: 51), "a\rb", "a\nb", "a\tb", "a\u{2028}b", "\u{0}a",
            "a\u{061C}b", "a\u{200F}b", "a\u{202E}b", "a\u{2066}b", "a\u{2069}b",
            "https://example.invalid", "whytap://dash", "mailto:a@example.org", "Visit www.example.org"
        ]
        for name in invalid {
            let author = HandoffAuthor(provider: .inbox, sessionID: id, name: name)
            try assertInvalid(author.value)
            XCTAssertThrowsError(try JSONEncoder().encode(author))
        }
    }

    private func assertInvalid(_ address: AppControlValue, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertThrowsError(try HandoffAuthor(argument: address), file: file, line: line)
        let data = try JSONEncoder().encode(address)
        XCTAssertThrowsError(try JSONDecoder().decode(HandoffAuthor.self, from: data), file: file, line: line)
    }
}
