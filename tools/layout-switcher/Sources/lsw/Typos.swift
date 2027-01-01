import Foundation
import LayoutSwitcherCore

/// Replay fixed cases through the bundled writing rules, including the
/// effects of an unexpected layout switch on the rest of the same line.
func evaluateTypos(_ args: Arguments) {
    let language = args.need("language")
    guard language == "en" || language == "ru" else { fail("--language en|ru") }
    let side = language == "ru" ? 1 : 0
    let folder = URL(fileURLWithPath: args.need("resources"))
    let ranking = args.one("ranker") ?? "on"
    guard ranking == "on" || ranking == "off" else { fail("--ranker on|off") }
    let layouts: [KeyboardLayout], models: [LayoutLanguageModel]
    do {
        let tables = try KeyboardLayout.loadAll(from: URL(fileURLWithPath: args.need("layouts")))
        guard let english = tables["en-ABC"], let russian = tables["ru-Apple"] else { fail("expected en-ABC and ru-Apple") }
        layouts = [english, russian]
        models = try ["en", "ru"].map { code in
            func data(_ ext: String) throws -> Data {
                try Data(contentsOf: folder.appendingPathComponent(code + "." + ext))
            }
            func unpack(_ ext: String) throws -> String {
                let text = try (data(ext) as NSData).decompressed(using: .zlib) as Data
                return String(decoding: text, as: UTF8.self)
            }
            let model = try LayoutLanguageModel(tsv: unpack("tsv.deflate"), russianForms: code == "ru" ? data("forms") : nil,
                                                modernForms: data("modern"), pairs: unpack("pairs.deflate"),
                                                context: data("context"), ranker: ranking == "on" ? data("ranker") : nil)
            if ranking == "on", !model.hasSpellingRanker { fail("could not load \(code) spelling ranker or its dictionaries") }
            return model
        }
    } catch { fail("\(error)") }

    var micros: [UInt64] = []
    func replay(_ input: String) -> String? {
        guard let keys = layouts[side].presses(typing: input) else { return nil }
        let core = LayoutSwitcher(layouts: layouts, models: models, active: side, nativeLanguage: "ru")
        core.writing = LayoutWriting(typos: true, punctuation: false)
        var screen = ""
        for key in keys + [LayoutKeyPress(key: LayoutKeyPress.spaceKey, shift: false)] {
            let start = DispatchTime.now().uptimeNanoseconds
            let edit = core.feed(key)
            if key.key == LayoutKeyPress.spaceKey { micros.append((DispatchTime.now().uptimeNanoseconds - start) / 1_000) }
            if let edit {
                guard screen.hasSuffix(edit.original), edit.deleteCount == edit.original.unicodeScalars.count
                else { fail("replacement does not match the preceding text") }
                screen.removeLast(edit.original.count)
                screen += edit.insert
            }
            screen += layouts[core.active].render([key])
        }
        return String(screen.dropLast())
    }

    var slips = 0, fixed = 0, wrong = 0, controls = 0, changed = 0, skipped = 0
    var aligned = 0, wordFixed = 0, wordWrong = 0
    forEachLine(of: args.need("cases")) { line in
        guard !line.hasPrefix("#") else { return }
        let row = line.trimmingCharacters(in: .newlines).split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard row.count == 3, row[0] == "ru" || row[0] == "en" else { fail("expected language, input and reference in TSV") }
        guard row[0] == language else { return }
        guard let result = replay(row[1]) else { skipped += 1; return }
        if row[1] == row[2] {
            controls += 1
            if result != row[2] { changed += 1 }
        } else {
            slips += 1
            if result == row[2] { fixed += 1 }
            else if result != row[1] { wrong += 1 }
            // Another typo in a control word can cost an otherwise correct
            // phrase. Score the target too when only one position differs.
            let input = row[1].split(separator: " ")
            let target = row[2].split(separator: " ")
            let output = result.split(separator: " ")
            guard input.count == target.count, output.count == target.count else { return }
            let differences = input.indices.filter { input[$0] != target[$0] }
            if differences.count == 1, let i = differences.first {
                aligned += 1
                if output[i] == target[i] { wordFixed += 1 }
                else if output[i] != input[i] { wordWrong += 1 }
            }
        }
    }
    guard slips + controls > 0 else { fail("no typeable cases for \(language)") }
    print("\(language) fixed \(fixed)/\(slips), wrong \(wrong), controls changed \(changed)/\(controls), untypeable \(skipped)")
    print("aligned words fixed \(wordFixed)/\(aligned), wrong \(wordWrong), unaligned or multiple targets \(slips - aligned)")
    micros.sort()
    print("word boundary (µs) p50 \(micros[micros.count / 2]) p99 \(micros[micros.count * 99 / 100])")
}
