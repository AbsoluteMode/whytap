import XCTest
@testable import Sidekey

final class SwitchRussianWordFormsTests: XCTestCase {
    func testBundledRankersAreOptionalAndRejectDamagedOrForeignWeights() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Switch")
        for (language, layout, left, input, expected) in [
            ("en", 0, "please", "revlew", "review"), ("ru", 1, "покажи", "рзницу", "разницу")
        ] {
            let model = SwitchSessionTests.models[layout]
            let ranker = try XCTUnwrap(model.spellingRanker)
            let choices = SpellingChoices.make(input, model: model, earlier: nil, left: left, right: nil)
            XCTAssertEqual(choices.first?.word, input)
            XCTAssertLessThanOrEqual(choices.count, 15)
            XCTAssertTrue(choices.allSatisfy { $0.features.count == SpellingRanker.width && ranker.score($0.features).isFinite })
            let writing = LayoutWriting(typos: true, punctuation: false)
            XCTAssertNil(writing.correction(of: input, mirror: "", after: left, model: model))
            XCTAssertEqual(writing.correction(of: input, mirror: "", after: left, model: model,
                                              rankSpelling: true)?.insert, expected)
            let blob = try Data(contentsOf: root.appendingPathComponent(language + ".ranker"))
            XCTAssertNotNil(SpellingRanker(blob, script: model.script))
            XCTAssertNil(SpellingRanker(blob, script: model.script == .latin ? .native : .latin))
            var bad = blob
            bad[bad.count - 1] ^= 1
            for invalid in [Data(), Data(blob.dropLast()), blob + Data([0]), bad] {
                XCTAssertNil(SpellingRanker(invalid, script: model.script))
            }
            let fallback = LayoutLanguageModel(tsv: "T\t\(model.script.rawValue)\t10", ranker: blob)
            XCTAssertNil(fallback.spellingRanker)
            let slip = layout == 0 ? "jsut" : "првет"
            XCTAssertEqual(writing.correction(of: slip, mirror: "", after: nil, model: fallback,
                                              rankSpelling: true)?.insert, layout == 0 ? "just" : "привет")
        }
    }

    func testContextBindsTheLanguageAndOrderedVocabularyAndRejectsBadRecords() throws {
        let english = try XCTUnwrap(SwitchSessionTests.models[0].spellingContext)
        let russian = try XCTUnwrap(SwitchSessionTests.models[1].spellingContext)
        XCTAssertTrue(english.triple("i", "need", "to").corroborated)
        XCTAssertGreaterThan(english.pair("like", "this").ending, english.pair("like", "the").ending)
        XCTAssertTrue(russian.pair("привет", "как", comma: true).corroborated)
        XCTAssertFalse(russian.pair("привет", "как").observed)
        XCTAssertGreaterThan(russian.pair("все", "хорошо").strength, 0)
        XCTAssertEqual(russian.pair("все", "хорошо").strength, russian.pair("всё", "хорошо").strength)
        XCTAssertFalse(english.triple("i", "нужно", "to").observed)
        // A small independently encoded index. Entries are "i am" and "am i".
        let words: [(Substring, Double)] = [("i", 1), ("am", 1)]
        let header = Array("WCE1".utf8) + [2, 0, 0, 0, 10, 20, 26, 180, 2, 0, 0, 0]
        let records: [UInt8] = [48, 80, 0, 64, 0, 0, 0, 0, 64, 48, 0, 128, 0, 0, 0, 0]
        let good = Data(header + records)
        let context = try XCTUnwrap(SpellingContext(good, script: .latin, vocabulary: words))
        XCTAssertEqual(context.pair("i", "am").strength, 4)
        XCTAssertNil(SpellingContext(good, script: .native, vocabulary: words))
        XCTAssertNil(SpellingContext(good, script: .latin, vocabulary: Array(words.reversed())))
        for blob in [Data(), Data(good.dropLast()), Data(good.dropLast(8)),
                     Data(header + records.suffix(8) + records.prefix(8)),
                     Data(header + records.prefix(8) + records.prefix(8)),
                     Data(header + [UInt8](repeating: 0xff, count: 16))] {
            XCTAssertNil(SpellingContext(blob, script: .latin, vocabulary: words))
        }
    }

    func testAdditionalDictionariesAndNeighbourCountsAreSpellingOnly() throws {
        let english = SwitchSessionTests.models[0]
        let russian = SwitchSessionTests.models[1]
        let usUK = try XCTUnwrap(english.modernForms)
        let modern = try XCTUnwrap(russian.modernForms)
        XCTAssertTrue(usUK.canSuggest("colour") && usUK.canSuggest("color"))
        XCTAssertTrue(modern.canSuggest("встроить") && modern.contains("хоткей"))
        XCTAssertFalse(usUK.contains("cоlor")) // Cyrillic о
        XCTAssertFalse(modern.contains("aгента")) // Latin a
        XCTAssertGreaterThan(english.pairCount("i", "think"), english.pairCount("i", "thank"))
        XCTAssertGreaterThan(russian.pairCount("нужно", "в"), russian.pairCount("нудно", "в"))
        XCTAssertFalse(russian.knows("встроить"))
        XCTAssertEqual(russian.score(word: "встроить"), russian.unknownLog + russian.spelling("встроить"))
        let good = Data(Array("WEF1".utf8) + [3, 0, 0, 0, 1, 0, 0, 0, 0xc0, 0, 0, 0])
        XCTAssertNil(SpellingWordForms(good))
        XCTAssertNil(SpellingWordForms(Data(good.dropLast()) + Data([0xdf, 0, 0, 0]), script: .latin))
        for invalid in ["WP1\tru\t1\ni think\t5", "WP1\ten\t2\ni think\t5", "WP1\ten\t1\ni think\t-1"] {
            let model = LayoutLanguageModel(tsv: "T\tlatin\t10", modernForms: good, pairs: invalid)
            XCTAssertNotNil(model.modernForms)
            XCTAssertEqual(model.pairCount("i", "think"), 0)
        }
    }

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
            ("опечтака", "опечатка", SpellingWordForms.Change.swap),
            ("берёзавый", "берёзовый", .substitute), ("програма", "программа", .missing),
            ("исправлеяет", "исправляет", .extra), ("ошибкка", "ошибка", .extra)
        ] {
            var results: [String: SpellingWordForms.Change] = [:]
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
        XCTAssertNotNil(SpellingWordForms(good))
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
