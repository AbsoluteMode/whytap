import XCTest
@testable import Sidekey

final class MeetingHTMLTests: XCTestCase {
    func testReadingOrderAndEditedTaskWithoutStorageMarkers() throws {
        let id = MeetingTask.originalID(text: "Смета", occurrence: 0)
        let markdown = """
        <!-- protocol:v1 -->
        # Открытие выставки
        Монтаж закончим к пятнице.

        ## Задачи
        - Сверить смету — Лена — 12 июня <!-- task:\(id) -->
          - Уточнить тираж
        - Дать ключи охране

        ## Решения
        - Вход через двор
          - Вестибюль на ремонте

        ## Вопросы
        - Кто встретит гостей?
        """
        let html = MeetingHTML.render(MeetingExportSource(markdown))
        var remaining = html[...]
        for fragment in ["<h1>Открытие выставки</h1>", "Монтаж закончим к пятнице.",
                         "Решения", "Вход через двор", "Вестибюль на ремонте", "Задачи",
                         "Сверить смету", "Уточнить тираж", "Лена · 12 июня", "Дать ключи охране",
                         "Вопросы", "Кто встретит гостей?"] {
            let found = try XCTUnwrap(remaining.range(of: fragment), "Missing or out of order: \(fragment)")
            remaining = remaining[found.upperBound...]
        }
        XCTAssertFalse(html.contains(id))
        XCTAssertFalse(html.contains("protocol:v1"))
        XCTAssertFalse(html.contains("task:"))
    }

    func testEmptySectionsLeaveNoPlaceholders() {
        let html = MeetingHTML.render(MeetingExportSource("""
        <!-- protocol:v1 -->
        # Pitch
        ## Tasks
        ## Decisions
        - Open in June
        ## Other
        - None
        """))
        XCTAssertTrue(html.contains("Open in June"))
        XCTAssertFalse(html.contains("Tasks"))
        XCTAssertFalse(html.contains("Other"))
        XCTAssertFalse(html.contains("None"))
    }

    func testProtocolFieldsCannotIntroduceMarkup() {
        let html = MeetingHTML.render(MeetingExportSource("""
        <!-- protocol:v1 -->
        # </title><script>1</script>
        "A" & B
        ## Tasks
        - Check — <img src=x> — <a href=x>
          - </p><style>body{display:none}</style>
        ## <iframe>
        - <video src=x>
        ## Other
        """))
        XCTAssertTrue(html.contains("default-src 'none'"))
        XCTAssertTrue(html.contains("&lt;/title&gt;&lt;script&gt;1&lt;/script&gt;"))
        XCTAssertTrue(html.contains("&quot;A&quot; &amp; B"))
        XCTAssertTrue(html.contains("&lt;img src=x&gt; · &lt;a href=x&gt;"))
        for tag in ["<script", "<img", "<a ", "<iframe", "<video", "<object", "<style>body"] {
            XCTAssertFalse(html.contains(tag), tag)
        }
    }

    func testFreeformPreservesFormattingAndMakesExternalDestinationsInert() {
        let html = MeetingHTML.render(MeetingExportSource("""
        # Planning
        **Budget** and `cost`
        - [x] Check numbers
        - [ ] Follow up
        ---
        3. [Notes](https://example.org/doc)
        ![map](https://example.org/map.png)
        <img src=x onerror=alert()>
        """))
        for fragment in ["<h1>Planning</h1>", "<strong>Budget</strong>", "<code>cost</code>",
                         "☑ Check numbers", "☐ Follow up", "<hr>", "3. Notes (https://example.org/doc)",
                         "https://example.org/map.png", "&lt;img src=x onerror=alert()&gt;"] {
            XCTAssertTrue(html.contains(fragment), fragment)
        }
        for tag in ["<a ", "<img", "<script", "<link"] { XCTAssertFalse(html.contains(tag), tag) }
    }
}
