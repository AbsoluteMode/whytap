import Foundation
import LayoutSwitcherCore

// lsw build-model --script latin|native --out FILE [--held FILE ...] TRAIN.txt ...
// lsw eval --layouts layouts.json --english MODEL --native MODEL --cases FILE.jsonl
//          [--writing no|typos|punctuation|all] [--russian-forms FILE] [--spelling-dir PATH]
//          [--word-threshold X] [--run-threshold X] [--join-threshold X]
//          [--limit N] [--show N] [--show-kind clean|wrong|mixed]
// lsw typos --language ru|en --resources ../../Resources/Switch --layouts data/layouts.json --cases FILE.tsv [--ranker on|off]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(2)
}

struct Arguments {
    var options: [String: [String]] = [:]
    var positional: [String] = []

    init(_ raw: [String]) {
        var index = 0
        while index < raw.count {
            let item = raw[index]
            if item.hasPrefix("--"), index + 1 < raw.count {
                options[String(item.dropFirst(2)), default: []].append(raw[index + 1])
                index += 2
            } else {
                positional.append(item)
                index += 1
            }
        }
    }

    func one(_ name: String) -> String? { options[name]?.last }
    func need(_ name: String) -> String {
        guard let value = one(name) else { fail("missing --\(name)") }
        return value
    }
    func float(_ name: String) -> Float? { one(name).flatMap(Float.init) }
}

/// Calls `body` for every line of a UTF-8 file without decoding it as a whole.
func forEachLine(of path: String, _ body: (String) -> Void) {
    guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
    data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
        let bytes = raw.bindMemory(to: UInt8.self)
        var start = 0
        for index in 0..<bytes.count where bytes[index] == 10 {
            if index > start { body(String(decoding: bytes[start..<index], as: UTF8.self)) }
            start = index + 1
        }
        if start < bytes.count { body(String(decoding: bytes[start...], as: UTF8.self)) }
    }
}

func buildModel(_ args: Arguments) {
    guard let script = LayoutScript(rawValue: args.need("script")) else { fail("--script latin|native") }
    var held: Set<String> = []
    for path in args.options["held"] ?? [] { forEachLine(of: path) { held.insert($0) } }
    var builder = LayoutModelBuilder(script: script)
    if let limit = args.one("max-words").flatMap(Int.init) { builder.maxWords = limit }
    var skipped = 0
    for path in args.positional {
        forEachLine(of: path) { line in
            if held.contains(line) { skipped += 1 } else { builder.add(line: line) }
        }
    }
    let out = args.need("out")
    do { try builder.serialized().write(toFile: out, atomically: true, encoding: .utf8) } catch { fail("\(error)") }
    print("tokens \(builder.tokens), distinct \(builder.counts.count), held lines skipped \(skipped) -> \(out)")
}

struct Tally {
    var lines = 0
    var exact = 0
    var tokens = 0        // tokens that were right as typed
    var broken = 0        // ... and are wrong after the switcher
    var toFix = 0         // tokens that were wrong as typed
    var fixed = 0         // ... and are right after the switcher
}

func evaluate(_ args: Arguments) {
    let layouts: [String: KeyboardLayout]
    let models: [LayoutLanguageModel]
    let writing: LayoutWriting?
    switch args.one("writing") ?? "no" {
    case "no": writing = nil
    case "typos": writing = LayoutWriting(typos: true, punctuation: false)
    case "punctuation": writing = LayoutWriting(typos: false, punctuation: true)
    case "all": writing = LayoutWriting(typos: true, punctuation: true)
    default: fail("Expected --writing no, typos, punctuation or all")
    }
    do {
        layouts = try KeyboardLayout.loadAll(from: URL(fileURLWithPath: args.need("layouts")))
        let forms = try args.one("russian-forms").map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
        func model(_ option: String, language: String?, russian: Data? = nil) throws -> LayoutLanguageModel {
            let url = URL(fileURLWithPath: args.need(option))
            guard let language, let path = args.one("spelling-dir") else {
                return try LayoutLanguageModel(contentsOf: url, russianForms: russian)
            }
            let folder = URL(fileURLWithPath: path)
            let modern = try Data(contentsOf: folder.appendingPathComponent(language + ".modern"))
            let packed = try Data(contentsOf: folder.appendingPathComponent(language + ".pairs.deflate"))
            let pairs = try (packed as NSData).decompressed(using: .zlib) as Data
            let context = try? Data(contentsOf: folder.appendingPathComponent(language + ".context"))
            let ranker = try? Data(contentsOf: folder.appendingPathComponent(language + ".ranker"))
            return try LayoutLanguageModel(contentsOf: url, russianForms: russian, modernForms: modern,
                                           pairs: String(decoding: pairs, as: UTF8.self), context: context, ranker: ranker)
        }
        models = [try model("english", language: "en"),
                  try model("native", language: forms == nil ? nil : "ru", russian: forms)]
    } catch { fail("\(error)") }
    var config = LayoutSwitcher.Config()
    if let value = args.float("word-threshold") { config.wordThreshold = value }
    if let value = args.float("run-threshold") { config.runThreshold = value }
    if let value = args.float("join-threshold") { config.joinThreshold = value }
    if let value = args.float("short-threshold") { config.shortThreshold = value }
    if let value = args.float("min-spelling") { config.minSpelling = value }
    if let value = args.float("weak-cap") { config.weakTokenCap = value }
    if let value = args.float("home-bonus") { config.homeBonus = value }
    if let value = args.float("home-threshold") { config.homeThreshold = value }
    if let value = args.float("acronym-threshold") { config.acronymThreshold = value }
    if let value = args.float("solid-floor") { config.solidFloor = value }
    if let value = args.float("solid-threshold") { config.solidThreshold = value }
    if let value = args.float("min-solo").map({ Int($0) }) { config.minSoloLetters = value }
    let top = args.one("top").flatMap(Int.init) ?? 0
    var mistakes: [String: Int] = [:]
    let limit = args.one("limit").flatMap(Int.init) ?? Int.max
    var show = args.one("show").flatMap(Int.init) ?? 0
    let showKind = args.one("show-kind")

    var tallies: [String: Tally] = [:]
    var seen = 0
    forEachLine(of: args.need("cases")) { line in
        guard seen < limit,
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let kind = object["kind"] as? String, let origin = object["origin"] as? String,
              let pair = object["pair"] as? [String], let typing = object["typing"] as? [[String: Any]],
              let observed = object["observed"] as? String, let expected = object["expected"] as? String,
              let english = layouts[pair[0]], let native = layouts[pair[1]] else { return }
        seen += 1
        let pairLayouts = [english, native]
        var switcher: LayoutSwitcher?
        var screen = ""
        var word: [LayoutKeyPress] = []
        func apply(_ replacement: LayoutReplacement?) {
            guard let replacement else { return }
            screen = String(screen.dropLast(replacement.deleteCount)) + replacement.insert
        }
        for run in typing {
            let index = (run["layout"] as? String) == pair[0] ? 0 : 1
            if let existing = switcher {
                screen += pairLayouts[existing.active].render(word)
                word.removeAll()
                existing.layoutChanged(to: index)
            } else {
                switcher = LayoutSwitcher(layouts: pairLayouts, models: models, active: index, config: config)
                switcher?.writing = writing
            }
            for raw in run["keys"] as? [[Int]] ?? [] {
                let press = LayoutKeyPress(key: UInt16(raw[0]), shift: raw[1] == 1)
                if switcher!.isSeparator(press) {
                    screen += pairLayouts[switcher!.active].render(word)
                    word.removeAll()
                    apply(switcher!.feed(press))
                    screen += " "
                } else {
                    word.append(press)
                    _ = switcher!.feed(press)
                }
            }
        }
        if let switcher {
            screen += pairLayouts[switcher.active].render(word)
            apply(switcher.flush())
        }

        let label = kind == "mixed" || origin.hasPrefix("reddit") ? "\(kind)/\(origin)" : kind
        var tally = tallies[label, default: Tally()]
        tally.lines += 1
        if screen == expected { tally.exact += 1 }
        let want = expected.split(separator: " ", omittingEmptySubsequences: false)
        let had = observed.split(separator: " ", omittingEmptySubsequences: false)
        let got = screen.split(separator: " ", omittingEmptySubsequences: false)
        for index in want.indices {
            let wasRight = index < had.count && had[index] == want[index]
            let isRight = index < got.count && got[index] == want[index]
            if wasRight {
                tally.tokens += 1
                if !isRight { tally.broken += 1 }
            } else {
                tally.toFix += 1
                if isRight { tally.fixed += 1 }
            }
            if top > 0, !isRight, showKind == nil || showKind == kind || showKind == label {
                let result = index < got.count ? String(got[index]) : "<none>"
                mistakes["\(wasRight ? "BROKE" : "MISSED") \(result) (wanted \(want[index]))", default: 0] += 1
            }
        }
        tallies[label] = tally
        if show > 0, screen != expected, showKind == nil || showKind == kind || showKind == label {
            show -= 1
            print("[\(label)] typed:  \(observed)\n          result: \(screen)\n          wanted: \(expected)")
        }
    }

    for (mistake, count) in mistakes.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }).prefix(top) {
        print("\(count)\t\(mistake)")
    }
    func pad(_ text: String, _ width: Int) -> String {
        text + String(repeating: " ", count: max(0, width - text.count))
    }
    print(pad("set", 18) + pad("lines", 8) + pad("exact", 9) + pad("broken/10k", 12) + pad("fixed", 9) + "to fix")
    for (label, tally) in tallies.sorted(by: { $0.key < $1.key }) {
        let exact = String(format: "%.1f%%", 100 * Double(tally.exact) / Double(max(tally.lines, 1)))
        let broken = tally.tokens > 0 ? String(format: "%.1f", 10_000 * Double(tally.broken) / Double(tally.tokens)) : "-"
        let fixed = tally.toFix > 0 ? String(format: "%.1f%%", 100 * Double(tally.fixed) / Double(tally.toFix)) : "-"
        print(pad(label, 18) + pad("\(tally.lines)", 8) + pad(exact, 9) + pad(broken, 12) + pad(fixed, 9) + "\(tally.toFix)")
    }
}

let raw = Array(CommandLine.arguments.dropFirst())
guard let command = raw.first else { fail("usage: lsw build-model|eval|typos ...") }
let arguments = Arguments(Array(raw.dropFirst()))
switch command {
case "build-model": buildModel(arguments)
case "eval": evaluate(arguments)
case "typos": evaluateTypos(arguments)
default: fail("unknown command \(command)")
}
