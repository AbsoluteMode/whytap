import CoreML
import Foundation

/// One local classifier, owned by the punctuation queue. Returns scores for the
/// last four gaps, nearest first. It never sees a field, an edit or a key event.
// WHY: docs/decisions/2026-12-29-type-helper-comma-window.md
package final class ContextCommaModel {
    package let wordRoles: [String: UInt16]
    private let model: MLModel
    private let encoder: PieceEncoder
    private let table: Data
    private let vectors: MLMultiArray
    private let mask: MLMultiArray
    private let input: MLDictionaryFeatureProvider
    private static let length = 32
    private static let width = 768

    package init(directory: URL) throws {
        // Never pass an unexpected graph, symlink or auxiliary file to Core ML.
        let files = ModelFolder(folder: directory, assets: contextAssets)
        try Self.verifyTree(directory)
        for name in contextAssets.keys where name.hasPrefix("Context.mlmodelc/") {
            _ = try files.read(name)
        }
        wordRoles = try Self.readRoles(files)
        encoder = try PieceEncoder(bytes: files.read("bpe.bin"))
        table = try files.read("embeddings.bin")
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        model = try MLModel(contentsOf: directory.appendingPathComponent("Context.mlmodelc"), configuration: config)
        vectors = try MLMultiArray(shape: [1, 32, 768], dataType: .float16)
        mask = try MLMultiArray(shape: [1, 1, 1, 32], dataType: .float16)
        input = try MLDictionaryFeatureProvider(dictionary: ["embeddings": vectors, "mask": mask])
        // Compile and check a contrasting pair off the key-event thread.
        guard let no = scores(["Он", "мог", "сказать", "что", "угодно"]), no.count == 4, no[1] < 0.2,
              let yes = scores(["Он", "мог", "сказать", "что", "был", "занят"]), yes.count == 4, yes[2] > 0.85
        else { throw HelperError.damaged("Context.mlmodelc") }
    }

    private static func readRoles(_ files: ModelFolder) throws -> [String: UInt16] {
        let rows = String(decoding: try files.read("ru-roles.tsv"), as: UTF8.self)
        var result = [String: UInt16]()
        for row in rows.split(separator: "\n") {
            let fields = row.split(separator: "\t")
            guard fields.count == 2, let bits = UInt16(fields[1]) else { throw HelperError.damaged("ru-roles.tsv") }
            result[String(fields[0])] = bits
        }
        return result
    }

    private static func verifyTree(_ root: URL) throws {
        let dirs: Set<String> = ["", "Context.mlmodelc", "Context.mlmodelc/analytics", "Context.mlmodelc/weights"]
        for path in dirs {
            let url = path.isEmpty ? root : root.appendingPathComponent(path)
            let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard info.isDirectory == true && info.isSymbolicLink == false else { throw HelperError.damaged(path) }
            for item in try FileManager.default.contentsOfDirectory(atPath: url.path) {
                let child = path.isEmpty ? item : path + "/" + item
                guard dirs.contains(child) || contextAssets[child] != nil else { throw HelperError.damaged("context") }
            }
        }
    }

    package func scores(_ words: [String]) -> [Float]? {
        guard (2...12).contains(words.count) else { return nil }
        var pieces = [2] // BOS
        var ends = [Int]()
        for word in words {
            guard let ids = encoder.encode(word), pieces.count + ids.count < Self.length else { return nil }
            pieces.append(contentsOf: ids)
            ends.append(pieces.count - 1)
        }
        pieces.append(1) // EOS
        defer {
            // The input buffers outlive this request. Do not keep token vectors between words.
            memset(vectors.dataPointer, 0, vectors.count * 2)
            memset(mask.dataPointer, 0, mask.count * 2)
        }
        let dst = vectors.dataPointer.assumingMemoryBound(to: UInt16.self)
        let padding = mask.dataPointer.assumingMemoryBound(to: UInt16.self)
        table.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            // The first 512 bytes map each quantized byte to its fp16 bit pattern.
            let lookup = raw.bindMemory(to: UInt16.self)
            for i in 0..<Self.length {
                let id = i < pieces.count ? pieces[i] : 0
                padding[i] = id == 0 ? 0xf0e2 : 0 // -10000 or 0 in fp16
                let offset = 512 + id * Self.width
                for j in 0..<Self.width {
                    dst[i * Self.width + j] = lookup[Int(raw[offset + j])]
                }
            }
        }
        return autoreleasepool {
            guard let result = try? model.prediction(from: input),
                  let output = result.featureValue(for: "scores")?.multiArrayValue,
                  output.shape == [1, 32, 6], output.dataType == .float32
            else { return nil }
            let scores = ends.dropLast().suffix(4).reversed().map {
                output[[0, NSNumber(value: $0), 2]].floatValue
            }
            return scores.allSatisfy { (0...1).contains($0) } ? scores : nil
        }
    }
}

/// Metaspace BPE for short words. Both tables are sorted and pinned by digest.
/// No growing dictionary, cache of words or runtime tokenizer dependency.
private struct PieceEncoder {
    let bytes: Data
    let atoms: Int
    let pairs: Int

    init(bytes: Data) throws {
        self.bytes = bytes
        atoms = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
        pairs = bytes.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
        guard 8 + atoms * 8 + pairs * 16 == bytes.count else { throw HelperError.damaged("bpe.bin") }
    }

    func encode(_ word: String) -> [Int]? {
        guard !word.isEmpty, word.utf8.count <= 48 else { return nil }
        return bytes.withUnsafeBytes { raw -> [Int]? in
            let chars = UnsafeRawBufferPointer(rebasing: raw[8..<(8 + atoms * 8)]).bindMemory(to: UInt32.self)
            let merges = UnsafeRawBufferPointer(rebasing: raw[(8 + atoms * 8)...]).bindMemory(to: UInt64.self)
            var ids = [Int]()
            for scalar in ("▁" + word).unicodeScalars {
                guard let id = Self.lookup(chars, scalar.value) else { return nil }
                ids.append(Int(id))
            }
            // 18 bits per id, rank in the high bits of each pair's value.
            while ids.count > 1 {
                var best = UInt64.max
                var at = 0
                for j in 1..<ids.count {
                    let key = UInt64((ids[j - 1] << 18) | ids[j])
                    if let match = Self.lookup(merges, key), match < best {
                        at = j
                        best = match
                    }
                }
                if at == 0 { break }
                ids[at - 1] = Int(best & 0x3ffff)
                ids.remove(at: at)
            }
            return ids
        }
    }

    private static func lookup<T: FixedWidthInteger>(_ entries: UnsafeBufferPointer<T>, _ key: T) -> T? {
        var low = 0, high = entries.count / 2
        while low < high {
            let mid = (low + high) / 2
            let found = entries[2 * mid]
            if found == key { return entries[2 * mid + 1] }
            if found < key { low = mid + 1 } else { high = mid }
        }
        return nil
    }
}
