import WhytapCaseKit
import XCTest
@testable import Sidekey

final class DashHandoffDocumentTests: XCTestCase {
    func testNotesStayEscapedAndSeparateFromCustomMarkup() {
        let report = TodoHandoff(
            result: "One & two\n<img src=x>",
            check: ["<b>Inspect</b>"],
            skip: ["</style>"],
            html: "<i>Separate document</i>"
        )
        let html = DashHandoffDocument.render(title: "</title><script>alert()</script>", handoff: report)
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertFalse(html.contains("<img"))
        XCTAssertFalse(html.contains("Separate document"))
        XCTAssertTrue(html.contains("&lt;/title&gt;&lt;script&gt;alert()&lt;/script&gt;"))
        XCTAssertTrue(html.contains("One &amp; two\n&lt;img src=x&gt;"))
        XCTAssertTrue(html.contains("&lt;b&gt;Inspect&lt;/b&gt;"))
        XCTAssertTrue(html.contains("&lt;/style&gt;"))
    }

    func testResultOnlyOmitsEmptySections() {
        let report = TodoHandoff(result: "The shortcut is ready.", check: [" ", "\n", "\t"])
        let html = DashHandoffDocument.render(title: "Drop", handoff: report)
        XCTAssertTrue(html.contains(#"<html lang="en">"#))
        XCTAssertTrue(html.contains("The shortcut is ready."))
        XCTAssertFalse(html.contains("<section"))
    }

    func testCyrillicReportPreservesTheOrderOfChecksBeforeSkips() throws {
        let report = TodoHandoff(
            result: "Экспорт готов.",
            check: ["Открой встречу.", "", "Скачай протокол."],
            skip: ["Записывать новую встречу."]
        )
        let html = DashHandoffDocument.render(title: "Whytap", handoff: report)
        XCTAssertTrue(html.contains(#"<html lang="ru">"#))
        let expected = ["Результат", "Экспорт готов.", "Что проверить", "Открой встречу.",
                        "Скачай протокол.", "Можно пропустить", "Записывать новую встречу."]
        let locations = try expected.map { try XCTUnwrap(html.range(of: $0)).lowerBound }
        XCTAssertEqual(locations, locations.sorted())
        XCTAssertEqual(html.components(separatedBy: "<li>").count - 1, 3)
        XCTAssertEqual(html.components(separatedBy: #"<input type="checkbox">"#).count - 1, 2)
    }

    func testSkipCanStandAlone() {
        let report = TodoHandoff(result: "Service restored.", skip: ["Restarting the app."])
        let html = DashHandoffDocument.render(title: "Availability", handoff: report)
        XCTAssertFalse(html.contains("What to check"))
        XCTAssertTrue(html.contains("You can skip"))
        XCTAssertTrue(html.contains("Restarting the app."))
    }
}
