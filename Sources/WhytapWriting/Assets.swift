import CryptoKit
import Foundation

enum HelperError: Error {
    case damaged(String)
}

// Verify immutable bytes once before interpreting table offsets or tensor dimensions.
struct ModelFolder {
    let folder: URL
    var assets: [String: (size: Int, sha256: String)] = writingAssets

    func read(_ name: String) throws -> Data {
        let url = folder.appendingPathComponent(name)
        guard let expected = assets[name],
            let attributes = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            attributes.isRegularFile == true, attributes.isSymbolicLink == false,
            attributes.fileSize == expected.size
        else { throw HelperError.damaged(name) }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let bytes = try file.read(upToCount: expected.size + 1),
            bytes.count == expected.size,
            SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == expected.sha256
        else { throw HelperError.damaged(name) }
        return bytes
    }
    func decode<T: Decodable>(_ name: String) throws -> T {
        try JSONDecoder().decode(T.self, from: read(name))
    }
    func vector<T: FixedWidthInteger>(_ name: String, _: T.Type) throws -> [T] {
        let bytes = try read(name)
        let n = bytes.count / MemoryLayout<T>.stride
        var result = [T](repeating: 0, count: n)
        _ = result.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
        return result
    }
}

private func u32(_ b: UnsafeRawBufferPointer, _ p: Int) -> Int {
    Int(b.loadUnaligned(fromByteOffset: p, as: UInt32.self))
}

struct RecordTable {
    private let bytes: Data
    private let slots: Int
    private let blob: Int
    init(_ folder: ModelFolder, _ name: String, width: Int) throws {
        let raw = try folder.read(name + ".bin")
        guard raw.count >= 16 && raw.starts(with: "WTT1".utf8),
            raw.withUnsafeBytes({ u32($0, 12) }) == width
        else { throw HelperError.damaged(name) }
        bytes = raw
        slots = raw.withUnsafeBytes { u32($0, 8) }
        blob = 16 + 4 * slots
    }
    private func position(_ key: String, _ b: UnsafeRawBufferPointer) -> Int? {
        let count = key.utf8.count
        if count == 0 || count > 255 { return nil }
        var h: UInt32 = 2_166_136_261
        for c in key.utf8 { h = (h ^ UInt32(c)) &* 16_777_619 }
        var slot = Int(h) % slots
        while true {
            let k = u32(b, 16 + 4 * slot)
            if k == 0 { return nil }
            let p = blob + k
            if Int(b[p]) == count {
                var j = 0
                for c in key.utf8 {
                    if b[p + 1 + j] != c { break }
                    j += 1
                }
                if j == count { return p + 1 + count }
            }
            slot = slot + 1 == slots ? 0 : slot + 1
        }
    }
    func lookup(_ key: String, _ index: Int = 0) -> Int {
        bytes.withUnsafeBytes { p in
            guard let row = position(key, p) else { return 0 }
            return u32(p, row + index * 4)
        }
    }
    func entry(_ key: String) -> WordInfo {
        bytes.withUnsafeBytes { p in
            guard let k = position(key, p) else { return .none }
            return WordInfo(
                order: u32(p, k), occurrences: u32(p, k + 4),
                id: u32(p, k + 8), freq: u32(p, k + 12), extra: u32(p, k + 16) != 0)
        }
    }
    func key(_ offset: Int) -> String {
        let p = blob + offset
        return bytes.withUnsafeBytes { b in
            String(decoding: b[(p + 1)..<(p + 1 + Int(b[p]))], as: UTF8.self)
        }
    }
}

struct WordInfo {
    let order: Int, occurrences: Int, id: Int, freq: Int, extra: Bool
    var ranked: Bool { order > 0 }
    func rank(_ fallback: Int = 100_000_000) -> Int { ranked ? order : fallback }
    static let none = WordInfo(order: 0, occurrences: 0, id: 0, freq: 0, extra: false)
}

struct LanguageConfig: Decodable {
    let alphabet: String
    let protected: Set<String>
    let extraProtected: Set<String>
    let slips: [String: String]
    let neighbor: [String: String]
    let contractions: [String: [String]]
}

enum Script: String { case en, ru }
func script(_ s: String) -> Script? {
    var en = true
    var ru = true
    var apostrophe = false
    if s.isEmpty { return nil }
    for u in s.unicodeScalars {
        let v = u.value
        if v == 39 && en && !apostrophe {
            apostrophe = true
        } else if !(97...122).contains(v) && !(65...90).contains(v) {
            en = false
        }
        if !(1040...1103).contains(v) && v != 1105 && v != 1025 { ru = false }
        if !en && !ru { return nil }
    }
    if en && (!apostrophe || (s.first != "'" && s.last != "'")) { return .en }
    return ru ? .ru : nil
}

func containsForm(_ edges: [UInt32], word: String, base: Int) -> Bool {
    var next = Int(edges[1]) << 8
    for u in word.unicodeScalars {
        let symbol = (u.value == 1105 ? 1077 : Int(u.value)) - base
        var pos = next >> 8
        if pos == 0 || symbol < 0 || symbol > 31 { return false }
        while true {
            let edge = Int(edges[pos])
            if edge & 31 == symbol {
                next = edge
                break
            }
            if edge & 31 > symbol || edge & 128 != 0 { return false }
            pos += 1
        }
    }
    return (next >> 5) & 3 != 0
}

final class Lexicon {
    let config: LanguageConfig
    let russianShort: Set<String>
    let recognition: [String: String]
    let terms: [UInt32], ruModern: [UInt32], ruForms: [UInt32], enModern: [UInt32]
    let ruContext: [UInt64], enContext: [UInt64]
    let pairs: RecordTable, grams: RecordTable
    private let symbols: [Character: UInt8]
    let dictionary: RecordTable
    private var cached: [String: WordInfo] = [:]
    private var forms: [String: Bool] = [:]
    var clusters: [String: [Double]] = [:]
    var suggestions: [String: [String]] = [:]
    let neighbors: [Character: Set<Character>]
    init(_ folder: ModelFolder) throws {
        config = try folder.decode("language.json")
        russianShort = try folder.decode("ru.short.json")
        recognition = try folder.decode("recognition.json")
        symbols = Dictionary(
            uniqueKeysWithValues: config.alphabet.enumerated().map { ($0.element, UInt8($0.offset + 1)) })
        neighbors = Dictionary(uniqueKeysWithValues: config.neighbor.map { ($0.key.first!, Set($0.value)) })
        dictionary = try RecordTable(folder, "words", width: 5)
        pairs = try RecordTable(folder, "pairs", width: 2)
        grams = try RecordTable(folder, "grams", width: 1)
        terms = try folder.vector("terms.bin", UInt32.self)
        ruModern = try folder.vector("ru.modern", UInt32.self)
        ruForms = try folder.vector("ru.forms", UInt32.self)
        enModern = try folder.vector("en.modern", UInt32.self)
        ruContext = try folder.vector("ru-context.idx", UInt64.self)
        enContext = try folder.vector("en-context.idx", UInt64.self)
    }
    /// Reuse work inside one inference only. No typed words are cached between calls.
    func clearInput() {
        cached.removeAll(keepingCapacity: true)
        forms.removeAll(keepingCapacity: true)
        suggestions.removeAll(keepingCapacity: true)
        clusters.removeAll(keepingCapacity: true)
    }
    func info(_ w: String) -> WordInfo {
        if let old = cached[w] { return old }
        let x = dictionary.entry(w)
        if cached.count >= 16_384 { cached.removeAll(keepingCapacity: true) }
        cached[w] = x
        return x
    }
    func knownForm(_ w: String) -> Bool {
        if let ok = forms[w] { return ok }
        let flag: Bool
        switch script(w) {
        case .ru: flag = containsForm(ruModern, word: w, base: 1072) || containsForm(ruForms, word: w, base: 1072)
        case .en: flag = containsForm(enModern, word: w, base: 97)
        case nil: flag = false
        }
        if forms.count >= 8192 { forms.removeAll(keepingCapacity: true) }
        forms[w] = flag
        return flag
    }
    func stable(_ w: String, _ protected: Set<String>) -> Bool {
        config.protected.contains(w) || config.extraProtected.contains(w) || protected.contains(w)
    }
    func good(_ w: String) -> Bool {
        script(w) != nil && config.slips[w] == nil
            && (info(w).ranked || knownForm(w) || config.extraProtected.contains(w))
    }
    func safe(_ w: String) -> Bool {
        if config.protected.contains(w) { return true }
        if config.slips[w] != nil { return false }
        let n = w.count
        if n < 2 { return true }
        let record = info(w)
        let r = record.rank()
        let c = record.freq
        if n == 2 { return c >= 4 || r <= 6000 || knownForm(w) }
        return c >= 8 || r <= 2200 || ((c >= 2 || r <= 12000) && knownForm(w))
    }
    // Enumerate words obtained by inserting 1 or 2 letters without a second giant reverse index.
    func longer(_ w: String, extra: Bool, insertions: Int = 1, into output: inout Set<String>) {
        let query = w.map { symbols[$0] ?? 0 }
        func visit(_ index: Int, _ at: Int, _ remaining: Int) {
            let node = Int(terms[index])
            if at == query.count && remaining == 0 {
                let key = node & 0x00ff_ffff
                if key != 0 && (node & 0x0100_0000 != 0) == extra {
                    output.insert(dictionary.key(key))
                }
                return
            }
            let count = node >> 25
            for i in 0..<count {
                let edge = terms[index + 1 + i]
                if at < query.count && UInt8(truncatingIfNeeded: edge) == query[at] {
                    visit(Int(edge >> 8), at + 1, remaining)
                } else if remaining > 0 {
                    visit(Int(edge >> 8), at, remaining - 1)
                }
            }
        }
        visit(0, 0, insertions)
    }
}
