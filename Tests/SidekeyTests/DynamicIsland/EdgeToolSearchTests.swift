import XCTest
@testable import Sidekey

final class EdgeToolSearchTests: XCTestCase {
    func testReadsBothKeyboardLayoutsIncludingPunctuationBeforeFolding() {
        let cases: [(String, HoverTool)] = [
            ("Ршыещкн", .clipboard), ("ршые", .clipboard), ("тщеуы", .notes),
            ("сфдутвфк", .calendar), ("екфтыдфеу", .translate), ("ещ-вщ", .tasks),
            ("вкщз", .dropMode), ("йгше", .quit), ("pfgbcm", .meetingRecord),
            ("bcnjhbz", .clipboard), (",eath", .clipboard), ("<eath", .clipboard),
            ("zhrjcnm", .brightness), ("rfktylfhm", .calendar), ("yfcnhjqrb", .settings),
            ("'rhfy", .brightness), ("zpsr dsdjlf", .outputLang)
        ]
        for (text, tool) in cases {
            var search = EdgeFanSearch(savedOffset: 3)
            search.setQuery(text)
            XCTAssertEqual(search.query, text)
            XCTAssertEqual(search.selected, tool, text)
            XCTAssertEqual(search.savedOffset, 3)
        }
    }

    func testMixedLayoutsCanChangeBetweenWordsOrMidWord() {
        for text in ["output дфтп", "output язык", "язык dsdjlf", "щгезге lang", "outзге lang"] {
            XCTAssertEqual(EdgeToolSearch.results(for: text)?.tools, [.outputLang], text)
        }
        XCTAssertEqual(EdgeToolSearch.results(for: "язык ввода")?.tools, [.inputLang])
        XCTAssertEqual(EdgeToolSearch.results(for: "язык вывода")?.tools, [.outputLang])
        XCTAssertEqual(EdgeToolSearch.results(for: "Hisещкн")?.tools.first, .clipboard)
        XCTAssertEqual(EdgeToolSearch.results(for: "gthtdjl")?.tools, [.outputLang, .translate, .subtitles])
        XCTAssertEqual(EdgeToolSearch.results(for: "gthtdjl")?.tools, EdgeToolSearch.results(for: "перевод")?.tools)
    }

    func testOneTypoInANameOrKeywordAndAfterLayoutCorrection() {
        let cases: [(String, HoverTool)] = [
            ("histroy", .clipboard), ("hstory", .clipboard), ("histoory", .clipboard),
            ("calender", .calendar), ("dorp", .dropMode), ("ярксть", .brightness),
            ("запсиь", .meetingRecord), ("ршыещнк", .clipboard), ("screen brightnesx", .brightness)
        ]
        for (text, tool) in cases {
            XCTAssertEqual(EdgeToolSearch.results(for: text)?.tools.first, tool, text)
        }
    }

    func testHonorsEveryWordAndLeavesUnrelatedOrShortMistypesAlone() {
        XCTAssertNil(EdgeToolSearch.results(for: "  \n !"))
        for query in ["qzx", "zzzz", "xxyyzz", "ihr", "output input", "history qzx", "calexdarz"] {
            XCTAssertEqual(EdgeToolSearch.results(for: query)?.tools, [], query)
        }
        XCTAssertEqual(EdgeToolSearch.results(for: "to")?.tools.first, .tasks)
        XCTAssertEqual(EdgeToolSearch.results(for: "hi")?.tools.first, .clipboard)
        for tool in HoverTool.allCases {
            let title = HoverToolRegistry.info(for: tool).title
            let results = EdgeToolSearch.results(for: title)?.tools ?? []
            XCTAssertEqual(results.first, tool, title)
            XCTAssertEqual(Set(results).count, results.count, title)
        }
        XCTAssertEqual(IslandHoverToolSearch.results(for: "ршыещкн"), [])
        XCTAssertEqual(IslandHoverToolSearch.results(for: "histroy"), [])
    }
}
