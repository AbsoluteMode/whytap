import XCTest
@testable import Sidekey

/// The same scenario with the layouts this Mac really has enabled, read the
/// way the app reads them. Skipped where English and Russian are not both on.
@MainActor
final class SwitchLiveLayoutsTests: XCTestCase {
    func testTheMacsOwnLayoutsRetypeAWord() throws {
        guard let pair = SwitchSystemLayouts.pair() else { throw XCTSkip("English and Russian layouts are not both enabled") }
        guard let models = Self.repositoryModels() else { return XCTFail("no models") }
        let session = SwitchSession(switcher: LayoutSwitcher(layouts: pair.map(\.layout), models: models, active: 0))
        var edit: SwitchEdit?
        // g h b d t n space
        for key in [5, 4, 11, 2, 17, 45, 49] as [UInt16] {
            let outcome = session.keyDown(keyCode: key, modifiers: .init(), now: 1)
            edit = outcome.edit ?? edit
        }
        XCTAssertEqual(edit, SwitchEdit(deleteCount: 6, text: "привет ", layout: 1, undoable: true))
    }

    /// Every language Switch offers ships a table that unpacks and knows a common word.
    func testEveryOfferedLanguageHasAReadableTable() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Switch")
        let common = ["en": "the", "ru": "что", "uk": "що", "be": "што", "kk": "мен", "el": "και", "he": "של",
                      "ar": "من", "hy": "եւ", "fa": "که", "bg": "на", "sr": "је", "mk": "на", "ka": "და",
                      "hi": "के", "th": "อ้างอิง"]
        for language in ["en"] + SwitchSystemLayouts.languages {
            let packed = try Data(contentsOf: root.appendingPathComponent("\(language).tsv.deflate"))
            let data = try (packed as NSData).decompressed(using: .zlib) as Data
            let model = LayoutLanguageModel(tsv: String(decoding: data, as: UTF8.self))
            let word = try XCTUnwrap(common[language], language)
            XCTAssertTrue(model.knows(word), "\(language): \(word)")
        }
        XCTAssertEqual(LayoutSwitchController.languageName("uk"), "Ukrainian")
    }

    static func repositoryModels() -> [LayoutLanguageModel]? {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Switch")
        var models: [LayoutLanguageModel] = []
        for language in ["en", "ru"] {
            guard let packed = try? Data(contentsOf: root.appendingPathComponent("\(language).tsv.deflate")),
                  let data = try? (packed as NSData).decompressed(using: .zlib) as Data else { return nil }
            models.append(LayoutLanguageModel(tsv: String(decoding: data, as: UTF8.self)))
        }
        return models
    }
}
