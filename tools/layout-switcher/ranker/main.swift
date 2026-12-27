import Foundation

// Compile alongside Switch/Core. Only the offline trainer reads corpus rows.
// Output is a flat little-endian matrix of (group, label, weight, features).
guard CommandLine.arguments.count == 3, ["ru", "en"].contains(CommandLine.arguments[2]) else {
    fatalError("expected path to Resources/Switch and ru|en")
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let language = CommandLine.arguments[2]
func data(_ ext: String) throws -> Data {
    try Data(contentsOf: folder.appendingPathComponent(language + "." + ext))
}
func unpack(_ ext: String) throws -> String {
    let decoded = try (data(ext) as NSData).decompressed(using: .zlib) as Data
    return String(decoding: decoded, as: UTF8.self)
}
let model = try LayoutLanguageModel(tsv: unpack("tsv.deflate"), russianForms: language == "ru" ? data("forms") : nil,
                                    modernForms: data("modern"), pairs: unpack("pairs.deflate"), context: data("context"))
precondition(model.spellingContext != nil && model.modernForms != nil)
var buffer = Data()
var group = 0
while let line = readLine() {
    let row = line.split(separator: "\t").map(String.init)
    precondition(row.count == 5)
    let choices = SpellingChoices.make(row[2], model: model, earlier: row[0] == "." ? nil : row[0],
                                        left: row[1] == "." ? nil : row[1], right: row[3] == "-" || row[3] == "." ? nil : row[3])
    guard !choices.isEmpty else { continue }
    let correct = choices.firstIndex { $0.word == row[4] }
    let weight: Float = correct == nil ? 0.5 : row[2] == row[4] ? 1.5 : 1
    for (i, choice) in choices.enumerated() {
        precondition(choice.features.count == SpellingRanker.width)
        let record = [Float(group), i == (correct ?? 0) ? 1 : 0, weight] + choice.features
        record.withUnsafeBytes { buffer.append(contentsOf: $0) }
    }
    group += 1
    if buffer.count >= 1 << 20 {
        FileHandle.standardOutput.write(buffer)
        buffer.removeAll(keepingCapacity: true)
    }
}
FileHandle.standardOutput.write(buffer)
