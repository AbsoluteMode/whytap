import XCTest
@testable import Sidekey

final class SwitchRussianWordFormsTests: XCTestCase {
    func testBundledIndexProtectsWordsWithoutChangingLayoutProbabilities() throws {
        let models = SwitchSessionTests.models
        XCTAssertNil(models[0].russianForms)
        let russian = models[1]
        let forms = try XCTUnwrap(russian.russianForms)
        XCTAssertEqual(forms.count, 2_896_378)
        for word in ["обоснованная", "исправляет", "невесомостью"] {
            XCTAssertFalse(russian.knows(word))
            XCTAssertTrue(russian.acceptsSpelling(word))
            XCTAssertEqual(russian.score(word: word), russian.unknownLog + russian.spelling(word))
        }
        for word in ["берёзы", "березы", "владивосток"] { XCTAssertTrue(forms.contains(word)) }
        for word in ["", "обаснованная", "невесомостью!", "test", "eщё", "🤔"] {
            XCTAssertFalse(forms.contains(word))
        }
    }

    func testOneChangePreservesTypedYoAndExcludesProperNamesFromSuggestions() throws {
        let forms = try XCTUnwrap(SwitchSessionTests.models[1].russianForms)
        for (input, expected, change) in [
            ("опечтака", "опечатка", RussianWordForms.Change.swap),
            ("берёзавый", "берёзовый", .substitute), ("програма", "программа", .missing),
            ("исправлеяет", "исправляет", .extra), ("ошибкка", "ошибка", .extra)
        ] {
            var results: [String: RussianWordForms.Change] = [:]
            forms.candidates(for: input) { word, kind, _ in
                XCTAssertNil(results.updateValue(kind, forKey: word))
                XCTAssertTrue(forms.contains(word))
            }
            XCTAssertEqual(results[expected], change)
        }
        for word in ["владивоток", "казастан", "test", "прогрaма", "опечтака.", String(repeating: "а", count: 17)] {
            forms.candidates(for: word) { candidate, _, _ in
                XCTFail("Unexpected candidate \(candidate) for \(word)")
            }
        }
    }

    func testCorruptOrAbsentIndexFallsBackToExistingSpelling() {
        // A single terminal edge in a one-node graph.
        let header = Array("WRF1".utf8) + [3, 0, 0, 0, 1, 0, 0, 0]
        let good = Data(header + [0xc0, 0, 0, 0])
        XCTAssertNotNil(RussianWordForms(good))
        for data in [
            Data(), Data(good.dropLast()), Data(repeating: 0, count: 16),
            Data(header + [0x40, 0, 0, 0]),       // unterminated node
            Data(header + [0xc0, 3, 0, 0]),       // cycle
            Data(header + [0xc0, 0, 1, 0]),       // out of range
            Data(header + [0xe0, 0, 0, 0]),       // conflicting flags
            Data(header + [1, 0, 0, 0, 0xc0, 0, 0, 0]) // unsorted
        ] {
            let model = LayoutLanguageModel(tsv: "", russianForms: data)
            XCTAssertNil(model.russianForms)
            XCTAssertEqual(LayoutSpelling.corrected("првет", model: model), "привет")
        }
        XCTAssertNil(LayoutLanguageModel(tsv: "").russianForms)
    }
}
