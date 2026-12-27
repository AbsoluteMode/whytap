import Foundation

/// Read-only, built alongside the frequency list. Never updated from typing.
/// WHY: docs/decisions/2026-12-27-type-helper-context.md
struct SpellingContext: Sendable {
    struct Evidence {
        fileprivate let bits: UInt64
        static let none = Evidence(bits: 0)

        /// Approximate log2 of the largest per-source line count.
        var strength: Float { Float(bits & 255) / 12 }
        var ending: Float { Float((bits >> 8) & 15) }
        var corroborated: Bool { bits & 4096 != 0 }
        var observed: Bool { bits != 0 }
    }

    // Each sorted record has three 17-bit word IDs and 13 bits of evidence.
    // A leading zero denotes a pair. All ones denotes a comma-separated pair.
    private static let mask: UInt64 = (1 << 17) - 1
    private let ids: [String: UInt64]
    private let entries: [UInt64]

    init?(_ data: Data, script: LayoutScript, vocabulary: [(Substring, Double)]) {
        guard data.count > 16, data.count <= 16 + 500_000 * 8, data.count.isMultiple(of: 8),
              data.starts(with: (script == .latin ? "WCE1" : "WCR1").utf8),
              vocabulary.count < Self.mask else { return nil }
        func header(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        guard header(4) == vocabulary.count, header(12) == (data.count - 16) / 8 else { return nil }
        // Bind IDs to this exact word order, even across dictionary updates.
        var used = [Bool](repeating: false, count: vocabulary.count + 1)
        var records: [UInt64] = []
        records.reserveCapacity((data.count - 16) / 8)
        let valid = data.withUnsafeBytes { bytes in
            var previous: UInt64 = 0
            for offset in stride(from: 16, to: bytes.count, by: 8) {
                let record = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                let key = record >> 13
                let a = key >> 34, b = (key >> 17) & Self.mask, c = key & Self.mask
                guard key > previous, record & 255 >= 31, a == Self.mask || a <= vocabulary.count,
                      b > 0, b <= vocabulary.count, c > 0, c <= vocabulary.count else { return false }
                previous = key
                if a != Self.mask { used[Int(a)] = true }
                used[Int(b)] = true
                used[Int(c)] = true
                records.append(record)
            }
            return true
        }
        guard valid else { return nil }
        var signature: UInt32 = 2166136261
        var index: [String: UInt64] = [:]
        for (i, item) in vocabulary.enumerated() {
            for byte in item.0.utf8 { signature = (signature ^ UInt32(byte)) &* 16777619 }
            signature = signature &* 16777619 // NUL terminator
            if used[i + 1] { index[String(item.0)] = UInt64(i + 1) }
        }
        guard signature == header(8) else { return nil }
        if script == .native {
            // The compiler groups е and ё only for scoring. The spelling
            // dictionaries still decide which characters may be inserted.
            for (word, _) in vocabulary where word.contains("ё") {
                if let id = index[word.replacingOccurrences(of: "ё", with: "е")] {
                    index[String(word)] = id
                }
            }
        }
        ids = index
        entries = records
    }

    func pair(_ first: String, _ second: String, comma: Bool = false) -> Evidence {
        guard let b = ids[first], let c = ids[second] else { return .none }
        return lookup(comma ? Self.mask : 0, b, c)
    }

    func triple(_ first: String, _ second: String, _ third: String) -> Evidence {
        guard let a = ids[first], let b = ids[second], let c = ids[third] else { return .none }
        return lookup(a, b, c)
    }

    private func lookup(_ a: UInt64, _ b: UInt64, _ c: UInt64) -> Evidence {
        let key = (a << 34) | (b << 17) | c
        var low = 0, high = entries.count
        while low < high {
            let middle = (low + high) / 2
            let value = entries[middle]
            if value >> 13 == key { return Evidence(bits: value & 8191) }
            if value >> 13 < key { low = middle + 1 } else { high = middle }
        }
        return .none
    }
}
